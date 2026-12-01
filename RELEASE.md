# Release & version framework

Used by GitHub Actions and COPR **manual** SCM builds (`.copr/Makefile`).
No Packit jobs and no GitHub→COPR webhook auto-rebuild.

## Channels

| Git ref | Channel | Example EVR |
|---------|---------|-------------|
| `main` | beta | `1.0.0-0.<date>git<sha>.beta` |
| `release/*` | rc | `1.0.0-0.<date>git<sha>.rc` |
| tag `vX.Y.Z` / `X.Y.Z` | stable | `X.Y.Z-1` |
| tag `…-rc.N` | rc | `X.Y.Z-0.N.rcNgit<sha>` |

Baseline from [`VERSION`](VERSION).

## COPR

Rebuilds are **manual** (webhook rebuild **off**; no Packit). Typical:

```bash
copr-cli build-package dsedgmen/devenv --name devenv-image-inspect
```

Package settings:

| Field | Value |
|-------|--------|
| SCM clone | `https://github.com/dsedgmen/devenv-image-inspect.git` |
| Spec | `devenv-image-inspect.spec` |
| Method | **make_srpm** (`.copr/Makefile`) |
| Committish | `main` (or a tag when building a release) |
| Webhook rebuild | **off** |

RPMs: `devenv-image-inspect`, `devenv-image-inspect-neovim`, `devenv-image-inspect-vim`.

## GitHub Actions

| Workflow | Trigger |
|----------|---------|
| `rpm.yml` | main / release / PRs |
| `release.yml` | version tags, or Actions UI (`workflow_dispatch`) |
| `security.yml` | push/PR (+ schedule) |

### Release from the Actions UI

1. Actions → **Release** → **Run workflow**
2. Branch: usually `main`
3. **tag**: `1.0.0` (stable) or `1.0.0-rc.1` (rc) — required
4. Optional: enable **dry_run** to build RPMs without publishing

That builds RPMs for the tag channel and (unless dry-run) creates the GitHub release
(and tag at the selected commit if it does not already exist).

### Release by pushing a tag

```bash
git tag -a 1.0.0 -m "devenv-image-inspect 1.0.0" && git push origin 1.0.0
```
