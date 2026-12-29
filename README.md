# Automated Calagopus Installer <img align="right" height="40" src="https://calagopus.com/badges/made_for_calagopus.svg" alt="Made for Calagopus">

![Bash](https://img.shields.io/badge/Shell-Bash-4EAA25?logo=gnu-bash&logoColor=white)
[![License: MIT](https://img.shields.io/github/license/LapisDevelop/CalagopusInstaller)](LICENSE)
[![Discord](https://img.shields.io/discord/1496109452867145738?label=&logo=discord&logoColor=ffffff&color=7389D8&labelColor=6A7EC2)](https://discord.gg/t3ZyCSVhAR)
![Ubuntu](https://img.shields.io/badge/OS-Ubuntu-E95420?logo=ubuntu&logoColor=white)
![Debian](https://img.shields.io/badge/OS-Debian-A81D33?logo=debian&logoColor=white)

A one-command Bash installer for the latest version of Calagopus.

> [!IMPORTANT]
> This is an independent community installer and is not affiliated with or maintained by the Calagopus project. For Calagopus configuration and usage, see the [official Calagopus documentation](https://calagopus.com/docs).

## Quick installation

Run the interactive installer:

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | sudo bash
```

Answer the prompts and the installer handles the rest.

## Features

- Guided or [unattended installation](#unattended-installation) from one command
- All-in-One, Panel-only, and Wings-only deployment modes
- Basic or extension-ready (Heavy) Panel images, including [later conversion](#switch-an-existing-installation-to-heavy)
- Automatic Docker, networking, HTTPS, and active-UFW setup, with a DNS check
- Automatic first-administrator creation with public registration left disabled
- [Safe resume](#resume-an-interrupted-installation), encryption-key preservation, and Heavy-conversion rollback
- [Automatic pairing](#pair-wings-with-the-panel) of standalone Wings with the Panel
- [Updates](#update-an-existing-installation) with automatic backup and rollback
- [Health checks](#check-an-installation) for the Panel, Wings, HTTPS, and SFTP

## Supported systems

| Category         | Supported (and tested)                                                 |
| ---------------- | ---------------------------------------------------------------------- |
| Operating system | Ubuntu or Debian (see [compatibility testing](#compatibility-testing)) |
| CPU architecture | amd64/x86_64 or arm64/aarch64                                          |
| Privileges       | `root` or a user with `sudo` access                                    |

The installer (should) run on any Ubuntu or Debian-based system, but will ask for confirmation before proceeding on untested systems. It does not support 32-bit systems or other CPU architectures as neither does Calagopus.

## Installation choices

### Deployment modes

| Mode             | Description                                             | Option              |
| ---------------- | ------------------------------------------------------- | ------------------- |
| All-in-One       | Panel and integrated Wings on one host                  | `--aio`             |
| Panel only       | Standalone Panel for separate Wings hosts               | `--panel-only`      |
| Wings only       | Standalone Wings node for an existing Panel             | `--wings-only`      |
| Heavy conversion | Convert an existing supported Panel or AIO installation | `--switch-to-heavy` |

### Panel images

| Image | Extension support         | Option    |
| ----- | ------------------------- | --------- |
| Basic | No local extension builds | `--basic` |
| Heavy | Extension builds enabled  | `--heavy` |

Basic and Heavy apply only to Panel and All-in-One installations.

### Standalone Wings access

| Mode             | Description                                           | Option                      |
| ---------------- | ----------------------------------------------------- | --------------------------- |
| Caddy HTTPS      | Public node domain with automatic HTTPS               | `--domain node.example.com` |
| Wings Proxy Mode | Browser traffic is relayed securely through the Panel | `--wings-proxy-mode`        |

No support for public HTTP-only access for standalone Wings, as it is insecure and not recommended for a production environment. Use either Caddy HTTPS or Wings Proxy Mode.

## Unattended installation

Pass your choices as options to skip the prompts. To see every available option, run:

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | bash -s -- --help
```

Remember to replace all example values before running these commands.

### Heavy All-in-One with HTTPS

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | \
  sudo env CALAGOPUS_ADMIN_PASSWORD='replace-with-a-strong-password' \
  bash -s -- \
    --aio \
    --heavy \
    --domain panel.example.com \
    --public-ip 203.0.113.10 \
    --admin-username admin \
    --admin-email admin@example.com
```

### Basic Panel-only

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | \
  sudo env CALAGOPUS_ADMIN_PASSWORD='replace-with-a-strong-password' \
  bash -s -- \
    --panel-only \
    --basic \
    --domain panel.example.com \
    --public-ip 203.0.113.10 \
    --admin-username admin \
    --admin-email admin@example.com
```

### Wings-only with Caddy HTTPS

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | \
  sudo bash -s -- \
    --wings-only \
    --domain node.example.com \
    --public-ip 203.0.113.20
```

### Wings-only with Panel Proxy Mode

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | \
  sudo bash -s -- \
    --wings-only \
    --wings-proxy-mode \
    --public-ip 192.168.1.20
```

Proxy Mode also requires `APP_ENABLE_WINGS_PROXY=true` on the Panel and the node's generated Wings Proxy URL as its Public URL.

## Pair Wings with the Panel

When installing standalone Wings, the installer can create the node in your Panel and pair it. This works with any Calagopus Panel, even if it wasn't installed with this installer.

To pair Wings that was already installed with this installer:

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | sudo bash -s -- --pair
```

This needs a Panel API key, created under **Account > API Keys** with these admin permissions:

- `locations.read` and `locations.create`
- `nodes.read`, `nodes.create`, `nodes.update`, and `nodes.reset-token`

The key is never saved and isn't needed after pairing, so you can remove it from the Panel afterwards.

For unattended pairing, add the Panel's address and key to the Wings-only commands above:

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | \
  sudo env CALAGOPUS_PANEL_API_KEY='replace-with-your-api-key' \
  bash -s -- \
    --wings-only \
    --domain node.example.com \
    --public-ip 203.0.113.20 \
    --panel-url https://panel.example.com
```

Use `--location` and `--node-name` to choose the location and name. A location that doesn't exist is created. If the Panel has more than one location, `--location` is required for unattended pairing. In Wings Proxy Mode, the node's Public URL is set automatically.

## Memory and disk limits

For All-in-One and paired Wings, the installer asks how much of the host's memory and disk game servers can use. The default is 90% of each. For unattended installation, use `--memory-percent 80` and `--disk-percent 80`.

The Panel uses these limits when placing new servers. You can change them later in the node's settings.

## Resume an interrupted installation

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | sudo bash -s -- --finish
```

The script detects the staged installation. If both Panel and Wings states exist, add `--panel-only` or `--wings-only`.

## Switch an existing installation to Heavy

For a supported Compose installation at `/opt/calagopus-panel`:

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | sudo bash -s -- --switch-to-heavy
```

The conversion preserves existing data and the encryption key, backs up the Compose file, and rolls back if Heavy fails to start.

## Update an existing installation

For an installation made with this installer:

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | sudo bash -s -- --update
```

The update backs up the configuration and Panel database to `backups/` in the install directory, and rolls back if the new version fails to start. Expect a short downtime while it runs.

If both Panel and Wings are installed, add `--panel-only` or `--wings-only`, and update the Panel first. Separate Panel and Wings hosts should be kept on the same version.

On the Heavy image with extensions, the Panel may keep running the old version until they are rebuilt.

> [!NOTE]
> Old backups are not deleted automatically. Panel backups contain your encryption key, so keep them private.

## Check an installation

```bash
curl -fsSL https://raw.githubusercontent.com/LapisDevelop/CalagopusInstaller/main/install.sh | sudo bash -s -- --check
```

Checks the containers, Panel, Wings, HTTPS, and SFTP without changing anything. The same checks run after every installation and update. If both Panel and Wings are installed, add `--panel-only` or `--wings-only`.

The checks run on the server itself, so they won't notice ports blocked by your hosting provider's firewall.

## Compatibility testing

A system is marked as tested (and working) only after a complete fresh-machine installation passes.

| System               | Status          |
| -------------------- | --------------- |
| Ubuntu 26.10         | ✅ Tested       |
| Ubuntu 26.04 LTS     | ✅ Tested       |
| Ubuntu 24.04 LTS     | ✅ Tested       |
| Ubuntu 22.04 LTS     | ✅ Tested       |
| Debian 13 (Trixie)   | ✅ Tested       |
| Debian 12 (Bookworm) | ⌚ To test      |
| Debian 11 (Bullseye) | ⌚ To test      |

## Planned improvements/features

There may be more features added to the installer in the future; Some planned improvements include:

### Panel and Wings setup

- [x] Create or select a location
- [x] Pair standalone Wings installations with the Panel
- [x] Configure the node and public addresses
- [x] Set memory and disk limits from the host's available resources
- [ ] Configure the SFTP address and port
- [ ] Create allocation IPs and port ranges
- [ ] Automatically enable Wings Proxy Mode on a remote Panel
- [ ] Select and configure a disk limiter

### Eggs and servers

- [ ] Import selected egg repositories
- [ ] Import selected eggs
- [ ] Optionally create the first game server

### Optional services and Panel settings

- [ ] Install and register a game-server database host
- [ ] Configure server backup storage
- [ ] Configure Panel database and configuration backups
- [ ] Configure outgoing mail and test delivery
- [ ] Configure administrator security and two-factor authentication

### Post-install checks

- [x] Check Panel health and HTTPS
- [x] Check Wings pairing and connectivity
- [x] Check SFTP
- [ ] Check public game ports

### Safe updates

- [x] Update Panel and Wings
- [x] Verify the update and roll back failed updates

The Panel's own PostgreSQL database is already created during installation. The [optional database-host work](#optional-services-and-panel-settings) is for databases used by hosted game servers.

## Support

**For the script itself**, you can ask and/or suggest improvements on the [Discord Server](https://discord.gg/t3ZyCSVhAR); for **Calagopus** questions see the [official Calagopus documentation](https://calagopus.com/docs).