# AVM VPS Manager

Complete Ubuntu/Debian installer for the AVM VPS Manager Discord bot.

## Install

1. Upload/extract this ZIP on an Ubuntu/Debian VPS.
2. Run from the extracted directory:

```bash
sudo bash install.sh
```

The installer installs missing apt packages, Python/venv dependencies, Snap (if absent), LXD via Snap (only if no working LXD server exists), initializes LXD only if no storage pool exists, and downloads supported Ubuntu/Debian images only when their aliases are missing. Existing LXD storage configuration, bot database, and `/etc/avm-vps-manager.env` are preserved.

## Management

```bash
sudo systemctl status avm-vps-manager --no-pager
sudo systemctl restart avm-vps-manager
sudo systemctl stop avm-vps-manager
sudo journalctl -u avm-vps-manager -f
lxc image list
lxc list
```

## Images

- Ubuntu 20.04, 22.04, 24.04
- Debian 10, 11, 12, 13

Image downloads that fail because of provider/network restrictions are reported as warnings; rerun `sudo bash install.sh` after connectivity is restored. Existing image aliases are skipped.

## Requirements / notes

- Ubuntu or Debian with `apt-get` and systemd.
- Root access.
- LXD-compatible kernel and VPS provider support for nesting/containers.
- Discord bot token. Enable Message Content Intent and Server Members Intent in the Discord Developer Portal if the bot requires them.
- Configure a real public bridge/network and firewall separately if VPS users need public IPv4 connectivity. Installing LXD and images alone does not assign public IPv4 addresses.
- The bot runs as root because it controls host LXD containers. Run only in a trusted environment and protect `/etc/avm-vps-manager.env`.
