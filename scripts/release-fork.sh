#!/usr/bin/env bash
# Cuts a fork release of leaf: one archive per fleet platform, checksums, and
# (only with --publish) a tag plus a GitHub prerelease on the fork.
#
#   FORK_RUST_TOOLCHAIN=1.99.1 scripts/release-fork.sh             # dry run
#   FORK_RUST_TOOLCHAIN=1.99.1 scripts/release-fork.sh --publish   # tag + release
#
# Run it on an Apple Silicon Mac with Docker (OrbStack) running and a clean
# tree on `main`. See FORK.md. Shape: the owner's fork-release gist (branch,
# version, archive and publish rules).
#
# Environment:
#   FORK_RUST_TOOLCHAIN  required. A rustup toolchain name such as 1.99.1,
#                        installed on this Mac (rustup toolchain install) and
#                        downloaded into the Linux build image.
#   FORK_TARGETS         space-separated Rust targets. Default: the platforms
#                        the fleet's mise.lock holds for leaf (aarch64-apple-darwin
#                        x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu).
#                        Every target listed must build, or nothing is released.
#   FORK_DIST            output directory (default: dist/fork-release, ignored by git).
#   FORK_WORK            scratch directory for the exported source, cargo
#                        caches and target dirs (default: ${TMPDIR:-/tmp}/leaf-fork-release).
#   FORK_REPO            GitHub repository to release to (default: alleneubank/leaf).
#   FORK_REMOTE          git remote that points at FORK_REPO (default: fork).
#   SOURCE_REMOTE        remote that carries upstream's v* tags (default: origin).
set -euo pipefail

REPO="${FORK_REPO:-alleneubank/leaf}"
FORK_REMOTE="${FORK_REMOTE:-fork}"
SOURCE_REMOTE="${SOURCE_REMOTE:-origin}"
TARGETS="${FORK_TARGETS:-aarch64-apple-darwin x86_64-unknown-linux-gnu aarch64-unknown-linux-gnu}"
# ubuntu:22.04 is upstream's oldest supported Linux (glibc 2.35). Pinned by digest.
UBUNTU_IMAGE="ubuntu:22.04@sha256:b000e69a50ff940390233025e7a337fb8469b509e2334fa4d018ac30f3e18cdb"
# Same packages as upstream's .github/workflows/release.yml.
LINUX_PACKAGES="build-essential cmake pkg-config libclang-dev libasound2-dev zlib1g-dev curl ca-certificates"
MIN_RUST="1.99.1"

die() { echo "release-fork: $*" >&2; exit 1; }

PUBLISH=false
for arg in "$@"; do
  case "$arg" in
    --publish) PUBLISH=true ;;
    -h | --help) sed -n '2,26p' "$0"; exit 0 ;;
    *) die "unknown argument '$arg'. Use --publish or no argument for a dry run." ;;
  esac
done

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# 1. A dirty tree would make the tag differ from the artifact.
[[ -z "$(git status --porcelain)" ]] \
  || die "the working tree is dirty. Commit or stash first, so the tag reproduces the archives."

# 2. Version: the nearest plain upstream release tag, never `git describe`
#    (it would match our own -fork tags and double the suffix).
git fetch --quiet --tags "$SOURCE_REMOTE" \
  || die "cannot fetch tags from remote '$SOURCE_REMOTE'. Set SOURCE_REMOTE to the upstream remote."
BASE="$(git tag --list 'v*' --sort=-v:refname --format='%(refname:short)' \
  | grep -E '^v[0-9]+\.[0-9]+\.[0-9]+$' | head -1 | sed 's/^v//' || true)"
[[ -n "$BASE" ]] || die "no plain upstream release tag (vX.Y.Z) found after fetching '$SOURCE_REMOTE'."
SHA="$(git rev-parse --short=9 HEAD)"
VERSION="${BASE}-fork.$(date -u +%Y%m%d).g${SHA}"
TAG="v${VERSION}"
echo "release-fork: version $VERSION, tag $TAG, commit $(git rev-parse HEAD)"

# 3. Tools. Fail before building anything.
[[ -n "${FORK_RUST_TOOLCHAIN:-}" ]] \
  || die "FORK_RUST_TOOLCHAIN is not set. Set it to an installed rustup toolchain, for example FORK_RUST_TOOLCHAIN=$MIN_RUST."
command -v rustup >/dev/null || die "rustup is not on PATH (usually \$HOME/.cargo/bin)."
rustc_version="$(RUSTUP_TOOLCHAIN="$FORK_RUST_TOOLCHAIN" rustc --version 2>/dev/null | awk '{print $2}')" \
  || die "toolchain '$FORK_RUST_TOOLCHAIN' is not installed. Run: rustup toolchain install $FORK_RUST_TOOLCHAIN"
[[ "$(printf '%s\n%s\n' "$MIN_RUST" "$rustc_version" | sort -V | head -1)" == "$MIN_RUST" ]] \
  || die "rustc $rustc_version is older than $MIN_RUST, which leaf's dependencies need. Use a newer FORK_RUST_TOOLCHAIN."
command -v shasum >/dev/null || die "shasum is not on PATH."
command -v file >/dev/null || die "file is not on PATH."
case " $TARGETS " in
  *-unknown-linux-gnu*) docker info >/dev/null 2>&1 \
    || die "Docker is not running, and the Linux targets build in a container. Start OrbStack, or set FORK_TARGETS to the targets you can build." ;;
esac
if $PUBLISH; then
  command -v gh >/dev/null || die "gh is not on PATH."
  git remote get-url "$FORK_REMOTE" >/dev/null 2>&1 || die "git remote '$FORK_REMOTE' does not exist. Set FORK_REMOTE."
  git rev-parse -q --verify "refs/tags/$TAG" >/dev/null && die "tag $TAG already exists locally."
fi

DIST="${FORK_DIST:-$ROOT/dist/fork-release}"
WORK="${FORK_WORK:-${TMPDIR:-/tmp}/leaf-fork-release}"
case "$DIST" in /*) ;; *) die "FORK_DIST must be an absolute path." ;; esac
case "$WORK" in /*) ;; *) die "FORK_WORK must be an absolute path." ;; esac
rm -rf "$DIST" "$WORK/src"
mkdir -p "$DIST" "$WORK/src" "$WORK/cargo-home"

# 4. Throwaway export of HEAD with the version rewritten. Cargo has no stamp
#    flag, and Cargo.lock records the package version, so both change here and
#    nowhere in the repository.
git archive HEAD | tar -x -C "$WORK/src"
awk -v base="$BASE" -v ver="$VERSION" '
  !done && $0 == "version = \"" base "\"" { print "version = \"" ver "\""; done = 1; next }
  { print }' "$WORK/src/Cargo.toml" > "$WORK/src/Cargo.toml.new"
mv "$WORK/src/Cargo.toml.new" "$WORK/src/Cargo.toml"
awk -v base="$BASE" -v ver="$VERSION" '
  $0 == "name = \"leaf-reader\"" { hit = 1 }
  hit && $0 == "version = \"" base "\"" { print "version = \"" ver "\""; hit = 0; next }
  { print }' "$WORK/src/Cargo.lock" > "$WORK/src/Cargo.lock.new"
mv "$WORK/src/Cargo.lock.new" "$WORK/src/Cargo.lock"
grep -q "^version = \"$VERSION\"\$" "$WORK/src/Cargo.toml" || die "could not stamp the version into Cargo.toml (expected version = \"$BASE\")."
[[ "$(grep -A1 '^name = "leaf-reader"$' "$WORK/src/Cargo.lock" | tail -1)" == "version = \"$VERSION\"" ]] \
  || die "could not stamp the version into Cargo.lock for leaf-reader."

linux_image() { echo "leaf-fork-build:${FORK_RUST_TOOLCHAIN}-${1#linux/}"; } # platform
build_linux_image() {
  local platform="$1"
  docker image inspect "$(linux_image "$platform")" >/dev/null 2>&1 && return
  echo "release-fork: building image $(linux_image "$platform") from $UBUNTU_IMAGE"
  docker build --quiet --platform "$platform" -t "$(linux_image "$platform")" - <<DOCKERFILE
FROM $UBUNTU_IMAGE
ENV DEBIAN_FRONTEND=noninteractive RUSTUP_HOME=/opt/rustup CARGO_HOME=/opt/cargo PATH=/opt/cargo/bin:\$PATH
RUN apt-get update && apt-get install -y --no-install-recommends $LINUX_PACKAGES && rm -rf /var/lib/apt/lists/*
RUN curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal --default-toolchain $FORK_RUST_TOOLCHAIN \
 && chmod -R a+rX /opt/rustup /opt/cargo
DOCKERFILE
}

expect_file_output() { # target -> regex that \`file\` must match
  case "$1" in
    aarch64-apple-darwin) echo 'Mach-O 64-bit executable arm64' ;;
    x86_64-apple-darwin) echo 'Mach-O 64-bit executable x86_64' ;;
    x86_64-unknown-linux-gnu) echo 'ELF 64-bit LSB.*x86-64' ;;
    aarch64-unknown-linux-gnu) echo 'ELF 64-bit LSB.*ARM aarch64' ;;
    *) die "unsupported target '$1'." ;;
  esac
}

build_one() {
  local target="$1" bin_dir tdir="$WORK/target-$1" stage="$DIST/stage-$1" bin want got archive
  mkdir -p "$tdir" "$stage"
  echo "release-fork: building $target"
  case "$target" in
    *-apple-darwin)
      [[ "$(uname -s)" == Darwin ]] || die "$target must be built on macOS."
      RUSTUP_TOOLCHAIN="$FORK_RUST_TOOLCHAIN" rustup target add "$target" >/dev/null
      (cd "$WORK/src" && env RUSTUP_TOOLCHAIN="$FORK_RUST_TOOLCHAIN" CARGO_HOME="${CARGO_HOME:-$HOME/.cargo}" \
        CARGO_TARGET_DIR="$tdir" MACOSX_DEPLOYMENT_TARGET=11.0 CARGO_PROFILE_RELEASE_STRIP=symbols \
        cargo build --release --locked --target "$target")
      bin_dir="$tdir/$target/release"
      ;;
    *-unknown-linux-gnu)
      local platform=linux/amd64
      [[ "$target" == aarch64-* ]] && platform=linux/arm64
      build_linux_image "$platform"
      docker run --rm --platform "$platform" --user "$(id -u):$(id -g)" \
        -e HOME=/tmp -e CARGO_HOME=/cargo -e CARGO_TERM_COLOR=never \
        -e CARGO_PROFILE_RELEASE_STRIP=symbols -e RUSTUP_TOOLCHAIN="$FORK_RUST_TOOLCHAIN" \
        -v "$WORK/src:/src" -v "$tdir:/target" -v "$WORK/cargo-home:/cargo" \
        -e CARGO_TARGET_DIR=/target -w /src "$(linux_image "$platform")" \
        cargo build --release --locked
      # Without --target the binary lands in release/, not <target>/release/.
      bin_dir="$tdir/release"
      ;;
  esac
  bin="$bin_dir/leaf"
  [[ -f "$bin" ]] || die "build of $target produced no binary at $bin."
  want="$(expect_file_output "$target")"
  got="$(file -L "$bin")"
  grep -Eq "$want" <<<"$got" || die "wanted $target ($want), got: $got"
  cp -L "$bin" "$stage/leaf"
  cp "$WORK/src/README.md" "$WORK/src/LICENSE" "$WORK/src/LICENSE.assimp" "$stage/"
  archive="leaf-$target.tar.gz"
  COPYFILE_DISABLE=1 tar -czf "$DIST/$archive" -C "$stage" leaf README.md LICENSE LICENSE.assimp
  (cd "$DIST" && shasum -a 256 "$archive" > "$archive.sha256")
  rm -rf "$stage"
}

for target in $TARGETS; do build_one "$target"; done

# 5. Every required archive, or no release.
for target in $TARGETS; do
  [[ -f "$DIST/leaf-$target.tar.gz" && -f "$DIST/leaf-$target.tar.gz.sha256" ]] \
    || die "required archive for $target is missing from $DIST. A partial release breaks mise lock on the other platforms."
done
(cd "$DIST" && cat ./*.sha256 > SHA256SUMS && shasum -a 256 -c SHA256SUMS)

echo "release-fork: archives in $DIST"
ls -l "$DIST"

if ! $PUBLISH; then
  echo "release-fork: dry run. $TAG would be tagged at $(git rev-parse HEAD) and released to $REPO. Re-run with --publish."
  exit 0
fi

# 6. Publish: the tag must point at a commit the fork already has.
git fetch --quiet "$FORK_REMOTE" main || die "cannot fetch main from '$FORK_REMOTE'."
git merge-base --is-ancestor HEAD "$FORK_REMOTE/main" \
  || die "HEAD is not on $FORK_REMOTE/main. Push main to $FORK_REMOTE first."
git tag -a "$TAG" -m "fork release $VERSION"
git push "$FORK_REMOTE" "$TAG"
gh release create "$TAG" --repo "$REPO" --verify-tag --prerelease --title "leaf $VERSION" \
  --notes "Fork build of leaf $BASE plus the commits listed in FORK.md. Not an upstream release." \
  "$DIST"/leaf-*.tar.gz "$DIST"/leaf-*.tar.gz.sha256 "$DIST/SHA256SUMS"
echo "release-fork: published $TAG to $REPO"
