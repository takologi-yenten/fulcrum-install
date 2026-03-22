# fulcrum-install-ytn

Automated installer for **Fulcrum-YTN**, an Electrum server deployment bundle for **Yenten (YTN)**.

It provisions TLS certificates via Let's Encrypt, installs Fulcrum binaries, creates a dedicated system user, writes config + systemd unit files, and applies firewall checks.

## Prerequisites

- Debian/Ubuntu-based Linux (`apt-get`, `systemctl`, `ufw`)
- Root privileges
- Fully synced `yentend` running locally with RPC on `127.0.0.1:9982`
- `yenten` system group present (the script requires this; typically created by yentend package/service)
- FQDN already resolving to server public IP

## Bundle Contents

| File | Purpose |
|---|---|
| `install-fulcrum-ytn.sh` | Main installer script |
| `bin/fulcrum-ytn` | Fulcrum-YTN server binary (must be provided by operator) |
| `bin/fulcrum-admin-ytn` | Admin CLI utility (must be provided by operator) |
| `fulcrum.conf.template` | Yenten-focused Fulcrum config template |
| `fulcrum-ytn.service.template` | systemd unit template for `fulcrum-ytn.service` |
| `nginx-fqdn-http80.conf.template` | ACME helper vhost template (nginx mode) |
| `apache-fqdn-http80.conf.template` | ACME helper vhost template (apache mode) |

## Usage

Run from this repository directory:

- `sudo ./install-fulcrum-ytn.sh <fqdn>`
- Optional flags: `--acme-nginx` (default), `--acme-apache`, `--verbose`

## Yenten Defaults Applied by Installer

- Service user/group: `fulcrum-ytn`
- Service name: `fulcrum-ytn.service`
- Config path: `/etc/fulcrum-ytn/fulcrum.conf`
- Datadir: `/var/lib/fulcrum-ytn/mainnet`
- RPC endpoint: `127.0.0.1:9982`
- Cookie path: `/var/lib/yentend/.cookie`
- Coin mode: `coin = YTN`
- Suggested ZMQ in `yenten.conf`: `zmqpubhashblock=tcp://127.0.0.1:9983`
- TLS files: `/etc/fulcrum-ytn/tls/{fullchain.pem,privkey.pem}`
- Renewal hook: `/etc/letsencrypt/renewal-hooks/deploy/fulcrum-ytn-cert-sync.sh`

Firewall checks keep `50002/tcp` and `50004/tcp` open while ensuring `50001`, `9982`, and `9983` are not publicly allowed.

## Post-Install Quick Checks

- `systemctl status fulcrum-ytn.service`
- `journalctl -u fulcrum-ytn.service -f`
- Review and tune `/etc/fulcrum-ytn/fulcrum.conf`

## Installer Script

Use `install-fulcrum-ytn.sh` for all deployments from this repository.
