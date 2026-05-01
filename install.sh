#!/usr/bin/env bash
# install.sh — installs Git and OpenCode on Linux (apt/dnf/pacman/apk) and macOS.
# Companion to install.ps1 (Windows). Run with: bash install.sh
#
# Behavior:
#   - Detects the OS and distro, then uses the platform's preferred package manager.
#   - Skips anything already installed.
#   - Prints every external command before running it so the user can audit.
#   - Refuses to silently run as root; warns and asks for explicit confirmation.

set -euo pipefail
IFS=$'\n\t'

# --------------------------- pretty output ---------------------------

if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_INFO=$'\033[1;34m'; C_OK=$'\033[1;32m'; C_WARN=$'\033[1;33m'
    C_ERR=$'\033[1;31m'; C_DIM=$'\033[2m'; C_RST=$'\033[0m'
else
    C_INFO=; C_OK=; C_WARN=; C_ERR=; C_DIM=; C_RST=
fi

log()  { printf '%s[install]%s %s\n' "$C_INFO" "$C_RST" "$*"; }
ok()   { printf '%s[ ok ]%s   %s\n' "$C_OK"   "$C_RST" "$*"; }
warn() { printf '%s[warn]%s   %s\n' "$C_WARN" "$C_RST" "$*" >&2; }
err()  { printf '%s[err ]%s   %s\n' "$C_ERR"  "$C_RST" "$*" >&2; }
die()  { err "$*"; exit 1; }
run()  { printf '%s$ %s%s\n' "$C_DIM" "$*" "$C_RST"; "$@"; }

# --------------------------- helpers ---------------------------

have() { command -v "$1" >/dev/null 2>&1; }

confirm() {
    # confirm "prompt" — returns 0 on yes, 1 on no. Defaults to no.
    local prompt="$1" ans
    if [ ! -t 0 ]; then
        return 1
    fi
    printf '%s [y/N] ' "$prompt"
    read -r ans || return 1
    case "$ans" in
        [yY]|[yY][eE][sS]) return 0 ;;
        *) return 1 ;;
    esac
}

detect_os() {
    case "$(uname -s)" in
        Linux*)  echo linux ;;
        Darwin*) echo macos ;;
        *) die "Unsupported OS: $(uname -s). This script handles Linux and macOS; use install.ps1 on Windows." ;;
    esac
}

detect_distro() {
    if [ -r /etc/os-release ]; then
        # shellcheck disable=SC1091
        ( . /etc/os-release && printf '%s' "${ID:-unknown}" )
    else
        printf 'unknown'
    fi
}

ensure_not_root() {
    if [ "$(id -u)" -eq 0 ]; then
        warn "You are running as root. Tools below will be installed system-wide."
        warn "It is usually better to run this as your normal user; sudo is invoked only when needed."
        confirm "Continue as root?" || die "Aborted."
    fi
}

# sudo wrapper that is a no-op when already root, and is skipped on macOS for Homebrew.
sudo_if_needed() {
    if [ "$(id -u)" -eq 0 ]; then
        run "$@"
    elif have sudo; then
        run sudo "$@"
    else
        die "This step needs root privileges, but 'sudo' is not available. Re-run as root or install sudo."
    fi
}

# --------------------------- git installers ---------------------------

install_git_linux() {
    local distro; distro=$(detect_distro)
    log "Linux distro detected: $distro"
    case "$distro" in
        ubuntu|debian|linuxmint|pop|elementary|raspbian)
            export DEBIAN_FRONTEND=noninteractive
            sudo_if_needed apt-get update -y
            sudo_if_needed apt-get install -y --no-install-recommends git ca-certificates curl tar
            ;;
        fedora|rhel|centos|rocky|almalinux)
            sudo_if_needed dnf install -y git ca-certificates curl tar
            ;;
        arch|manjaro|endeavouros)
            # -Syu (full sync + upgrade) avoids partial-upgrade breakage on Arch;
            # -Sy followed by an install can leave the system in an inconsistent
            # state when repository indices and installed packages diverge.
            sudo_if_needed pacman -Syu --noconfirm --needed git ca-certificates curl tar
            ;;
        alpine)
            sudo_if_needed apk add --no-cache git ca-certificates curl tar
            ;;
        opensuse*|sles)
            sudo_if_needed zypper --non-interactive install git ca-certificates curl tar
            ;;
        *)
            die "Unsupported Linux distribution: '$distro'. Install Git manually from https://git-scm.com/install and re-run."
            ;;
    esac
}

install_git_macos() {
    if have brew; then
        run brew install git
        return
    fi

    # Trigger Apple's Command Line Tools installer; it includes Git.
    log "Homebrew not found. Triggering 'xcode-select --install' (a GUI prompt may appear)."
    log "After the install completes, re-run this script."
    if ! xcode-select -p >/dev/null 2>&1; then
        run xcode-select --install || true
    fi
    die "Re-run this script once Command Line Tools (or Homebrew) finishes installing."
}

ensure_git() {
    if have git; then
        ok "Git already installed: $(git --version)"
        return
    fi
    log "Git not found. Installing..."
    case "$1" in
        linux) install_git_linux ;;
        macos) install_git_macos ;;
    esac
    have git || die "Git installation appeared to succeed but 'git' is not on PATH."
    ok "Installed: $(git --version)"
}

# --------------------------- opencode installer ---------------------------

# OpenCode publishes an official installer at https://opencode.ai/install.
# We download it to a temp file, optionally verify against a pinned SHA-256,
# show a fingerprint plus the first few lines, then execute it. This is safer
# than the usual `curl ... | sh` because the script lands on disk first and
# can be inspected, pinned, or re-used offline.
OPENCODE_INSTALL_URL="https://opencode.ai/install"

# Compute the SHA-256 of a file, preferring shasum then sha256sum.
sha256_of() {
    if have shasum;       then shasum -a 256 "$1" | awk '{print $1}'
    elif have sha256sum;  then sha256sum "$1"     | awk '{print $1}'
    else                       printf ''
    fi
}

install_opencode() {
    local tmp
    tmp=$(mktemp -t opencode-install.XXXXXX)
    # shellcheck disable=SC2064
    trap "rm -f '$tmp'" RETURN

    log "Downloading OpenCode installer from $OPENCODE_INSTALL_URL"
    run curl --fail --silent --show-error --location \
        --proto '=https' --tlsv1.2 \
        --user-agent 'opencode-bootstrap/1.0' \
        --output "$tmp" \
        "$OPENCODE_INSTALL_URL"

    local size actual want
    size=$(wc -c <"$tmp" | tr -d ' ')
    log "Downloaded $size bytes."
    actual=$(sha256_of "$tmp")
    [ -n "$actual" ] && log "sha256: $actual"

    want="${OPENCODE_INSTALL_SHA256:-}"
    if [ -n "$want" ]; then
        # Lowercase compare to be lenient on user input casing.
        want_lc=$(printf '%s' "$want" | tr '[:upper:]' '[:lower:]')
        actual_lc=$(printf '%s' "$actual" | tr '[:upper:]' '[:lower:]')
        if [ -z "$actual_lc" ]; then
            die "OPENCODE_INSTALL_SHA256 was set but no sha256 utility was available to verify."
        fi
        if [ "$actual_lc" != "$want_lc" ]; then
            die "Checksum mismatch for OpenCode installer. expected=$want_lc actual=$actual_lc"
        fi
        log "Checksum OK (matches OPENCODE_INSTALL_SHA256)."
    else
        warn "No pinned checksum (OPENCODE_INSTALL_SHA256 unset) — only the displayed sha256 is your verification."
    fi

    log "First lines of the installer (audit before continuing):"
    sed -n '1,15p' "$tmp" | sed 's/^/    /'

    if [ -t 0 ]; then
        confirm "Run the OpenCode installer now?" || die "Aborted before running OpenCode installer."
    elif [ "${OPENCODE_INSTALL_YES:-}" = "1" ]; then
        warn "Non-interactive shell; OPENCODE_INSTALL_YES=1 set, proceeding."
    else
        die "Non-interactive shell and no consent given. Re-run interactively, or set OPENCODE_INSTALL_YES=1 (or pass --yes) to proceed."
    fi

    run bash "$tmp"
}

ensure_opencode() {
    if have opencode; then
        ok "OpenCode already installed: $(opencode --version 2>/dev/null || echo 'version unknown')"
        return
    fi
    log "OpenCode not found. Installing..."
    install_opencode

    # Pull the typical install dir into PATH for the verification step.
    if ! have opencode && [ -x "$HOME/.opencode/bin/opencode" ]; then
        export PATH="$HOME/.opencode/bin:$PATH"
    fi

    if have opencode; then
        ok "Installed: $(opencode --version 2>/dev/null || echo 'opencode (version unknown)')"
    else
        warn "OpenCode was installed but is not on PATH for this shell."
        warn "Open a new terminal or add \$HOME/.opencode/bin to your PATH."
    fi
}

# --------------------------- main ---------------------------

main() {
    # Parse top-level flags. --yes maps to the OPENCODE_INSTALL_YES env var so
    # the OpenCode auto-consent gate works regardless of how it was set.
    while [ "$#" -gt 0 ]; do
        case "$1" in
            --yes|-y) export OPENCODE_INSTALL_YES=1 ;;
            -h|--help)
                printf 'Usage: install.sh [--yes]\n'
                printf '  --yes, -y    Skip the OpenCode confirmation prompt (also: OPENCODE_INSTALL_YES=1)\n'
                exit 0
                ;;
            *) die "Unknown argument: $1" ;;
        esac
        shift
    done

    ensure_not_root

    local os; os=$(detect_os)
    log "Detected OS: $os"

    if ! have curl; then
        die "'curl' is required to bootstrap OpenCode. Install it (e.g. apt install curl) and re-run."
    fi

    ensure_git "$os"
    ensure_opencode

    ok "All done."
}

main "$@"
