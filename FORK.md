# This fork

alleneubank/leaf carries upstream's `main` plus these commits:

- `[fork]` commit: `scripts/release-fork.sh`, this file, and a tag filter in `.github/workflows/release.yml` so a `v*-fork.*` tag does not run upstream's release workflow here.
- `feat(plan): Draw Mermaid diagrams in leaf plan`. Draws diagrams in `leaf plan`, with `m` for their source and `o` to zoom in the reader. It is upstream-bound: https://github.com/DeepanshuMishraa/leaf/pull/184

Remotes: `origin` is upstream (DeepanshuMishraa/leaf), `fork` is this repository.

## Cut a release

From a clean `main` that is pushed to `fork`, on an Apple Silicon Mac with Docker (OrbStack) running and rustup installed:

```sh
export PATH="$HOME/.cargo/bin:$PATH"
FORK_RUST_TOOLCHAIN=1.99.1 FORK_WORK="$HOME/Work/alleneubank/leaf-fork-work" scripts/release-fork.sh            # dry run
FORK_RUST_TOOLCHAIN=1.99.1 FORK_WORK="$HOME/Work/alleneubank/leaf-fork-work" scripts/release-fork.sh --publish  # tag, push tag, prerelease
```

The version is `<latest upstream vX.Y.Z>-fork.<UTC date>.g<sha>`, and the tag is `v<version>`. The script builds `aarch64-apple-darwin` natively and the two Linux GNU targets in a pinned Ubuntu 22.04 container, then writes `leaf-<target>.tar.gz`, a `.sha256` beside each, and `SHA256SUMS`, named as upstream names them. It stamps the version into a throwaway copy of the source; nothing is edited in the repository. If a target cannot build, no release is made.

Pin it in mise with the exact tag:

```toml
"github:alleneubank/leaf" = { version = "<version>", os = ["linux", "macos"] }
```

## Move onto a new upstream release

```sh
git fetch --prune fork
git fetch --prune --tags origin
git tag -a main-rebase-backup-$(date +%Y%m%d-%H%M%S) -m backup main
git rebase origin/main     # drop any fix commit upstream has merged
```

Pushing the rewritten `main` to `fork` needs `--force-with-lease`. Then cut a release.

## Retire the fork

When upstream ships the fix in a release, point the mise pin back at `"github:DeepanshuMishraa/leaf"` at that version, regenerate the lock, and archive this repository.
