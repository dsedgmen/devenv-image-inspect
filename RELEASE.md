# Release & version framework

Used by GitHub Actions, Packit, and **COPR webhooks** (`.copr/Makefile`).

## Channels

| Git ref | Channel | Example EVR |
|---------|---------|-------------|
| `main` | beta | `1.0.0-0.<date>git<sha>.beta` |
| `release/*` | rc | `1.0.0-0.<date>git<sha>.rc` |
| tag `vX.Y.Z` / `X.Y.Z` | stable | `X.Y.Z-1` |
| tag `…-rc.N` | rc | `X.Y.Z-0.N.rcNgit<sha>` |

Baseline from [`VERSION`](VERSION).

## COPR

**Packit** (`.packit.yaml`) submits COPR builds — not the GitHub→COPR webhook.
Webhook auto-rebuild is **off** so creating feature branches/tags does not spam
rebuilds of `main`.

Package settings (manual / `copr-cli build-package` if needed):

| Field | Value |
|-------|--------|
| SCM clone | `https://github.com/dsedgmen/devenv-image-inspect.git` |
| Spec | `devenv-image-inspect.spec` |
| Method | **make_srpm** |
| Webhook rebuild | **off** |

Packit triggers: `main` / `release/*` commits, PRs, and GitHub releases.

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
