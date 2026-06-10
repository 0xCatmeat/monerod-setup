#!/bin/bash
# Check for and install verified Monero CLI updates.
# Companion to monerod-setup.sh, updates the binaries it installed and nothing else.
# Usage: sudo ./monerod-update.sh [--yes]
# Requires: Debian/Ubuntu, root, amd64 or aarch64.

set -euo pipefail

readonly MONERO_DL_BASE="https://downloads.getmonero.org/cli"
readonly MONERO_HASHES_URL="https://www.getmonero.org/downloads/hashes.txt"
readonly MONERO_GPG_KEY_URL="https://raw.githubusercontent.com/monero-project/monero/master/utils/gpg_keys/binaryfate.asc"
readonly MONERO_GPG_FINGERPRINT="81AC591FE9C4B65C5806AFC3F0AF4D462A0BDF92"
readonly BIN_DIR="/usr/local/bin"
readonly BACKUP_BASE="/var/backups/monero"

ASSUME_YES=false
ARCH=""
INSTALLED_VERSION=""
LATEST_VERSION=""
LATEST_ARCHIVE=""
LATEST_SHA256=""
WORK_DIR=""
BACKUP_DIR=""
SERVICE_WAS_ACTIVE=false
UPDATE_LIST=()

if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    BOLD='\033[1m';      RED='\033[0;31m';  GREEN='\033[0;32m'
    YELLOW='\033[0;33m'; BLUE='\033[0;34m'; ORANGE='\033[38;5;208m'; NC='\033[0m'
else
    BOLD=''; RED=''; GREEN=''; YELLOW=''; BLUE=''; ORANGE=''; NC=''
fi

TMP_PATHS=()
cleanup_tmp() {
    [[ ${#TMP_PATHS[@]} -gt 0 ]] || return 0
    rm -rf -- "${TMP_PATHS[@]}"
}
trap cleanup_tmp EXIT

info()  { echo -e "  ${BLUE}[*]${NC} $*"; }
ok()    { echo -e "  ${GREEN}[+]${NC} $*"; }
warn()  { echo -e "  ${YELLOW}[!]${NC} $*" >&2; }
die()   { echo -e "  ${RED}[X]${NC} $*" >&2; exit 1; }

print_banner() {
    echo ""
    echo -e "  ${ORANGE}${BOLD}monerod-update${NC}"
    echo "  Verified updater for Monero nodes installed with monerod-setup"
    echo ""
}

ask_yes_no() {
    local prompt="$1"
    local default="$2"
    local answer suffix
    case "$default" in
        true) suffix="[Y/n]" ;;
        false) suffix="[y/N]" ;;
        *) die "Internal error: invalid yes/no default for ${prompt}" ;;
    esac

    while true; do
        printf '  %s %s: ' "$prompt" "$suffix" >&2
        read -r answer
        if [[ -z "$answer" ]]; then
            $default && return 0 || return 1
        fi
        case "$answer" in
            y|Y|yes|YES|Yes) return 0 ;;
            n|N|no|NO|No) return 1 ;;
            *) warn "Please answer yes or no." ;;
        esac
    done
}

parse_flags() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --yes) ASSUME_YES=true ;;
            *) die "Unknown option: $1. The only option is --yes (skip the confirmation prompt)." ;;
        esac
        shift
    done
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        die "This script must be run as root (use sudo)."
    fi
}

detect_arch() {
    if [[ "$(uname -s)" != "Linux" ]]; then
        die "This script only runs on Linux."
    fi
    local arch
    arch="$(uname -m)"
    case "$arch" in
        x86_64)  ARCH="x64" ;;
        aarch64) ARCH="armv8" ;;
        *)       die "Unsupported architecture: $arch. Only amd64 and arm64 are supported." ;;
    esac
}

# Prints the version of the monerod binary on disk, or nothing if unreadable.
monerod_version() {
    "${BIN_DIR}/monerod" --version 2>/dev/null | grep -oE 'v[0-9]+(\.[0-9]+)+' | head -n1 || true
}

detect_installed_version() {
    if [[ ! -x "${BIN_DIR}/monerod" ]]; then
        die "monerod not found at ${BIN_DIR}/monerod. Install it first: sudo ./monerod-setup.sh"
    fi
    local found
    found="$(command -v monerod || true)"
    if [[ -n "$found" && "$found" != "${BIN_DIR}/monerod" ]]; then
        die "Found monerod at ${found} instead of ${BIN_DIR}. This updater only manages monerod-setup installs."
    fi
    INSTALLED_VERSION="$(monerod_version)"
    if [[ -z "$INSTALLED_VERSION" ]]; then
        die "Could not read a version from ${BIN_DIR}/monerod --version. The binary may be damaged."
    fi
    info "Installed version: ${INSTALLED_VERSION}"
}

# Same trust chain as monerod-setup.sh: binaryFate's key from the Monero
# source repo, fingerprint pinned, hashes.txt clearsigned.
fetch_latest_version() {
    info "Checking the latest release..."

    local tmpdir gpghome
    tmpdir="$(mktemp -d)"
    gpghome="$(mktemp -d)"
    chmod 700 "$gpghome"
    TMP_PATHS+=("$tmpdir" "$gpghome")

    local keyfile="${tmpdir}/binaryfate.asc"
    wget -qO "$keyfile" "$MONERO_GPG_KEY_URL" || die "Failed to download binaryFate GPG key"
    GNUPGHOME="$gpghome" gpg --quiet --import "$keyfile" 2>/dev/null || die "Failed to import binaryFate GPG key"

    if ! GNUPGHOME="$gpghome" gpg --list-keys --with-colons "$MONERO_GPG_FINGERPRINT" &>/dev/null; then
        die "GPG key fingerprint mismatch. Expected: $MONERO_GPG_FINGERPRINT. Aborting."
    fi

    wget -q "${MONERO_HASHES_URL}" -O "${tmpdir}/hashes.txt" || die "Failed to download hashes.txt"
    if ! GNUPGHOME="$gpghome" gpg --quiet --verify "${tmpdir}/hashes.txt" 2>/dev/null; then
        die "GPG signature verification of hashes.txt FAILED. Aborting."
    fi
    ok "GPG signature verified"

    # shellcheck disable=SC2016  # $1/$2 are awk syntax, not shell expansions
    LATEST_ARCHIVE="$(awk -v a="$ARCH" '$2 ~ ("^monero-linux-" a "-v[0-9].*\\.tar\\.bz2$") {print $2; exit}' "${tmpdir}/hashes.txt")"
    if [[ -z "$LATEST_ARCHIVE" ]]; then
        die "No monero-linux-${ARCH} archive found in the signed hash file. Aborting."
    fi
    # shellcheck disable=SC2016
    LATEST_SHA256="$(awk -v f="$LATEST_ARCHIVE" '$2 == f {print $1; exit}' "${tmpdir}/hashes.txt")"
    if [[ -z "$LATEST_SHA256" ]]; then
        die "Could not find hash for ${LATEST_ARCHIVE} in hashes.txt"
    fi
    LATEST_VERSION="${LATEST_ARCHIVE#"monero-linux-${ARCH}-"}"
    LATEST_VERSION="${LATEST_VERSION%.tar.bz2}"
    info "Latest signed release: ${LATEST_VERSION}"
}

# Exits unless the latest release is newer than what's installed.
compare_versions() {
    local inst="${INSTALLED_VERSION#v}" latest="${LATEST_VERSION#v}"
    if [[ "$inst" == "$latest" ]]; then
        echo ""
        ok "monerod ${INSTALLED_VERSION} is already the latest release. Nothing to do."
        exit 0
    fi
    if [[ "$(printf '%s\n%s\n' "$inst" "$latest" | sort -V | tail -n1)" == "$inst" ]]; then
        echo ""
        warn "Installed ${INSTALLED_VERSION} is newer than the latest release ${LATEST_VERSION}. Not downgrading."
        exit 0
    fi
}

download_and_verify() {
    info "Downloading ${LATEST_ARCHIVE}..."
    WORK_DIR="$(mktemp -d)"
    TMP_PATHS+=("$WORK_DIR")

    wget -q --show-progress -O "${WORK_DIR}/${LATEST_ARCHIVE}" "${MONERO_DL_BASE}/${LATEST_ARCHIVE}" || die "Failed to download ${LATEST_ARCHIVE}"

    local actual
    actual="$(sha256sum "${WORK_DIR}/${LATEST_ARCHIVE}" | awk '{print $1}')"
    if [[ "$LATEST_SHA256" != "$actual" ]]; then
        die "SHA256 mismatch!\n  Expected: ${LATEST_SHA256}\n  Got:      ${actual}"
    fi
    ok "SHA256 verified"

    tar -xjf "${WORK_DIR}/${LATEST_ARCHIVE}" -C "$WORK_DIR" --strip-components=1

    # Update only the binaries that are both in the archive and already installed
    local src name
    for src in "${WORK_DIR}"/monero*; do
        name="$(basename "$src")"
        if [[ -f "$src" && -x "$src" && -f "${BIN_DIR}/${name}" ]]; then
            UPDATE_LIST+=("$name")
        fi
    done
    if [[ ${#UPDATE_LIST[@]} -eq 0 ]]; then
        die "No installed binaries matched the archive contents. Aborting."
    fi
}

stop_service() {
    if [[ -f /etc/systemd/system/monerod.service ]] && systemctl is-active --quiet monerod; then
        SERVICE_WAS_ACTIVE=true
        info "Stopping monerod gracefully (this can take a moment)..."
        systemctl stop monerod || die "Failed to stop monerod. Binaries were not touched."
        if systemctl is-active --quiet monerod; then
            die "monerod is still running after stop. Binaries were not touched."
        fi
        ok "monerod stopped"
    elif pgrep -x monerod &>/dev/null; then
        die "A monerod process is running outside systemd. Stop it yourself, then re-run this script."
    else
        info "monerod is not running, updating binaries only."
    fi
}

backup_binaries() {
    BACKUP_DIR="${BACKUP_BASE}/${INSTALLED_VERSION}"
    mkdir -p "$BACKUP_DIR"
    local name
    for name in "${UPDATE_LIST[@]}"; do
        cp -p "${BIN_DIR}/${name}" "${BACKUP_DIR}/"
    done
    ok "Previous binaries backed up to ${BACKUP_DIR}/"
}

install_binaries() {
    local name
    for name in "${UPDATE_LIST[@]}"; do
        install -m 755 "${WORK_DIR}/${name}" "${BIN_DIR}/"
    done

    local new_version
    new_version="$(monerod_version)"
    if [[ "$new_version" != "$LATEST_VERSION" ]]; then
        warn "Installed monerod reports ${new_version:-nothing} instead of ${LATEST_VERSION}."
        die "Restore the previous binaries with:\n      sudo install -m 755 ${BACKUP_DIR}/* ${BIN_DIR}/"
    fi
    ok "Monero ${LATEST_VERSION} installed to ${BIN_DIR}/"
}

restart_service() {
    $SERVICE_WAS_ACTIVE || return 0
    info "Starting monerod..."
    systemctl start monerod || true
    sleep 5
    if ! systemctl is-active --quiet monerod; then
        warn "monerod failed to start after the update. Recent log lines:"
        journalctl -u monerod -n 20 --no-pager || true
        echo ""
        warn "Restore the previous binaries with:"
        echo "      sudo install -m 755 ${BACKUP_DIR}/* ${BIN_DIR}/ && sudo systemctl start monerod"
        exit 1
    fi
    ok "monerod is running"
}

print_summary() {
    echo ""
    ok "${BOLD}Update complete: ${INSTALLED_VERSION} -> ${LATEST_VERSION}${NC}"
    echo "      Updated:  ${UPDATE_LIST[*]}"
    echo "      Backup:   ${BACKUP_DIR}/"
    if $SERVICE_WAS_ACTIVE; then
        echo "      Watch it: sudo journalctl -u monerod -f"
    fi
    echo ""
}

main() {
    parse_flags "$@"
    print_banner
    require_root
    detect_arch
    detect_installed_version
    fetch_latest_version
    compare_versions

    echo ""
    info "${BOLD}Update available: ${INSTALLED_VERSION} -> ${LATEST_VERSION}${NC}"
    if ! $ASSUME_YES; then
        if [[ ! -t 0 ]]; then
            die "stdin is not a terminal. Use --yes for non-interactive updates."
        fi
        if ! ask_yes_no "Install the update now?" true; then
            info "No changes made."
            exit 0
        fi
    fi

    download_and_verify
    stop_service
    backup_binaries
    install_binaries
    restart_service
    print_summary
}

main "$@"
