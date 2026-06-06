# monerod-setup

A single script that sets up a self-hosted Monero daemon on Debian or Ubuntu.
It grabs the official Monero CLI binaries, checks them properly (GPG plus
SHA256), writes a sane daemon config, and optionally wires up Tor, UFW, a
systemd service, and the Monero Research Lab spy-node ban list.

Run it with no flags worth fussing over and you get a private pruned node with
local-only RPC. That is the setup most people actually want: good enough for a
personal wallet or a local dashboard, without exposing anything to the internet.

What makes it nice to run:

- **Verified before it runs.** Every binary is checked against binaryFate's GPG signature and a SHA256 from the signed hash file. If anything looks off, the install stops instead of running something it cannot trust.
- **Private by default.** RPC stays on `127.0.0.1`, `hide-my-port` is on, and nothing is exposed to the internet unless you ask for it.
- **Tor when you want it.** One flag puts the node behind a hidden service so a remote wallet can reach it over `.onion`.
- **Set and forget.** It writes a hardened systemd unit and a weekly timer that keeps the Monero Research Lab spy-node ban list fresh.

## Contents

- [Requirements](#requirements)
- [Download](#download)
- [Quick start](#quick-start)
- [Common setups](#common-setups)
- [What it installs](#what-it-installs)
- [Options](#options)
- [How the binaries get verified](#how-the-binaries-get-verified)
- [Checking on the node](#checking-on-the-node)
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

If you are low on disk the script warns you but keeps going, so it is on you to
make sure there is room.

## Download

Clone the repo:

```bash
git clone https://github.com/0xCatmeat/monerod-setup.git
cd monerod-setup
chmod +x monerod-setup.sh
```

Or just grab the one file:

```bash
curl -fsSLO https://raw.githubusercontent.com/0xCatmeat/monerod-setup/main/monerod-setup.sh
chmod +x monerod-setup.sh
```

## Quick start

Pruned node with a Tor hidden service:

```bash
sudo ./monerod-setup.sh --node-type pruned --tor
```

It asks for an RPC password (hit Enter to have it generate a random one). The
service gets installed but not started, so nothing happens until you say so.
Read the summary it prints, then start it:

```bash
sudo systemctl start monerod
sudo systemctl enable monerod
sudo journalctl -u monerod -f
```

## Common setups

```bash
# Private pruned node, clearnet P2P, local RPC only
sudo ./monerod-setup.sh --node-type pruned

# Private pruned node you can reach over Tor
sudo ./monerod-setup.sh --node-type pruned --tor

# Full public node with Tor and a firewall
sudo ./monerod-setup.sh --node-type full --public-node --tor --ufw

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
- `monerod` in `/usr/local/bin/` (plus the wallet binaries from the same archive)
- A `monero` system user that the daemon runs as
- A config at `/etc/monero/monerod.conf`
- Your RPC login saved to `/etc/monero/rpc_credentials`
- Blockchain data under `/var/lib/monero/.bitmonero/`
- Logs at `/var/log/monero/monerod.log`
- A Tor hidden service in `/var/lib/tor/monerod/`, if you pass `--tor`
- A systemd unit at `/etc/systemd/system/monerod.service`, unless you skip it
- A weekly timer that refreshes the ban list, unless you skip that too

Restricted RPC binds to `127.0.0.1:18089` and nothing else. It never touches the
clearnet internet. If you want to reach it from another machine, use `--tor` and
connect through the `.onion` address.

## Options

| Flag | Default | What it does |
|---|---:|---|
| `--node-type full\|pruned` | `pruned` | Full or pruned blockchain storage. |
| `--data-dir PATH` | `/var/lib/monero` | Where the blockchain lives. |
| `--rpc-user USER` | `monero` | Restricted RPC username. |
| `--rpc-password PASS` | prompt | Set it here, or leave it and pick one at the prompt (Enter auto-generates). |
| `--public-node` | off | Advertise as a public node and take more inbound peers. |
| `--tor` | off | Install Tor and put the node behind a hidden service. |
| `--no-bootstrap` | off | Turn off the bootstrap helper during the first sync. |
| `--bootstrap-addr ADDR` | `node.sethforprivacy.com:18089` | Which bootstrap daemon to lean on. |
| `--bandwidth-down KBPS` | `8192` | Download cap in kB/s. `0` means unlimited. |
| `--bandwidth-up KBPS` | `4096` | Upload cap in kB/s. `0` means unlimited. |
| `--ufw` | off | Open P2P on the firewall, but only if SSH is already allowed. |
| `--no-systemd` | off | Do not write a systemd service. |
| `--no-ban-list` | off | Skip the spy-node ban list and its update timer. |
| `--help` | | Print usage and exit. |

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
- `hide-my-port=1` is on unless you pass `--public-node`.
- `--ufw` will not enable the firewall until it sees that your SSH port is
  already allowed, so it cannot lock you out.
- The systemd unit runs locked down: `ProtectSystem=strict`, `ProtectHome=yes`,
  `NoNewPrivileges=true`, and an empty `CapabilityBoundingSet`.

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

## Tor

When you pass `--tor`, the script installs Tor from the official Tor Project
repo and sets up one hidden service that exposes two ports:

- `18089` is your restricted RPC. Point a remote wallet at
  `youronionaddress.onion:18089` and log in with the RPC user and password from
  the install summary. This is the port you actually use day to day.
- `18084` is an anonymous inbound P2P port. It lets other Tor users connect to
  your node, and the daemon advertises it with `anonymous-inbound` so your node
  helps relay over Tor. It is not a sync or wallet port, so you do not connect
  to it yourself.

Outgoing transactions go through Tor too, via `tx-proxy`. The config keeps
Dandelion++ cover traffic off (`disable_noise`) so your own transactions
broadcast right away instead of waiting for the node to fill its onion
connections. That is the reliable choice for a personal node and matches the
example in monerod's own help text. If you would rather have the extra timing
privacy, drop `,disable_noise` from the `tx-proxy` line in the config and
restart.

One thing to know: right after the first start, Tor needs a few minutes to
publish the hidden service before anything can reach it. So if a wallet cannot
connect immediately, give it a moment. You can test reachability yourself once
`monerod` is up:

```bash
curl --socks5-hostname 127.0.0.1:9050 \
  http://youronionaddress.onion:18089/get_info
```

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

Pass `--no-bootstrap` if you would rather sync purely from your own P2P
connections from block zero.

## Re-running it

Running the script again is meant to be safe. It updates the binaries if there
is a newer release, rewrites `/etc/monero/monerod.conf`, and leaves your
blockchain data and Tor keys alone.

One catch: if you let it auto-generate the RPC password, a re-run generates a
new one and rewrites `rpc_credentials`. Anything already using the old password
(a wallet, a dashboard) will stop connecting until you update it. Pass
`--rpc-password` to pin a password and avoid the surprise.

## When something breaks

Daemon will not start:

```bash
sudo systemctl status monerod
sudo journalctl -u monerod -n 100
```

Used `--tor` but no onion address showed up:

```bash
sudo systemctl status tor
sudo ls -l /var/lib/tor/monerod/
```

`--ufw` bailed out: it does that on purpose when it cannot confirm your SSH port
is allowed. Allow SSH, then re-run with `--ufw`:

```bash
sudo ufw allow 22/tcp
```

Swap in your real SSH port if it is not `22`.
