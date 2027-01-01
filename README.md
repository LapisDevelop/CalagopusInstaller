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

## Deployment modes

| Mode       | Description                                 | Option         |
| ---------- | ------------------------------------------- | -------------- |
| All-in-One | Panel and integrated Wings on one host      | `--aio`        |
| Panel only | Standalone Panel for separate Wings hosts   | `--panel-only` |
| Wings only | Standalone Wings node for an existing Panel | `--wings-only` |

The installer asks which one you want. For Panel images, Wings access, and converting to Heavy, see [installation choices](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Installation-choices).

## Features

- Guided or [unattended installation](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Unattended-installation) from one command
- All-in-One, Panel-only, and Wings-only deployment modes
- Basic or extension-ready (Heavy) Panel images, including [later conversion](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Update-and-maintain#switch-an-existing-installation-to-heavy)
- Automatic Docker, networking, HTTPS, and active-UFW setup, with a DNS check
- Automatic first-administrator creation with public registration left disabled
- [Safe resume](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Update-and-maintain#resume-an-interrupted-installation), encryption-key preservation, and Heavy-conversion rollback
- [Automatic pairing](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Pair-Wings-with-the-Panel) of standalone Wings with the Panel
- [Memory, disk, swap, game ports, and SFTP port](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Server-resources) set up for you
- [Egg collections and eggs](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Eggs) added during installation, and a quick [test server](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Test-server) to check that everything works
- [MariaDB](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Game-server-databases) for the databases of game servers, reachable from the internet or private
- [Outgoing mail and two-factor authentication](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Panel-settings) for the Panel
- [Panel backups and restore](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Backups#panel-backups), and local or S3 storage for [game server backups](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Backups#game-server-backups)
- A [menu](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Update-and-maintain) for updates, checks, backups and more when you run the installer again
- [Updates](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Update-and-maintain#update-an-existing-installation) with automatic backup and rollback
- [Health checks](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Update-and-maintain#check-an-installation) for the Panel, Wings, HTTPS, and SFTP

## Documentation

For more advanced setups, see the [wiki](https://github.com/LapisDevelop/CalagopusInstaller/wiki):

| Page | About |
| ---- | ----- |
| [Installation choices](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Installation-choices) | Deployment modes, Panel images, and Wings access |
| [Unattended installation](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Unattended-installation) | Example commands without prompts |
| [Pair Wings with the Panel](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Pair-Wings-with-the-Panel) | Automatic pairing, and the API key it needs |
| [Server resources](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Server-resources) | Memory and disk limits, swap, game server ports, and the SFTP port |
| [Eggs](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Eggs) | Egg collections, and installing eggs |
| [Test server](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Test-server) | Creating a quick game server to check that the node works |
| [Game server databases](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Game-server-databases) | Installing MariaDB for plugins and apps that need a database |
| [Panel settings](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Panel-settings) | Outgoing mail, and two-factor authentication |
| [Backups](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Backups) | Storage for game server backups, and backing up or restoring the Panel |
| [Update and maintain](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Update-and-maintain) | Update, check, resume, or switch to Heavy |
| [Planned improvements](https://github.com/LapisDevelop/CalagopusInstaller/wiki/Planned-improvements) | What is done and what may come next |

## Supported systems

| Category         | Supported (and tested)                                                 |
| ---------------- | ---------------------------------------------------------------------- |
| Operating system | Ubuntu or Debian (see [compatibility testing](#compatibility-testing)) |
| CPU architecture | amd64/x86_64 or arm64/aarch64                                          |
| Privileges       | `root` or a user with `sudo` access                                    |

The installer (should) run on any Ubuntu or Debian-based system, but will ask for confirmation before proceeding on untested systems. It does not support 32-bit systems or other CPU architectures as neither does Calagopus.

## Compatibility testing

A system is marked as tested (and working) only after a complete fresh-machine installation passes.

| System               | Status          |
| -------------------- | --------------- |
| Ubuntu 26.10         | ✅ Tested       |
| Ubuntu 26.04 LTS     | ✅ Tested       |
| Ubuntu 24.04 LTS     | ✅ Tested       |
| Ubuntu 22.04 LTS     | ✅ Tested       |
| Debian 13 (Trixie)   | ✅ Tested       |
| Debian 12 (Bookworm) | ✅ Tested       |

## Support

**For the script itself**, you can ask and/or suggest improvements on the [Discord Server](https://discord.gg/t3ZyCSVhAR); for **Calagopus** questions see the [official Calagopus documentation](https://calagopus.com/docs).