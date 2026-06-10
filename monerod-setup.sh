#!/bin/bash
# Install monerod with optional Tor support.
# Usage: sudo ./monerod-setup.sh [OPTIONS]
# Requires: Debian/Ubuntu, root, amd64 or aarch64.

set -euo pipefail

# Constants
readonly MONERO_DL_BASE="https://downloads.getmonero.org/cli"
readonly MONERO_HASHES_URL="https://www.getmonero.org/downloads/hashes.txt"
readonly MONERO_GPG_KEY_URL="https://raw.githubusercontent.com/monero-project/monero/master/utils/gpg_keys/binaryfate.asc"
readonly MONERO_GPG_FINGERPRINT="81AC591FE9C4B65C5806AFC3F0AF4D462A0BDF92"
readonly TOR_GPG_FINGERPRINT="A3C4F0F979CAA22CDBA8F512EE8CBC9E886DDD89"
readonly TOR_GPG_KEY_URL="https://deb.torproject.org/torproject.org/${TOR_GPG_FINGERPRINT}.asc"
SCRIPT_NAME="$(basename "$0")"
readonly SCRIPT_NAME
readonly LOG_FILE="/var/log/monero/install.log"
readonly BAN_LIST_URL="https://raw.githubusercontent.com/Boog900/monero-ban-list/main/ban_list.txt"
readonly BAN_LIST_PATH="/etc/monero/ban_list.txt"
readonly BAN_LIST_UPDATER="/usr/local/bin/monero-update-ban-list"
# Ban list signing keys and detached signatures.
readonly BAN_LIST_BOOG900_KEY_URL="https://raw.githubusercontent.com/Cuprate/cuprate/main/misc/gpg_keys/boog900.asc"
readonly BAN_LIST_RUCKNIUM_KEY_URL="https://rucknium.me/pgp.txt"
readonly BAN_LIST_RUCKNIUM_KEY_FALLBACK="https://gist.githubusercontent.com/Rucknium/262526e37732241bb0e676c670b8c60d/raw"
readonly BAN_LIST_JEFFRO256_KEY_URL="https://raw.githubusercontent.com/monero-project/monero/master/utils/gpg_keys/jeffro256.asc"
readonly BAN_LIST_BOOG900_SIG_URL="https://raw.githubusercontent.com/Boog900/monero-ban-list/main/sigs/boog900.sig"
readonly BAN_LIST_RUCKNIUM_SIG_URL="https://raw.githubusercontent.com/Boog900/monero-ban-list/main/sigs/Rucknium.sig"
readonly BAN_LIST_JEFFRO256_SIG_URL="https://raw.githubusercontent.com/Boog900/monero-ban-list/main/sigs/jeffro256.sig"
readonly BAN_LIST_BOOG900_FP="37AA6F0F4776A897EEA44E5CAD8B0A2CF7599219"
readonly BAN_LIST_RUCKNIUM_FP="5D5E08A2389DF225ABD0781B291E0C229D631697"
readonly BAN_LIST_JEFFRO256_FP="2EAAC930E6B90CB019C01E806F79797A6E392442"

# Defaults (overridden by flags)
NODE_TYPE="pruned"
DATA_DIR="/var/lib/monero"
RPC_USER="monero"
RPC_PASSWORD=""
RPC_PASSWORD_AUTO=true
PUBLIC_P2P=false
INSTALL_TOR=false
USE_BOOTSTRAP=true
BOOTSTRAP_ADDR="node.sethforprivacy.com:18089"
BANDWIDTH_DOWN=8192
BANDWIDTH_UP=4096
SKIP_SYSTEMD=false
INSTALL_BAN_LIST=true
INTERACTIVE=false
DRY_RUN=false
# Color helpers (skip if not a tty)
if [[ -t 1 ]]; then
    BOLD='\033[1m';    RED='\033[0;31m';   GREEN='\033[0;32m'
    YELLOW='\033[0;33m'; BLUE='\033[0;34m'; NC='\033[0m'
else
    BOLD=''; RED=''; GREEN=''; YELLOW=''; BLUE=''; NC=''
fi

# Utility functions
info()  { echo -e "  ${BLUE}[*]${NC} $*"; }
ok()    { echo -e "  ${GREEN}[+]${NC} $*"; }
warn()  { echo -e "  ${YELLOW}[!]${NC} $*" >&2; }
die()   { echo -e "  ${RED}[X]${NC} $*" >&2; exit 1; }

log() {
    mkdir -p "$(dirname "$LOG_FILE")"
    echo "[$(date '+%Y-%m-%d %H:%M:%S')] $*" >> "$LOG_FILE"
}

check_cmd() { command -v "$1" &>/dev/null; }

require_value() {
    local flag="$1"
    local value="${2:-}"
    if [[ -z "$value" || "$value" == --* ]]; then
        die "${flag} requires a value. Run '${SCRIPT_NAME} --help' for usage."
    fi
}

validate_number() {
    local flag="$1"
    local value="$2"
    if [[ ! "$value" =~ ^[0-9]+$ ]]; then
        die "${flag} must be a non-negative integer."
    fi
}

validate_no_whitespace() {
    local flag="$1"
    local value="$2"
    if [[ "$value" =~ [[:space:]] ]]; then
        die "${flag} cannot contain whitespace."
    fi
}

validate_rpc_password() {
    if [[ -z "$RPC_PASSWORD" ]]; then
        die "RPC password cannot be empty."
    fi
    if [[ "$RPC_PASSWORD" == *:* ]]; then
        die "RPC password cannot contain ':' because monerod stores RPC login as user:password."
    fi
    validate_no_whitespace "RPC password" "$RPC_PASSWORD"
}

validate_config() {
    case "$NODE_TYPE" in full|pruned) ;; *) die "--node-type must be 'full' or 'pruned'" ;; esac
    [[ "$DATA_DIR" == /* ]] || die "--data-dir must be an absolute path."
    validate_no_whitespace "--data-dir" "$DATA_DIR"
    case "$DATA_DIR" in
        /|/bin|/bin/*|/boot|/boot/*|/dev|/dev/*|/etc|/etc/*|/home|/home/*|/proc|/proc/*|/root|/root/*|/run|/run/*|/sbin|/sbin/*|/sys|/sys/*|/tmp|/tmp/*|/usr|/usr/*|/var|/var/log|/var/log/*|/var/tmp|/var/tmp/*)
            die "--data-dir points at a system directory. Choose a dedicated directory such as /var/lib/monero or /mnt/monero."
            ;;
    esac
    if [[ ! "$RPC_USER" =~ ^[A-Za-z0-9._-]+$ ]]; then
        die "--rpc-user may contain only letters, numbers, dots, underscores, and hyphens."
    fi
    if ! $RPC_PASSWORD_AUTO; then
        validate_rpc_password
    fi
    validate_no_whitespace "--bootstrap-addr" "$BOOTSTRAP_ADDR"
    validate_number "--bandwidth-down" "$BANDWIDTH_DOWN"
    validate_number "--bandwidth-up" "$BANDWIDTH_UP"
}

generate_random_password() {
    local password
    password="$(LC_ALL=C tr -dc 'A-Za-z0-9' < /dev/urandom 2>/dev/null | head -c 24 || true)"
    if [[ ${#password} -ne 24 ]]; then
        die "Failed to generate a random RPC password."
    fi
    printf '%s' "$password"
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

ask_text() {
    local prompt="$1"
    local default="$2"
    local answer
    printf '  %s [%s]: ' "$prompt" "$default" >&2
    read -r answer
    if [[ -z "$answer" ]]; then
        printf '%s' "$default"
    else
        printf '%s' "$answer"
    fi
}

ask_absolute_path() {
    local prompt="$1"
    local default="$2"
    local answer
    while true; do
        answer="$(ask_text "$prompt" "$default")"
        if [[ "$answer" == /* ]]; then
            printf '%s' "$answer"
            return 0
        fi
        warn "Please enter an absolute path, for example /var/lib/monero."
    done
}

ask_number() {
    local prompt="$1"
    local default="$2"
    local answer
    while true; do
        answer="$(ask_text "$prompt" "$default")"
        if [[ "$answer" =~ ^[0-9]+$ ]]; then
            printf '%s' "$answer"
            return 0
        fi
        warn "Please enter a non-negative integer."
    done
}

ask_node_type() {
    local answer default_choice
    if [[ "$NODE_TYPE" == "full" ]]; then
        default_choice=2
    else
        default_choice=1
    fi

    echo "" >&2
    echo "  Node type:" >&2
    echo "    1) Pruned node - recommended for most personal nodes" >&2
    echo "    2) Full node - stores the full blockchain" >&2
    while true; do
        printf '  Choose node type [%s]: ' "$default_choice" >&2
        read -r answer
        answer="${answer:-$default_choice}"
        case "$answer" in
            1) NODE_TYPE="pruned"; return 0 ;;
            2) NODE_TYPE="full"; return 0 ;;
            *) warn "Choose 1 for pruned or 2 for full." ;;
        esac
    done
}

prompt_rpc_password() {
    local input
    echo "" >&2
    printf '  RPC password (press Enter to generate random, no spaces or ":", input hidden): ' >&2
    if [[ -t 0 ]]; then
        read -r -s input
    else
        read -r input
    fi
    echo "" >&2
    if [[ -z "$input" ]]; then
        RPC_PASSWORD="$(generate_random_password)"
        echo -e "  ${GREEN}[+]${NC} Generated a random RPC password" >&2
    else
        RPC_PASSWORD="$input"
        echo -e "  ${GREEN}[+]${NC} Using provided RPC password" >&2
    fi
    RPC_PASSWORD_AUTO=false
    echo "" >&2
}

interactive_setup() {
    echo -e "  ${BLUE}[*]${NC} Interactive Monero node setup" >&2
    echo "  Press Enter to accept the default shown in brackets." >&2

    ask_node_type
    DATA_DIR="$(ask_absolute_path "Blockchain data directory" "$DATA_DIR")"
    RPC_USER="$(ask_text "Restricted RPC username" "$RPC_USER")"
    [[ -n "$RPC_USER" ]] || die "RPC username cannot be empty."

    if ask_yes_no "Enable Tor hidden service for remote wallet access?" "$INSTALL_TOR"; then
        INSTALL_TOR=true
    else
        INSTALL_TOR=false
    fi

    if ask_yes_no "Advertise P2P so other Monero nodes can discover you?" "$PUBLIC_P2P"; then
        PUBLIC_P2P=true
    else
        PUBLIC_P2P=false
    fi

    if ask_yes_no "Use a bootstrap daemon during first sync?" "$USE_BOOTSTRAP"; then
        USE_BOOTSTRAP=true
        BOOTSTRAP_ADDR="$(ask_text "Bootstrap daemon address" "$BOOTSTRAP_ADDR")"
        [[ -n "$BOOTSTRAP_ADDR" ]] || die "Bootstrap daemon address cannot be empty."
    else
        USE_BOOTSTRAP=false
    fi

    BANDWIDTH_DOWN="$(ask_number "Download limit in kB/s, 0 for unlimited" "$BANDWIDTH_DOWN")"
    BANDWIDTH_UP="$(ask_number "Upload limit in kB/s, 0 for unlimited" "$BANDWIDTH_UP")"

    if ask_yes_no "Create a systemd service?" "$([[ "$SKIP_SYSTEMD" == true ]] && echo false || echo true)"; then
        SKIP_SYSTEMD=false
    else
        SKIP_SYSTEMD=true
    fi

    if ask_yes_no "Install and auto-update the verified spy-node ban list?" "$INSTALL_BAN_LIST"; then
        INSTALL_BAN_LIST=true
    else
        INSTALL_BAN_LIST=false
    fi

    if $RPC_PASSWORD_AUTO; then
        prompt_rpc_password
    else
        echo -e "  ${GREEN}[+]${NC} Using RPC password from --rpc-password" >&2
        echo "" >&2
    fi
}

usage() {
    cat <<EOF
${BOLD}Usage:${NC} ${SCRIPT_NAME} [OPTIONS]

Install Monero daemon (monerod) with optional Tor hidden service.
With no options, installs a private pruned node with local-only RPC.

${BOLD}Options:${NC}
  --node-type TYPE        full or pruned (default: pruned)
  --data-dir PATH         blockchain data directory (default: /var/lib/monero)
  --rpc-user USER         restricted RPC username (default: monero)
  --rpc-password PASS     restricted RPC password (default: prompt)
  --public-p2p            advertise P2P and accept more inbound peers. RPC stays local-only
  --public-node           same as --public-p2p
  --tor                   use or install Tor and configure hidden service
  --no-bootstrap          disable bootstrap daemon for initial sync
  --bootstrap-addr ADDR   bootstrap daemon address (default: node.sethforprivacy.com:18089)
  --bandwidth-down KBPS   download limit in kB/s (default: 8192, 0=unlimited)
  --bandwidth-up KBPS     upload limit in kB/s (default: 4096, 0=unlimited)
  --no-systemd            skip systemd service creation
  --no-ban-list           skip ban list download and auto-update timer
  --interactive           guided terminal setup
  --dry-run               show the install plan and exit without changing anything
  --help                  show this help

${BOLD}Examples:${NC}
  ${SCRIPT_NAME}                                 # private pruned node, local RPC only
  ${SCRIPT_NAME} --interactive                   # guided terminal setup
  ${SCRIPT_NAME} --interactive --dry-run         # test the guided setup safely
  ${SCRIPT_NAME} --node-type pruned --tor         # pruned node with Tor
  ${SCRIPT_NAME} --tor --public-p2p               # advertised P2P node with Tor

${BOLD}After install:${NC}
  sudo systemctl start monerod          # start the daemon
  sudo journalctl -u monerod -f         # watch sync
EOF
    exit 0
}

parse_flags() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help)      usage ;;
            --node-type) require_value "$1" "${2:-}"; NODE_TYPE="$2"; shift ;;
            --data-dir)  require_value "$1" "${2:-}"; DATA_DIR="$2"; shift ;;
            --rpc-user)  require_value "$1" "${2:-}"; RPC_USER="$2"; shift ;;
            --rpc-password) require_value "$1" "${2:-}"; RPC_PASSWORD="$2"; RPC_PASSWORD_AUTO=false; shift ;;
            --public-p2p)   PUBLIC_P2P=true ;;
            --public-node)
                PUBLIC_P2P=true
                warn "--public-node still works, but --public-p2p is clearer. This only advertises P2P and doesn't expose clearnet RPC."
                ;;
            --tor)          INSTALL_TOR=true ;;
            --no-bootstrap) USE_BOOTSTRAP=false ;;
            --bootstrap-addr) require_value "$1" "${2:-}"; BOOTSTRAP_ADDR="$2"; shift ;;
            --bandwidth-down) require_value "$1" "${2:-}"; BANDWIDTH_DOWN="$2"; shift ;;
            --bandwidth-up)   require_value "$1" "${2:-}"; BANDWIDTH_UP="$2"; shift ;;
            --no-systemd)  SKIP_SYSTEMD=true ;;
            --no-ban-list) INSTALL_BAN_LIST=false ;;
            --interactive) INTERACTIVE=true ;;
            --dry-run)     DRY_RUN=true ;;
            *) die "Unknown option: $1" ;;
        esac
        shift
    done

    validate_config
}

print_install_plan() {
    info "Install plan:"
    echo "    Node type:      ${NODE_TYPE}"
    echo "    Data directory: ${DATA_DIR}"
    echo "    RPC user:       ${RPC_USER}"
    echo "    RPC:            restricted, clearnet local-only on 127.0.0.1:18089"
    if $INSTALL_TOR; then
        echo "    RPC over Tor:   onion RPC will be added on port 18089"
    fi
    echo "    Public P2P:     ${PUBLIC_P2P}"
    echo "    Tor:            ${INSTALL_TOR}"
    echo "    Bootstrap:      ${USE_BOOTSTRAP}"
    if $USE_BOOTSTRAP; then
        echo "    Bootstrap addr: ${BOOTSTRAP_ADDR}"
    fi
    echo "    Download cap:   ${BANDWIDTH_DOWN} kB/s"
    echo "    Upload cap:     ${BANDWIDTH_UP} kB/s"
    if ! $SKIP_SYSTEMD; then
        echo "    Systemd unit:   yes"
    else
        echo "    Systemd unit:   no"
    fi
    echo "    Ban list:       ${INSTALL_BAN_LIST}"
    echo "    Dry run:        ${DRY_RUN}"
}

require_root() {
    if [[ $EUID -ne 0 ]]; then
        die "This script must be run as root (use sudo)."
    fi
}

preflight() {
    require_root

    info "Running pre-flight checks..."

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

    if [[ -f /etc/os-release ]]; then
        local distro_id
        # shellcheck disable=SC1091
        distro_id="$(source /etc/os-release 2>/dev/null && echo "${ID:-unknown}")"
        case "$distro_id" in
            debian|ubuntu) ;;
            *) warn "This script is designed for Debian/Ubuntu. Your distro: ${distro_id}. Proceeding anyway..." ;;
        esac
    fi

    local free_kb
    free_kb=$(df -k "$(dirname "$DATA_DIR")" 2>/dev/null | awk 'NR==2 {print $4}') || free_kb=0
    local free_gb=$((free_kb / 1024 / 1024))
    if [[ "$NODE_TYPE" == "full" ]]; then
        if [[ $free_gb -lt 400 ]]; then
            warn "Less than 400 GB free (${free_gb} GB). Full node may not fit. Continue anyway."
        fi
    else
        if [[ $free_gb -lt 200 ]]; then
            warn "Less than 200 GB free (${free_gb} GB). Pruned node (~100 GB) may be tight. Continue anyway."
        fi
    fi

    ok "Pre-flight checks passed (arch: ${ARCH}, free: ~${free_gb} GB)"
}

# Install system dependencies
install_dependencies() {
    info "Installing system dependencies..."

    # Debian ISO installs can leave stale cdrom sources.
    if [[ -f /etc/apt/sources.list ]]; then
        sed -i 's/^deb cdrom:/# deb cdrom:/' /etc/apt/sources.list 2>/dev/null || true
    fi
    if ls /etc/apt/sources.list.d/*.sources &>/dev/null; then
        sed -i '/cdrom:/Id' /etc/apt/sources.list.d/*.sources 2>/dev/null || true
    fi

    apt-get update -qq
    apt-get install -y -qq wget bzip2 gnupg curl > /dev/null

    ok "Dependencies installed"
}

# Create system user and directories
setup_user_and_dirs() {
    info "Setting up monero user and directories..."

    if ! id monero &>/dev/null; then
        useradd --system --no-create-home --shell /usr/sbin/nologin monero
        ok "Created 'monero' system user"
    else
        ok "System user 'monero' already exists"
    fi

    mkdir -p "${DATA_DIR}/.bitmonero" /var/log/monero /etc/monero
    chown -R monero:monero "${DATA_DIR}/.bitmonero" /var/log/monero
    chmod 750 "${DATA_DIR}/.bitmonero" /var/log/monero

    ok "Directories created and permissions set"
}

# Download and verify Monero binaries
install_monero() {
    info "Downloading and verifying the latest Monero CLI..."

    local tmpdir gpghome
    tmpdir="$(mktemp -d)"
    gpghome="$(mktemp -d)"
    chmod 700 "$gpghome"
    trap 'rm -rf "$tmpdir" "$gpghome"; trap - RETURN' RETURN

    # Import binaryFate's key from Monero's source repo, not a keyserver.
    info "  Importing binaryFate GPG key..."
    local keyfile="${tmpdir}/binaryfate.asc"
    wget -qO "$keyfile" "$MONERO_GPG_KEY_URL" || die "Failed to download binaryFate GPG key"
    GNUPGHOME="$gpghome" gpg --quiet --import "$keyfile" 2>/dev/null || die "Failed to import binaryFate GPG key"

    # Verify fingerprint
    if ! GNUPGHOME="$gpghome" gpg --list-keys --with-colons "$MONERO_GPG_FINGERPRINT" &>/dev/null; then
        die "GPG key fingerprint mismatch. Expected: $MONERO_GPG_FINGERPRINT. Aborting."
    fi

    # Download and verify hashes.txt (clearsigned PGP document)
    info "  Downloading and verifying hash file..."
    wget -q "${MONERO_HASHES_URL}" -O "${tmpdir}/hashes.txt" || die "Failed to download hashes.txt"

    # Verify inline GPG signature on the clearsigned document
    if ! GNUPGHOME="$gpghome" gpg --quiet --verify "${tmpdir}/hashes.txt" 2>/dev/null; then
        die "GPG signature verification of hashes.txt FAILED. Aborting."
    fi
    ok "  GPG signature verified"

    # Read the archive name (and thus the version) straight from the signed hash
    # file. getmonero.org publishes hashes only for the current release, so this
    # always tracks the latest version without trusting an unverified string.
    local archive
    archive="$(awk -v a="$ARCH" '$2 ~ ("^monero-linux-" a "-v[0-9].*\\.tar\\.bz2$") {print $2; exit}' "${tmpdir}/hashes.txt")"
    if [[ -z "$archive" ]]; then
        die "No monero-linux-${ARCH} archive found in the signed hash file. Aborting."
    fi
    local version="${archive#"monero-linux-${ARCH}-"}"
    version="${version%.tar.bz2}"
    info "  Latest signed release: ${version}"

    info "  Downloading ${archive}..."
    wget -q --show-progress -O "${tmpdir}/${archive}" "${MONERO_DL_BASE}/${archive}" || die "Failed to download ${archive}"

    # Verify SHA256 against the signed hash file
    info "  Verifying SHA256 hash..."
    local expected actual
    expected="$(awk -v f="$archive" '$2 == f {print $1; exit}' "${tmpdir}/hashes.txt")"
    if [[ -z "$expected" ]]; then
        die "Could not find hash for ${archive} in hashes.txt"
    fi
    actual="$(sha256sum "${tmpdir}/${archive}" | awk '{print $1}')"
    if [[ "$expected" != "$actual" ]]; then
        die "SHA256 mismatch!\n  Expected: ${expected}\n  Got:      ${actual}"
    fi
    ok "  SHA256 verified"

    info "  Extracting binaries..."
    tar -xjf "${tmpdir}/${archive}" -C "$tmpdir" --strip-components=1
    for bin in monerod monero-wallet-cli monero-wallet-rpc monero-blockchain-*; do
        if [[ -f "${tmpdir}/${bin}" ]]; then
            install -m 755 "${tmpdir}/${bin}" /usr/local/bin/
        fi
    done

    ok "Monero ${version} installed to /usr/local/bin/"
}

# Download MRL spy-node ban list
download_ban_list() {
    info "Downloading and verifying Monero Research Lab spy-node ban list..."

    local tmpdir gpghome
    tmpdir="$(mktemp -d)"
    gpghome="$(mktemp -d)"
    chmod 700 "$gpghome"
    trap 'rm -rf "$tmpdir" "$gpghome"; trap - RETURN' RETURN

    # Download ban list and three detached signatures
    wget -qO "${tmpdir}/ban_list.txt"  "$BAN_LIST_URL"             || { warn "Could not download ban list - skipping.";             return 0; }
    wget -qO "${tmpdir}/boog900.sig"   "$BAN_LIST_BOOG900_SIG_URL" || { warn "Could not download boog900 signature - skipping.";   return 0; }
    wget -qO "${tmpdir}/Rucknium.sig"  "$BAN_LIST_RUCKNIUM_SIG_URL"|| { warn "Could not download Rucknium signature - skipping."; return 0; }
    wget -qO "${tmpdir}/jeffro256.sig" "$BAN_LIST_JEFFRO256_SIG_URL"|| { warn "Could not download jeffro256 signature - skipping."; return 0; }

    # Keep ban-list verification in an isolated keyring.
    info "  Importing ban list signing keys..."
    wget -qO "${tmpdir}/boog900.asc"   "$BAN_LIST_BOOG900_KEY_URL"  || { warn "Could not download boog900 key - skipping ban list.";   return 0; }
    wget -qO "${tmpdir}/rucknium.asc"  "$BAN_LIST_RUCKNIUM_KEY_URL" \
        || wget -qO "${tmpdir}/rucknium.asc" "$BAN_LIST_RUCKNIUM_KEY_FALLBACK" \
        || { warn "Could not download Rucknium key - skipping ban list."; return 0; }
    wget -qO "${tmpdir}/jeffro256.asc" "$BAN_LIST_JEFFRO256_KEY_URL" || { warn "Could not download jeffro256 key - skipping ban list."; return 0; }

    GNUPGHOME="$gpghome" gpg --quiet --import \
        "${tmpdir}/boog900.asc" "${tmpdir}/rucknium.asc" "${tmpdir}/jeffro256.asc" 2>/dev/null

    info "  Verifying signing key fingerprints..."
    local fp_ok=true
    for pair in "boog900:${BAN_LIST_BOOG900_FP}" "Rucknium:${BAN_LIST_RUCKNIUM_FP}" "jeffro256:${BAN_LIST_JEFFRO256_FP}"; do
        local signer="${pair%%:*}" fp="${pair##*:}"
        if ! GNUPGHOME="$gpghome" gpg --list-keys --with-colons "$fp" &>/dev/null; then
            warn "GPG fingerprint mismatch for ${signer} (expected ${fp}) - skipping ban list."
            fp_ok=false
        fi
    done
    $fp_ok || return 0

    info "  Verifying ban list signatures (boog900, Rucknium, jeffro256)..."
    local sigs_ok=true
    for signer in boog900 Rucknium jeffro256; do
        if ! GNUPGHOME="$gpghome" gpg --status-fd 1 --verify \
                "${tmpdir}/${signer}.sig" "${tmpdir}/ban_list.txt" 2>/dev/null \
                | grep -q "^\[GNUPG:\] GOODSIG"; then
            warn "Signature verification failed for ${signer} - skipping ban list."
            sigs_ok=false
        fi
    done
    $sigs_ok || return 0

    local entry_count
    entry_count="$(grep -cv '^\s*#\|^\s*$' "${tmpdir}/ban_list.txt" 2>/dev/null || echo 0)"
    if [[ "$entry_count" -lt 10 ]]; then
        warn "Ban list appears invalid (${entry_count} entries) - skipping."
        return 0
    fi

    install -m 640 -o monero -g monero "${tmpdir}/ban_list.txt" "$BAN_LIST_PATH"
    ok "Ban list installed and GPG-verified: ${entry_count} entries -> ${BAN_LIST_PATH}"
}

# Generate monerod.conf
generate_config() {
    info "Generating /etc/monero/monerod.conf..."

    if $RPC_PASSWORD_AUTO; then
        prompt_rpc_password
    fi
    validate_rpc_password

    local in_peers=8
    local out_peers=16
    $PUBLIC_P2P && in_peers=48

    cat > /etc/monero/monerod.conf << EOF
# Monero daemon configuration - generated $(date)
data-dir=${DATA_DIR}/.bitmonero
log-file=/var/log/monero/monerod.log
log-level=0
no-igd=1
no-zmq=1
enable-dns-blocklist=1
check-updates=disabled
# Local-only RPC: disable auto-ban so wallet retries do not lock out local scripts.
disable-rpc-ban=1
rpc-restricted-bind-ip=127.0.0.1
rpc-restricted-bind-port=18089
rpc-login=${RPC_USER}:${RPC_PASSWORD}
out-peers=${out_peers}
in-peers=${in_peers}
limit-rate-up=${BANDWIDTH_UP}
limit-rate-down=${BANDWIDTH_DOWN}
db-sync-mode=fastest:async:1000
pad-transactions=1
EOF

    if [[ "$NODE_TYPE" == "pruned" ]]; then
        cat >> /etc/monero/monerod.conf << EOF
prune-blockchain=1
sync-pruned-blocks=1
EOF
    fi

    if $PUBLIC_P2P; then
        {
            echo "# Advertise as a public P2P node. RPC remains bound to 127.0.0.1 above."
            echo "public-node=1"
        } >> /etc/monero/monerod.conf
    else
        echo "hide-my-port=1" >> /etc/monero/monerod.conf
    fi

    if $INSTALL_BAN_LIST && [[ -f "$BAN_LIST_PATH" ]]; then
        echo "ban-list=${BAN_LIST_PATH}" >> /etc/monero/monerod.conf
    fi

    chown monero:monero /etc/monero/monerod.conf
    chmod 640 /etc/monero/monerod.conf

    ok "Config written with RPC user: ${RPC_USER}"
}

# Install and configure Tor
setup_tor() {
    # Install Tor if missing
    if ! check_cmd tor; then
        info "Installing Tor from official Tor Project repo..."
        local tor_keyring="/usr/share/keyrings/tor-archive-keyring.gpg"
        local tmpdir keyfile
        tmpdir="$(mktemp -d)"
        trap 'rm -rf "$tmpdir"; trap - RETURN' RETURN
        keyfile="${tmpdir}/tor.asc"

        wget -qO "$keyfile" "$TOR_GPG_KEY_URL" || die "Failed to download Tor GPG key"
        if ! gpg --show-keys --with-colons "$keyfile" 2>/dev/null | grep -q "^fpr:::::::::${TOR_GPG_FINGERPRINT}:"; then
            die "Tor GPG key fingerprint mismatch. Expected: ${TOR_GPG_FINGERPRINT}. Aborting."
        fi
        gpg --dearmor < "$keyfile" > "$tor_keyring" 2>/dev/null || die "Failed to install Tor GPG key"

        local os_codename
        # shellcheck disable=SC1091
        os_codename="$(source /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-$(lsb_release -cs 2>/dev/null)}")"
        if [[ -z "$os_codename" ]]; then
            die "Could not determine Debian/Ubuntu codename for Tor repo."
        fi

        local sources_file="/etc/apt/sources.list.d/tor.list"
        echo "deb [signed-by=${tor_keyring}] https://deb.torproject.org/torproject.org ${os_codename} main" > "$sources_file"

        apt-get update -qq
        apt-get install -y -qq tor deb.torproject.org-keyring > /dev/null
    else
        info "Using existing Tor installation..."
    fi

    # Configure hidden service
    local torrc="/etc/tor/torrc"

    if ! grep -q "HiddenServiceDir /var/lib/tor/monerod" "$torrc" 2>/dev/null; then
        cat >> "$torrc" << 'EOF'

HiddenServiceDir /var/lib/tor/monerod/
HiddenServicePort 18089 127.0.0.1:18089
HiddenServicePort 18084 127.0.0.1:18084
EOF
    fi

    systemctl enable tor &>/dev/null || true
    systemctl restart tor 2>/dev/null || systemctl start tor 2>/dev/null || \
        die "Failed to start Tor"

    info "  Waiting for Tor hidden service hostname..."
    local waited=0
    while [[ ! -f /var/lib/tor/monerod/hostname ]]; do
        sleep 1
        waited=$((waited + 1))
        if [[ $waited -gt 30 ]]; then
            die "Tor hostname file not created after 30 seconds. Check 'systemctl status tor'."
        fi
    done
    ONION_ADDR="$(cat /var/lib/tor/monerod/hostname)"
    ok "  Tor hidden service ready: ${ONION_ADDR}"

    # Append Tor-specific config to monerod.conf
    cat >> /etc/monero/monerod.conf << EOF

# Tor integration
tx-proxy=tor,127.0.0.1:9050,10,disable_noise
anonymous-inbound=${ONION_ADDR}:18084,127.0.0.1:18084
EOF

    ok "Tor configuration appended to monerod.conf"
}

# Install systemd service
install_systemd() {
    info "Creating systemd service..."

    local exec_line="/usr/local/bin/monerod --config-file /etc/monero/monerod.conf --non-interactive"
    if $USE_BOOTSTRAP; then
        exec_line="${exec_line} --bootstrap-daemon-address=${BOOTSTRAP_ADDR}"
    fi

    cat > /etc/systemd/system/monerod.service << EOF
[Unit]
Description=Monero Daemon
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
User=monero
Group=monero
ExecStart=${exec_line}
Restart=on-failure
RestartSec=30
StandardOutput=journal
StandardError=journal
ProtectSystem=strict
ReadWritePaths=${DATA_DIR} /var/log/monero
ProtectHome=yes
PrivateTmp=true
NoNewPrivileges=true
CapabilityBoundingSet=
RestrictNamespaces=yes

[Install]
WantedBy=multi-user.target
EOF

    systemctl daemon-reload
    ok "Systemd service created at /etc/systemd/system/monerod.service"
}

# Install weekly ban list auto-update timer
install_ban_list_timer() {
    if [[ ! -f "$BAN_LIST_PATH" ]]; then
        warn "Ban list file not present - skipping auto-update timer."
        return 0
    fi

    info "Installing weekly ban list auto-update timer..."

    cat > "$BAN_LIST_UPDATER" << SCRIPT
#!/bin/bash
set -euo pipefail
tmpdir="\$(mktemp -d)"
gpghome="\$(mktemp -d)"
chmod 700 "\$gpghome"
trap "rm -rf '\$tmpdir' '\$gpghome'" EXIT

# Download ban list and detached signatures
wget -qO "\$tmpdir/ban_list.txt"   "${BAN_LIST_URL}"              || { echo "Ban list download failed";      exit 1; }
wget -qO "\$tmpdir/boog900.sig"    "${BAN_LIST_BOOG900_SIG_URL}"  || { echo "boog900 sig download failed";   exit 1; }
wget -qO "\$tmpdir/Rucknium.sig"   "${BAN_LIST_RUCKNIUM_SIG_URL}" || { echo "Rucknium sig download failed";  exit 1; }
wget -qO "\$tmpdir/jeffro256.sig"  "${BAN_LIST_JEFFRO256_SIG_URL}"|| { echo "jeffro256 sig download failed"; exit 1; }

# Import keys into an isolated keyring.
wget -qO "\$tmpdir/boog900.asc"    "${BAN_LIST_BOOG900_KEY_URL}"   || { echo "boog900 key download failed";   exit 1; }
wget -qO "\$tmpdir/rucknium.asc"   "${BAN_LIST_RUCKNIUM_KEY_URL}" \
    || wget -qO "\$tmpdir/rucknium.asc" "${BAN_LIST_RUCKNIUM_KEY_FALLBACK}" \
    || { echo "Rucknium key download failed"; exit 1; }
wget -qO "\$tmpdir/jeffro256.asc"  "${BAN_LIST_JEFFRO256_KEY_URL}" || { echo "jeffro256 key download failed"; exit 1; }

GNUPGHOME="\$gpghome" gpg --quiet --import \
    "\$tmpdir/boog900.asc" "\$tmpdir/rucknium.asc" "\$tmpdir/jeffro256.asc" 2>/dev/null

# Verify key fingerprints
for fp in "${BAN_LIST_BOOG900_FP}" "${BAN_LIST_RUCKNIUM_FP}" "${BAN_LIST_JEFFRO256_FP}"; do
    GNUPGHOME="\$gpghome" gpg --list-keys --with-colons "\$fp" &>/dev/null \
        || { echo "GPG fingerprint mismatch: \$fp"; exit 1; }
done

# Verify all three detached signatures
for signer in boog900 Rucknium jeffro256; do
    GNUPGHOME="\$gpghome" gpg --status-fd 1 --verify \
        "\$tmpdir/\${signer}.sig" "\$tmpdir/ban_list.txt" 2>/dev/null \
        | grep -q "^\[GNUPG:\] GOODSIG" \
        || { echo "Signature verification failed: \$signer"; exit 1; }
done

# Only install and restart if the ban list actually changed
if [[ -f "${BAN_LIST_PATH}" ]] && cmp -s "\$tmpdir/ban_list.txt" "${BAN_LIST_PATH}"; then
    echo "Ban list unchanged - no restart needed"
    exit 0
fi

count="\$(grep -cv '^\s*#\|^\s*\$' "\$tmpdir/ban_list.txt" 2>/dev/null || echo 0)"
install -m 640 -o monero -g monero "\$tmpdir/ban_list.txt" "${BAN_LIST_PATH}"
echo "Ban list updated and GPG-verified: \$count entries"
systemctl try-restart monerod
SCRIPT
    chmod 755 "$BAN_LIST_UPDATER"

    cat > /etc/systemd/system/monero-ban-list-update.service << 'EOF'
[Unit]
Description=Update Monero spy-node ban list
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/monero-update-ban-list
StandardOutput=journal
StandardError=journal
EOF

    cat > /etc/systemd/system/monero-ban-list-update.timer << 'EOF'
[Unit]
Description=Weekly Monero spy-node ban list update

[Timer]
OnCalendar=weekly
RandomizedDelaySec=3600
Persistent=true

[Install]
WantedBy=timers.target
EOF

    systemctl daemon-reload
    systemctl enable --now monero-ban-list-update.timer &>/dev/null
    ok "Ban list update timer installed (runs weekly, try-restarts monerod only when the list changes)"
}

# Print summary
print_summary() {
    echo ""
    echo -e "${BOLD}${GREEN}=== Installation Complete ===${NC}"
    echo ""

    echo -e "  ${BOLD}File locations:${NC}"
    echo "    Config:         /etc/monero/monerod.conf"
    echo "    Blockchain:     ${DATA_DIR}/.bitmonero/"
    echo "    Logs:           /var/log/monero/monerod.log"
    echo "    Binary:         /usr/local/bin/monerod"
    if [[ -f "$BAN_LIST_PATH" ]]; then
        local ban_count
        ban_count="$(grep -cv '^\s*#\|^\s*$' "$BAN_LIST_PATH" 2>/dev/null || echo '?')"
        if ! $SKIP_SYSTEMD; then
            echo "    Ban list:       ${BAN_LIST_PATH} (${ban_count} entries, updates weekly)"
        else
            echo "    Ban list:       ${BAN_LIST_PATH} (${ban_count} entries, no timer with --no-systemd)"
        fi
    fi

    echo ""
    echo -e "  ${BOLD}Credentials:${NC}"
    echo "    RPC login:      ${RPC_USER}:${RPC_PASSWORD}"
    echo "    RPC (local):    127.0.0.1:18089"
    echo "    Keep this password private."

    if $INSTALL_TOR && [[ -n "${ONION_ADDR:-}" ]]; then
        echo "    RPC (Tor):      ${ONION_ADDR}:18089"
        echo "    Tor keys:       /var/lib/tor/monerod/"
    fi

    {
        echo "# Monero RPC credentials - $(date)"
        echo "rpc-login=${RPC_USER}:${RPC_PASSWORD}"
    } > /etc/monero/rpc_credentials
    chmod 600 /etc/monero/rpc_credentials
    chown monero:monero /etc/monero/rpc_credentials
    echo "    Credentials file: /etc/monero/rpc_credentials"

    if ! $SKIP_SYSTEMD; then
        echo ""
        echo -e "  ${BOLD}Systemd:${NC}"
        echo "    Unit:           /etc/systemd/system/monerod.service"

        if $USE_BOOTSTRAP; then
            echo "    Bootstrap:      ${BOOTSTRAP_ADDR}"
        fi
    fi

    echo ""
    echo -e "  ${BOLD}${GREEN}To start the daemon:${NC}"
    if ! $SKIP_SYSTEMD; then
        echo "    monerod is installed but not started automatically."
        echo "    sudo systemctl start monerod"
        echo "    sudo systemctl enable monerod       # auto-start on boot"
        echo "    sudo journalctl -u monerod -f       # watch sync"
    else
        if $USE_BOOTSTRAP; then
            echo "    monerod --config-file /etc/monero/monerod.conf --non-interactive \\"
            echo "        --bootstrap-daemon-address=${BOOTSTRAP_ADDR}"
        else
            echo "    monerod --config-file /etc/monero/monerod.conf --non-interactive"
        fi
    fi

    if $INSTALL_TOR; then
        echo ""
        echo -e "  ${BOLD}${YELLOW}Reminder:${NC} Back up Tor keys to keep this onion address:"
        echo "    sudo cp -r /var/lib/tor/monerod/ /secure/backup/"
        echo "    (The file hs_ed25519_secret_key is your identity - lose it and"
        echo "     your .onion address changes permanently.)"
        echo ""
        echo -e "  ${BOLD}Verify Tor reachability after monerod starts:${NC}"
        echo "    curl --socks5-hostname 127.0.0.1:9050 http://${ONION_ADDR:-<onion>}:18089/get_info"
        echo "    (Hidden service descriptor publication can take a few minutes after first start.)"
    fi

    echo ""
}

main() {
    local used_defaults=false
    [[ $# -eq 0 ]] && used_defaults=true
    parse_flags "$@"

    if ! $DRY_RUN; then
        require_root
    fi

    if $INTERACTIVE; then
        interactive_setup
        validate_config
    fi

    if $used_defaults; then
        warn "No options provided, using the default private pruned-node setup."
    fi
    print_install_plan

    if $DRY_RUN; then
        ok "Dry run complete. No packages, files, services, or Tor settings were changed."
        exit 0
    fi

    if $INTERACTIVE; then
        if ! ask_yes_no "Proceed with this install?" true; then
            die "Install cancelled. No changes were made."
        fi
    fi

    preflight
    log "Starting install: node_type=${NODE_TYPE} tor=${INSTALL_TOR} bootstrap=${USE_BOOTSTRAP}"

    install_dependencies
    setup_user_and_dirs
    install_monero
    if $INSTALL_BAN_LIST; then
        download_ban_list
    fi
    generate_config

    if $INSTALL_TOR; then
        setup_tor
    fi

    if ! $SKIP_SYSTEMD; then
        install_systemd
        if $INSTALL_BAN_LIST; then
            install_ban_list_timer
        fi
    fi

    print_summary
    log "Installation complete"
}

main "$@"
