#!/bin/bash
# Install monerod with optional Tor support.
# Usage: sudo ./monerod-setup.sh --node-type pruned --tor [OPTIONS]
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
PUBLIC_NODE=false
INSTALL_TOR=false
USE_BOOTSTRAP=true
BOOTSTRAP_ADDR="node.sethforprivacy.com:18089"
BANDWIDTH_DOWN=8192
BANDWIDTH_UP=4096
SETUP_UFW=false
SKIP_SYSTEMD=false
INSTALL_BAN_LIST=true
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

# Usage
usage() {
    cat <<EOF
${BOLD}Usage:${NC} ${SCRIPT_NAME} [OPTIONS]

Install Monero daemon (monerod) with optional Tor hidden service.

${BOLD}Options:${NC}
  --node-type TYPE        full or pruned (default: pruned)
  --data-dir PATH         blockchain data directory (default: /var/lib/monero)
  --rpc-user USER         restricted RPC username (default: monero)
  --rpc-password PASS     restricted RPC password (default: auto-generate)
  --public-node           advertise as public node to P2P network
  --tor                   install Tor and configure hidden service
  --no-bootstrap          disable bootstrap daemon for initial sync
  --bootstrap-addr ADDR   bootstrap daemon address (default: node.sethforprivacy.com:18089)
  --bandwidth-down KBPS   download limit in kB/s (default: 8192, 0=unlimited)
  --bandwidth-up KBPS     upload limit in kB/s (default: 4096, 0=unlimited)
  --ufw                   configure UFW firewall (required --tor if remote-only)
  --no-systemd            skip systemd service creation
  --no-ban-list           skip ban list download and auto-update timer
  --help                  show this help

${BOLD}Examples:${NC}
  ${SCRIPT_NAME} --node-type pruned --tor         # pruned node with Tor
  ${SCRIPT_NAME} --tor --ufw --public-node        # public node with Tor + firewall

${BOLD}After install:${NC}
  systemctl start monerod    # start the daemon
  tail -f /var/log/monero/monerod.log   # watch sync
EOF
    exit 0
}

# Parse CLI flags
parse_flags() {
    while [[ $# -gt 0 ]]; do
        case "$1" in
            --help)      usage ;;
            --node-type) NODE_TYPE="$2"; shift ;;
            --data-dir)  DATA_DIR="$2"; shift ;;
            --rpc-user)  RPC_USER="$2"; shift ;;
            --rpc-password) RPC_PASSWORD="$2"; RPC_PASSWORD_AUTO=false; shift ;;
            --public-node)  PUBLIC_NODE=true ;;
            --tor)          INSTALL_TOR=true ;;
            --no-bootstrap) USE_BOOTSTRAP=false ;;
            --bootstrap-addr) BOOTSTRAP_ADDR="$2"; shift ;;
            --bandwidth-down) BANDWIDTH_DOWN="$2"; shift ;;
            --bandwidth-up)   BANDWIDTH_UP="$2"; shift ;;
            --ufw)         SETUP_UFW=true ;;
            --no-systemd)  SKIP_SYSTEMD=true ;;
            --no-ban-list) INSTALL_BAN_LIST=false ;;
            *) die "Unknown option: $1" ;;
        esac
        shift
    done

    case "$NODE_TYPE" in full|pruned) ;; *) die "--node-type must be 'full' or 'pruned'" ;; esac
}

# Pre-flight checks
preflight() {
    info "Running pre-flight checks..."

    if [[ $EUID -ne 0 ]]; then
        die "This script must be run as root (use sudo)."
    fi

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
    apt-get install -y -qq wget bzip2 gnupg curl ufw > /dev/null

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
    chown -R monero:monero "${DATA_DIR}" /var/log/monero
    chmod 750 "${DATA_DIR}" /var/log/monero

    ok "Directories created and permissions set"
}

# Download and verify Monero binaries
install_monero() {
    info "Downloading and verifying the latest Monero CLI..."

    local tmpdir
    tmpdir="$(mktemp -d)"
    trap 'rm -rf "$tmpdir"; trap - RETURN' RETURN
    cd "$tmpdir"

    # Import binaryFate's key from Monero's source repo, not a keyserver.
    info "  Importing binaryFate GPG key..."
    local keyfile="${tmpdir}/binaryfate.asc"
    wget -qO "$keyfile" "$MONERO_GPG_KEY_URL" || die "Failed to download binaryFate GPG key"
    gpg --quiet --import "$keyfile" 2>/dev/null || die "Failed to import binaryFate GPG key"

    # Verify fingerprint
    if ! gpg --list-keys --with-colons "$MONERO_GPG_FINGERPRINT" &>/dev/null; then
        die "GPG key fingerprint mismatch. Expected: $MONERO_GPG_FINGERPRINT. Aborting."
    fi

    # Download and verify hashes.txt (clearsigned PGP document)
    info "  Downloading and verifying hash file..."
    wget -q "${MONERO_HASHES_URL}" -O hashes.txt || die "Failed to download hashes.txt"

    # Verify inline GPG signature on the clearsigned document
    if ! gpg --quiet --verify hashes.txt 2>/dev/null; then
        die "GPG signature verification of hashes.txt FAILED. Aborting."
    fi
    ok "  GPG signature verified"

    # Read the archive name (and thus the version) straight from the signed hash
    # file. getmonero.org publishes hashes only for the current release, so this
    # always tracks the latest version without trusting an unverified string.
    local archive
    archive="$(awk -v a="$ARCH" '$2 ~ ("^monero-linux-" a "-v[0-9].*\\.tar\\.bz2$") {print $2; exit}' hashes.txt)"
    if [[ -z "$archive" ]]; then
        die "No monero-linux-${ARCH} archive found in the signed hash file. Aborting."
    fi
    local version="${archive#"monero-linux-${ARCH}-"}"
    version="${version%.tar.bz2}"
    info "  Latest signed release: ${version}"

    info "  Downloading ${archive}..."
    wget -q --show-progress "${MONERO_DL_BASE}/${archive}" || die "Failed to download ${archive}"

    # Verify SHA256 against the signed hash file
    info "  Verifying SHA256 hash..."
    local expected actual
    expected="$(awk -v f="$archive" '$2 == f {print $1; exit}' hashes.txt)"
    if [[ -z "$expected" ]]; then
        die "Could not find hash for ${archive} in hashes.txt"
    fi
    actual="$(sha256sum "$archive" | awk '{print $1}')"
    if [[ "$expected" != "$actual" ]]; then
        die "SHA256 mismatch!\n  Expected: ${expected}\n  Got:      ${actual}"
    fi
    ok "  SHA256 verified"

    info "  Extracting binaries..."
    tar -xjf "$archive" --strip-components=1
    for bin in monerod monero-wallet-cli monero-wallet-rpc monero-blockchain-*; do
        if [[ -f "$bin" ]]; then
            install -m 755 "$bin" /usr/local/bin/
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
    wget -qO "${tmpdir}/jeffro256.sig" "$BAN_LIST_JEFFRO256_SIG_URL"|| { warn "Could not download jeffro256 signature - skipping.";return 0; }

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
        echo ""
        read -r -p "  RPC password (Enter to auto-generate 24-char random): " input
        if [[ -z "$input" ]]; then
            RPC_PASSWORD="$(tr -dc 'A-Za-z0-9' < /dev/urandom | head -c 24)"
        else
            RPC_PASSWORD="$input"
        fi
        echo ""
    fi

    local in_peers=8
    local out_peers=16
    $PUBLIC_NODE && in_peers=48

    cat > /etc/monero/monerod.conf << EOF
# Monero daemon configuration - generated $(date)
data-dir=${DATA_DIR}/.bitmonero
log-file=/var/log/monero/monerod.log
log-level=0
no-igd=1
no-zmq=1
enable-dns-blocklist=1
check-updates=disabled
# RPC is local-only; disable auto-ban so transient wallet errors do not lock out local scripts.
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

    if $PUBLIC_NODE; then
        echo "public-node=1" >> /etc/monero/monerod.conf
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
    info "Installing Tor from official Tor Project repo..."

    # Add Tor Project APT repo
    if ! check_cmd tor; then
        local tor_keyring="/usr/share/keyrings/tor-archive-keyring.gpg"
        wget -qO- "$TOR_GPG_KEY_URL" | gpg --dearmor > "$tor_keyring" 2>/dev/null || \
            die "Failed to import Tor GPG key"

        local os_codename
        # shellcheck disable=SC1091
        os_codename="$(source /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-$(lsb_release -cs 2>/dev/null)}")"
        if [[ -z "$os_codename" ]]; then
            die "Could not determine Debian/Ubuntu codename for Tor repo."
        fi

        # Use DEB822 format for Debian 12+ / Ubuntu 22.04+
        local sources_file="/etc/apt/sources.list.d/tor.list"
        echo "deb [signed-by=${tor_keyring}] https://deb.torproject.org/torproject.org ${os_codename} main" > "$sources_file"

        apt-get update -qq
        apt-get install -y -qq tor deb.torproject.org-keyring > /dev/null
    fi

    # Configure hidden service
    local torrc="/etc/tor/torrc"

    if ! grep -q "HiddenServiceDir /var/lib/tor/monerod" "$torrc" 2>/dev/null; then
        cat >> "$torrc" << 'EOF'

# Monero node hidden service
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

# Configure UFW
setup_ufw() {
    info "Configuring UFW firewall..."

    local ssh_port=22
    if check_cmd sshd; then
        ssh_port="$(sshd -T 2>/dev/null | grep '^port ' | awk '{print $2}' | head -1)"
        ssh_port="${ssh_port:-22}"
    fi

    if ! ufw status | grep -qw "${ssh_port}/tcp"; then
        local ufw_status
        ufw_status="$(ufw status | head -1)"
        echo ""
        echo -e "  ${RED}=== SECURITY WARNING ===${NC}"
        echo -e "  ${RED}SSH (port ${ssh_port}) is not in the firewall rules.${NC}"
        echo -e "  ${RED}(UFW says: ${ufw_status})${NC}"
        echo -e "  ${RED}Enabling UFW now would lock you out of this server.${NC}"
        echo -e "  ${RED}Run: ufw allow ${ssh_port}/tcp${NC}"
        echo -e "  ${RED}Then re-run this script with --ufw.${NC}"
        echo ""
        die "Refusing to enable UFW. SSH access not confirmed."
    fi

    ufw allow 18080/tcp comment "Monero P2P" > /dev/null
    ufw --force enable > /dev/null

    ok "UFW enabled: SSH=${ssh_port}/tcp, P2P=18080/tcp (RPC on 127.0.0.1 only)"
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
systemctl restart monerod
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
    ok "Ban list update timer installed (runs weekly, restarts monerod to apply)"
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
        echo "    Ban list:       ${BAN_LIST_PATH} (${ban_count} entries, updates weekly)"
    fi

    echo ""
    echo -e "  ${BOLD}Credentials:${NC}"
    echo "    RPC login:      ${RPC_USER}:${RPC_PASSWORD}"
    echo "    RPC (local):    127.0.0.1:18089"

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

    if $SETUP_UFW; then
        echo ""
        echo -e "  ${BOLD}Firewall:${NC}"
        echo "    P2P (clearnet): 18080/tcp allowed"
        echo "    RPC (clearnet): localhost only"
    fi

    echo ""
    echo -e "  ${BOLD}${GREEN}To start the daemon:${NC}"
    if ! $SKIP_SYSTEMD; then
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

# Main
main() {
    if [[ $# -eq 0 ]]; then
        echo "No options provided. Run '$0 --help' for usage." >&2
        exit 1
    fi
    parse_flags "$@"

    log "Starting install: node_type=${NODE_TYPE} tor=${INSTALL_TOR} bootstrap=${USE_BOOTSTRAP}"

    preflight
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

    if $SETUP_UFW; then
        setup_ufw
    fi

    print_summary
    log "Installation complete"
}

main "$@"
