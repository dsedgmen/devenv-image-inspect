# Agent guide — devenv-image-inspect

## Purpose

Owns **container image inspect/export** for the devenv editor stack:

| Path | Role |
|------|------|
| `bin/devenv-image-inspect` | Podman-first CLI (`meta`, `history`, `fs`, `find`, `layers`, `cat`, `merge`, `export`) |
| `bin/devenv-image-merge-layers` | Flatten OCI layers → rootfs (whiteouts); used by CLI |
| `plugin/` + `autoload/` | Vim commands |
| `lua/image-inspect.lua` | Neovim module + `setup()` |
| `rpm/*` | Non-destructive packpath / vimfiles loaders |

Does **not** own AI keymaps, LSP, packaging Containerfiles, or registry pulls.

| Sibling | Role |
|---------|------|
| [devenv](https://github.com/dsedgmen/devenv) | Soft-discovers via `DEVENV_IMAGE_INSPECT_DIR` |
| [devenv-packager](https://github.com/dsedgmen/devenv-packager) | Stages via prepare-build-context |
| [devenv-ai-assistant](https://github.com/dsedgmen/devenv-ai-assistant) | Separate AI editor configs |

## Constraints

1. **CLI owns engine calls** — editors only shell out; do not reimplement inspect in Lua/Vim.
2. **Podman-first**, docker fallback; honor `DEVENV_IMAGE_ENGINE`.
3. **skopeo** for OCI copy of local images; **merge-layers** for flattened rootfs (no `podman run` / `export` for fs).
4. **Stable names** — `devenv-image-inspect`, `devenv-image-merge-layers`, `require("image-inspect")`, commands `Image*`.
5. **No secrets in git.** Prefer local images; remote pull only after interactive confirm, `--pull`/`-y`, or `DEVENV_IMAGE_PULL=1`.
6. RPM must not overwrite `~/.vimrc` or `~/.config/nvim/init.lua`. Requires: `skopeo`, `python3`, `bash`.

## Packaging

Mirror devenv-ai-assistant packaging shape: `VERSION`, `scripts/rpm-version.sh`,
`.copr/Makefile`, workflows (no Packit). Spec macros `devenv_fc_ver` / `devenv_fc_rel`.
RPMs: `devenv-image-inspect`, `-neovim`, `-vim`.
COPR: filtered webhook via `copr-webhook.yml` (main + version tags only).

## Verify

- `bash -n bin/devenv-image-inspect install.sh`
- `python3 -m py_compile bin/devenv-image-merge-layers`
- `devenv-image-inspect meta <local-image>`
- `devenv-image-inspect fs <local-image> /` / `find` / `merge`
- Vim `:ImageMeta` / Neovim `require("image-inspect").setup()`
- `./scripts/rpm-version.sh --shell`

Ask before: publishing releases, force-push, or skipping hooks.
