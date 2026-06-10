# monerod-setup

[![CI](https://github.com/0xCatmeat/monerod-setup/actions/workflows/ci.yml/badge.svg)](https://github.com/0xCatmeat/monerod-setup/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

A single script that sets up a self-hosted Monero daemon on Debian or Ubuntu.
It grabs the official Monero CLI binaries, verifies them (GPG plus SHA256),
writes a sane daemon config, and optionally wires up Tor, a systemd service, and
the Monero Research Lab spy-node ban list.

Run it with no flags and you get a private pruned node with local-only RPC.
That's the setup most people actually want: good enough for a personal wallet
or a local dashboard, without exposing RPC to the internet.

The repo also ships `monerod-update.sh`, a small companion script that checks
for a newer Monero release and installs it after asking you. See
[Updating monerod](#updating-monerod).

What makes it nice to run:

- **Verified before it runs.** Every binary is checked against binaryFate's GPG signature and a SHA256 from the signed hash file. If anything looks off, the install stops instead of running something it can't trust.
- **Private by default.** RPC stays on `127.0.0.1` and `hide-my-port` is on. The node still uses clearnet P2P to sync.
- **Tor when you want it.** One flag adds a hidden service so a remote wallet can reach restricted RPC over `.onion`.
- **Set and forget.** By default it writes a hardened systemd unit and a weekly timer that keeps the Monero Research Lab spy-node ban list fresh.

## Contents

- [Requirements](#requirements)
- [Download](#download)
- [Quick start](#quick-start)
- [Common setups](#common-setups)
- [What it installs](#what-it-installs)
- [Public P2P vs public RPC](#public-p2p-vs-public-rpc)
- [Firewall notes](#firewall-notes)
- [Options](#options)
- [What dry-run does not verify](#what-dry-run-does-not-verify)
- [How the binaries get verified](#how-the-binaries-get-verified)
- [Checking on the node](#checking-on-the-node)
- [Updating monerod](#updating-monerod)
- [Tor](#tor)
- [Why bootstrap is on by default](#why-bootstrap-is-on-by-default)
- [Re-running it](#re-running-it)
- [When something breaks](#when-something-breaks)

## Requirements

- Debian or Ubuntu
- Root, so run it with `sudo`
- An `amd64` or `arm64` machine
- Free disk: around 200 GB for a pruned node, 400 GB for a full one
- A working internet connection during install

If you're low on disk the script warns you but keeps going, so it's on you to
make sure there is room.

## Download

Clone the repo:

```bash
git clone https://github.com/0xCatmeat/monerod-setup.git
cd monerod-setup
chmod +x monerod-setup.sh monerod-update.sh
```

Or just grab the files:

```bash
curl -fsSLO https://raw.githubusercontent.com/0xCatmeat/monerod-setup/main/monerod-setup.sh
curl -fsSLO https://raw.githubusercontent.com/0xCatmeat/monerod-setup/main/monerod-update.sh
chmod +x monerod-setup.sh monerod-update.sh
```

## Quick start

Default private pruned node:

```bash
sudo ./monerod-setup.sh
```

Guided terminal setup:

```bash
sudo ./monerod-setup.sh --interactive
```

You can preview the guided setup without changing the machine:

```bash
./monerod-setup.sh --interactive --dry-run
```

Pruned node with a Tor hidden service:

```bash
sudo ./monerod-setup.sh --node-type pruned --tor
```

It asks for an RPC password. Press Enter to generate a random one (input is
hidden). The login is saved to `/etc/monero/rpc_credentials`. The summary
points there instead of echoing the password into your terminal scrollback.
The service installs but doesn't start until you say so. Read the summary,
then start it:

```bash
sudo systemctl start monerod
sudo systemctl enable monerod
sudo journalctl -u monerod -f
```

## Common setups

```bash
# Default private pruned node, clearnet P2P, local RPC only
sudo ./monerod-setup.sh

# Guided setup with prompts
sudo ./monerod-setup.sh --interactive

# Preview a guided setup without installing anything
./monerod-setup.sh --interactive --dry-run

# Private pruned node, clearnet P2P, local RPC only
sudo ./monerod-setup.sh --node-type pruned

# Private pruned node you can reach over Tor
sudo ./monerod-setup.sh --node-type pruned --tor

# Full node advertising P2P, with Tor
sudo ./monerod-setup.sh --node-type full --public-p2p --tor

# Full node, no bootstrap helper
sudo ./monerod-setup.sh --node-type full --no-bootstrap

# Custom data directory and bandwidth caps
sudo ./monerod-setup.sh --data-dir /mnt/monero \
  --bandwidth-down 4096 --bandwidth-up 2048
```

## What it installs

- The latest official Monero CLI from `downloads.getmonero.org`. The version is
  read straight from Monero's signed hash file, so you always get the current
  release without the script going stale.
- `monerod` in `/usr/local/bin/`, plus the wallet binaries and the
  `monero-blockchain-*` utilities (prune, import, export, and friends) from the
  same archive
- A `monero` system user that the daemon runs as
- A config at `/etc/monero/monerod.conf`
- Your RPC login saved to `/etc/monero/rpc_credentials`
- Blockchain data under `/var/lib/monero/.bitmonero/`
- Logs at `/var/log/monero/monerod.log`
- A Tor hidden service in `/var/lib/tor/monerod/`, if you pass `--tor`
- A systemd unit at `/etc/systemd/system/monerod.service`
- A weekly timer that refreshes the ban list, unless you skip the ban list
- An install log at `/var/log/monero/install.log`

The restricted RPC the script configures binds to `127.0.0.1:18089`. monerod
also opens its default unrestricted RPC on `127.0.0.1:18081`, which is also
loopback-only, and it's what `monerod status` talks to. Neither is
reachable from outside the machine. The node still uses clearnet P2P to sync
and relay blocks. If you want to reach RPC from another machine, use `--tor`
and connect through the `.onion` address.

## Public P2P vs public RPC

`--public-p2p` makes your node easier for other Monero nodes to discover. It
removes `hide-my-port`, writes Monero's `public-node=1` setting, and accepts
more inbound P2P peers.

It doesn't create a public clearnet RPC endpoint. Restricted RPC stays on
`127.0.0.1:18089`. If `--tor` is enabled, the script adds onion RPC on port
`18089` so your own remote wallet can connect over Tor with the RPC login.

## Firewall notes

The script doesn't change firewall rules. Setups vary too much across
environments for the installer to handle safely.

For most private nodes, you don't need to open anything. The node can make
outbound P2P connections, and restricted RPC stays on `127.0.0.1:18089`.

If you want inbound clearnet P2P peers, allow TCP port `18080` in the firewall
you actually use. With UFW, that looks like:

```bash
sudo ufw allow 18080/tcp comment "Monero P2P"
```

With firewalld:

```bash
sudo firewall-cmd --permanent --add-port=18080/tcp
sudo firewall-cmd --reload
```

If the server is behind a router or cloud firewall, allow or forward `18080/tcp`
there too. Don't expose `18089` on clearnet. That's restricted RPC. For remote
wallet access, use `--tor` and connect through the `.onion` address.

## Options

| Flag | Default | What it does |
|---|---:|---|
| `--node-type full\|pruned` | `pruned` | Full or pruned blockchain storage. |
| `--data-dir PATH` | `/var/lib/monero` | Dedicated parent directory for blockchain data. System paths, temporary paths, home directories, and paths with whitespace are refused. |
| `--rpc-user USER` | `monero` | Restricted RPC username. Use letters, numbers, dots, underscores, or hyphens. |
| `--rpc-password PASS` | prompt | Set it here, or leave it and pick one at the prompt. Press Enter at the prompt to generate a random password. Spaces and `:` are refused because they can break `rpc-login=user:password`. |
| `--public-p2p` | off | Advertise P2P and take more inbound peers. Clearnet RPC still stays on localhost. |
| `--tor` | off | Use an existing Tor install, or install Tor if missing, then create a hidden service. |
| `--no-bootstrap` | off | Turn off the bootstrap helper during the first sync. |
| `--bootstrap-addr ADDR` | `node.sethforprivacy.com:18089` | Which bootstrap daemon to lean on. Also turns the bootstrap helper on. |
| `--bandwidth-down KBPS` | `8192` | Download cap in kB/s. `0` means uncapped. |
| `--bandwidth-up KBPS` | `4096` | Upload cap in kB/s. `0` means uncapped. |
| `--no-ban-list` | off | Skip the spy-node ban list and its update timer. |
| `--interactive` | off | Ask guided setup questions instead of making you compose flags. Any flags you pass first become the prompt defaults. |
| `--dry-run` | off | Show the install plan and exit before package, file, service, or Tor changes. Useful with `--interactive`. |
| `--help` | | Print usage and exit. |

A note on `0` for the bandwidth caps: monerod has no real "unlimited" value.
Passing `0` to monerod directly would be applied literally and throttle P2P
traffic to a crawl, and `-1` just means "use monerod's built-in defaults"
(2048 up / 8192 down). So when you ask for `0`, the script writes a limit
high enough to never bind (1048576 kB/s) instead.

Output respects the `NO_COLOR` environment variable, and colors are skipped
automatically when stdout is not a terminal.

## What dry-run does not verify

`--dry-run` is a planning check. It validates flags, rejects unsafe paths and
bad RPC login values, runs the interactive prompts if you ask for them, prints
the install plan, and exits before changing the machine.

It doesn't download Monero, verify GPG signatures, install packages, check disk
space, write systemd files, start Tor, or create the onion service.

## How the binaries get verified

The install stops cold if any of these fail, so you never run an unverified
binary:

1. Import binaryFate's GPG key from the Monero source repo (not a keyserver).
2. Confirm the key fingerprint matches.
3. Verify the signature on `hashes.txt`.
4. Check the downloaded archive against the SHA256 in that signed file.

The ban list gets the same treatment. The script pulls the signing keys for
boog900, Rucknium, and jeffro256 into a throwaway keyring, checks all three
fingerprints, and refuses the list unless every one of the three detached
signatures verifies.

A few other things it does to keep you out of trouble:

- RPC stays on loopback unless you go through Tor.
- `enable-dns-blocklist=1` always goes into the config.
- `hide-my-port=1` is on unless you pass `--public-p2p`.
- The config, ban list, and credentials file are owned `root:monero`, so the
  daemon can read them but a compromised daemon can't rewrite them.
- The systemd unit runs locked down: `ProtectSystem=strict`, `ProtectHome=yes`,
  `NoNewPrivileges=true`, an empty `CapabilityBoundingSet`, plus kernel,
  namespace, and address-family restrictions. `MemoryDenyWriteExecute` is left
  out on purpose, since RandomX block verification JIT-compiles code and needs
  writable-executable memory.

## Checking on the node

See whether it is running:

```bash
sudo systemctl status monerod
sudo journalctl -u monerod -f
```

Ask the daemon directly how the sync is going:

```bash
sudo cat /etc/monero/rpc_credentials

curl -s --digest -u monero:YOUR_PASSWORD \
  http://127.0.0.1:18089/json_rpc \
  -d '{"jsonrpc":"2.0","id":"0","method":"get_info"}' \
  | python3 -m json.tool
```

Or use monerod's own status command, which talks to the local RPC on
`127.0.0.1:18081`. The RPC login covers that port too, so pass the user and
let it prompt for the password:

```bash
monerod --rpc-login monero status
```

## Updating monerod

When a new Monero release comes out, run the companion script:

```bash
sudo ./monerod-update.sh
```

It reads the installed version from `monerod --version`, fetches the latest
release through the same trust chain the installer uses (binaryFate's GPG key,
signed hash file, SHA256 check), and tells you whether an update exists. If
one does, it asks before touching anything. Pass `--yes` to skip the prompt.

On a yes it downloads and verifies the new binaries first, then stops the
daemon gracefully through systemd, copies the current binaries to
`/var/backups/monero/<old-version>/`, swaps in the new ones, and starts the
daemon back up. If anything fails before the swap, the running node is left
alone. If the daemon won't start afterwards, the script prints the journal
and the one-line restore command for the backup.

A few things worth knowing:

- Updates never need a blockchain resync. Database migrations, when a release
  has one, run automatically on the next start.
- monerod has a built-in `update` command, but the Monero docs themselves
  recommend not using it. The config this installer writes disables it
  (`check-updates=disabled`) in favor of this verified path.
- If the node was stopped when you ran the update, it stays stopped. The
  script only restarts what it stopped.

## Tor

When you pass `--tor`, the script uses an existing Tor installation if one is
already present. If Tor is missing, it installs Tor from the official Tor
Project repo. It then sets up one hidden service that exposes two ports:

- `18089` is your restricted RPC. Point a remote wallet at
  `youronionaddress.onion:18089` and log in with the RPC user and password
  saved in `/etc/monero/rpc_credentials`. This is the port you'll actually use
  day to day.
- `18084` is an anonymous inbound P2P port. It lets other Tor users connect to
  your node, and the daemon advertises it with `anonymous-inbound` so your node
  helps relay over Tor. It isn't a sync or wallet port, so you don't connect
  to it yourself.

Transaction relay goes through Tor via `tx-proxy`. The config disables
Dandelion++ cover traffic (`disable_noise`) so your transactions broadcast right
away. That's the reliable choice for a personal node. To re-enable Dandelion++,
remove `,disable_noise` from the `tx-proxy` line and restart.

Right after the first start, Tor needs a few minutes to publish the hidden
service. If a wallet can't connect immediately, give it a moment. Test
reachability once `monerod` is up (restricted RPC requires the login, so pass
it with digest auth):

```bash
curl --digest -u monero:YOUR_PASSWORD \
  --socks5-hostname 127.0.0.1:9050 \
  http://youronionaddress.onion:18089/get_info
```

Even a `401 Unauthorized` reply proves the onion service is reachable. It
means the request made it through Tor to monerod.

### Back up your onion keys

Your `.onion` address is derived from the key in `/var/lib/tor/monerod/`. Lose
that directory and you lose the address for good, so copy it somewhere safe:

```bash
sudo cp -r /var/lib/tor/monerod/ /secure/backup/
```

The file that matters is `hs_ed25519_secret_key`.

## Why bootstrap is on by default

A brand-new node can sit at `target_height: 0` for a while as it finds peers,
which means your wallet has nothing to talk to yet. The bootstrap daemon fills
that gap: wallet queries and sync work right away through a remote node while
your own node quietly catches up and verifies blocks in the background.

Pass `--no-bootstrap` if you'd rather sync purely from your own P2P
connections from block zero.

## Re-running it

Running the script again is meant to be safe. It updates the binaries if there
is a newer release, rewrites `/etc/monero/monerod.conf`, and leaves your
blockchain data and Tor keys alone.

One catch: if you let it auto-generate the RPC password, a re-run generates a
new one and rewrites `rpc_credentials`. Anything already using the old password
(a wallet, a dashboard) will stop connecting until you update it. Pass
`--rpc-password` to pin a password and avoid the surprise.

If all you want is newer binaries, use `monerod-update.sh` instead. It swaps
the binaries and leaves your config and credentials exactly as they are.

## When something breaks

Daemon won't start:

```bash
sudo systemctl status monerod
sudo journalctl -u monerod -n 100
```

Used `--tor` but no onion address showed up:

```bash
sudo systemctl status tor
sudo ls -l /var/lib/tor/monerod/
```

Need inbound clearnet peers? Open `18080/tcp` in your firewall or router. Keep
restricted RPC on localhost or Tor. Don't expose `18089` on clearnet.
