# Bootstrap scripts: Git + OpenCode

Cross-platform installers for [Git](https://git-scm.com/) and [OpenCode](https://opencode.ai/).

| File          | Target                                  | Run as |
| ------------- | --------------------------------------- | ------ |
| `install`     | OS-detecting dispatcher (POSIX shells)  | normal user |
| `install.sh`  | Linux (apt/dnf/pacman/apk/zypper), macOS | normal user (will `sudo` when needed) |
| `install.ps1` | Windows (winget, falling back to direct download) | normal user (refuses to run as Administrator unless `-AllowAdmin`) |

All three are **idempotent** — anything already installed is skipped.

## Quick start

### One-liners

Hosted at <https://github.com/myasdeveloper/open-code-bundle-installer> and served via `raw.githubusercontent.com`. The `latest` tag floats to the most recent release; pin to a version (e.g. `v0.0.1`) for reproducibility.

**Linux / macOS / WSL / Git Bash:**
```sh
curl -fsSL https://raw.githubusercontent.com/myasdeveloper/open-code-bundle-installer/refs/tags/latest/install.sh | bash
```

**Windows (PowerShell):**
```powershell
irm https://raw.githubusercontent.com/myasdeveloper/open-code-bundle-installer/refs/tags/latest/install.ps1 | iex
```

> **Pinned (recommended for production):** swap `latest` for a specific version tag — e.g. `refs/tags/v0.0.1` — so the URL serves an immutable, audited revision.

### From a local checkout

**Linux / macOS / Git Bash / WSL / MSYS:**
```sh
bash install        # auto-detects OS and runs the right script
# or call directly:
bash install.sh
```

**Windows (PowerShell, unprivileged):**
```powershell
powershell -ExecutionPolicy Bypass -File .\install.ps1
```

## What gets installed

- **Git**
  - Linux: distro package manager (`apt`, `dnf`, `pacman`, `apk`, `zypper`).
  - macOS: Homebrew if present, else triggers Apple Command Line Tools.
  - Windows: `winget` if available, else the latest Git for Windows installer from the official `git-for-windows/git` GitHub release (silent install).
- **OpenCode**
  - Linux/macOS: official installer from `https://opencode.ai/install` (downloaded to disk, fingerprint shown, run after confirmation).
  - Windows: latest release ZIP from `github.com/anomalyco/opencode`, extracted to `%USERPROFILE%\.opencode\bin`, added to user `PATH`.

## OS detection

The `install` dispatcher uses `uname -s`:

| `uname -s`            | Action                                                |
| --------------------- | ----------------------------------------------------- |
| `Linux*`, `Darwin*`   | exec `install.sh`                                     |
| `CYGWIN*`/`MINGW*`/`MSYS*` | exec `install.ps1` via `powershell.exe` or `pwsh` |
| anything else         | error out                                             |

Native Windows shells (`cmd.exe`, plain PowerShell) cannot execute the `install` bash script — call `install.ps1` directly.

## Security model

- All downloads use **HTTPS only**, with TLS 1.2 minimum. The Windows script refuses non-HTTPS URLs; `install.sh` passes `--proto '=https' --tlsv1.2` to `curl`.
- `install.sh` writes the OpenCode installer to a temp file, prints its size and SHA-256, shows the first 15 lines, and asks for confirmation before executing. This is a deliberately stricter alternative to the usual `curl … | sh`.
- `install.ps1` refuses to run as Administrator unless `-AllowAdmin` is passed (none of the operations need elevation).
- `install.sh` refuses to silently run as `root`; it asks for explicit confirmation.
- Neither script pins SHA-256 hashes for upstream artifacts (releases vary). The hashes are **logged** for your audit, not enforced. If you require pinning, fetch the artifact, record the hash, and pass `-ExpectedSha256` to the PS download helper or modify `install.sh` to compare.
- Inspect both scripts before piping them to a shell — that is the whole point of having them on disk.

## Common flags / env vars

| Variable / flag                       | Effect                                                                                                  |
| ------------------------------------- | ------------------------------------------------------------------------------------------------------- |
| `NO_COLOR=1`                          | Disables ANSI colors in `install.sh` / `install`.                                                       |
| `--yes` / `OPENCODE_INSTALL_YES=1`    | (`install` / `install.sh`) Required to run the OpenCode installer in a non-interactive shell.           |
| `OPENCODE_INSTALL_SHA256=<hex>`       | (`install.sh`) Pin the SHA-256 of the OpenCode bootstrap script. Mismatch aborts the install.           |
| `-AllowAdmin`                         | (`install.ps1`) Permit running as Administrator.                                                        |
| `-OpencodeSha256 <hex>` / `OPENCODE_SHA256` | (`install.ps1`) Pin the SHA-256 of the OpenCode CLI archive. Falls back to GitHub's `digest` field. |
| `-GitSha256 <hex>`                    | (`install.ps1`) Pin the SHA-256 of the Git for Windows installer (used only when winget is missing).    |

### A note on checksum verification

- The Windows script auto-pins to GitHub's per-asset `digest` field (`sha256:…`) when present, and aborts on mismatch. Pass `-OpencodeSha256` / `-GitSha256` to override or to enforce a specific known-good hash.
- The Unix script does **not** auto-pin the OpenCode bootstrap (the URL `https://opencode.ai/install` is a moving target). For unattended/CI usage, fetch the script once, record its SHA-256, and pass it via `OPENCODE_INSTALL_SHA256=<hex>`. Without that, you are trusting TLS + your own audit of the printed first 15 lines.

## Troubleshooting

- **`'git' not found after install`** — open a new terminal. The current shell's `PATH` is refreshed where possible, but some Windows updates only land in newly-spawned processes.
- **`winget not found`** — common on Windows Server or stripped-down images. The script automatically falls back to the official Git for Windows installer.
- **macOS first run prompts for Command Line Tools** — let the GUI installer finish, then re-run `bash install.sh`.
- **`Unsupported Linux distribution`** — install Git via your package manager and re-run; the OpenCode portion will then proceed.

## Versions

Releases are tagged at <https://github.com/myasdeveloper/open-code-bundle-installer/tags>. The `latest` tag is moved forward each release; pinned tags (e.g. `v0.0.1`) are immutable.
