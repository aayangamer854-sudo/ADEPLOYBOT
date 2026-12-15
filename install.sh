#!/usr/bin/env bash
set -Eeuo pipefail

APP_NAME="AVM VPS Manager"
SERVICE="avm-vps-manager"
INSTALL_DIR="/opt/avm-vps-manager"
ENV_FILE="/etc/avm-vps-manager.env"
SOURCE_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"

log(){ printf '\n\033[1;36m[AVM]\033[0m %s\n' "$*"; }
warn(){ printf '\n\033[1;33m[WARN]\033[0m %s\n' "$*" >&2; }
die(){ printf '\n\033[1;31m[ERROR]\033[0m %s\n' "$*" >&2; exit 1; }

[[ "${EUID}" -eq 0 ]] || die "Run as root: sudo bash install.sh"
command -v apt-get >/dev/null 2>&1 || die "This installer supports Ubuntu/Debian (apt-get) only."
[[ -f "$SOURCE_DIR/AVM-VPS.py" ]] || die "AVM-VPS.py not found beside install.sh. Extract the complete ZIP first."

export DEBIAN_FRONTEND=noninteractive
log "Updating apt package index and installing required OS packages..."
apt-get update
apt-get install -y --no-install-recommends ca-certificates curl gnupg lsb-release \
  python3 python3-venv python3-pip python3-dev build-essential \
  iproute2 iputils-ping procps sqlite3 rsync

PYTHON_BIN="$(command -v python3)"
"$PYTHON_BIN" - <<'PY' || die "Python 3.8 or newer is required."
import sys
if sys.version_info < (3, 8):
    raise SystemExit(1)
print("Python", sys.version.split()[0], "OK")
PY

# Create the snap home only when /root is writable. Never mask a read-only filesystem.
if [[ -d /root && -w /root ]]; then
  install -d -m 0700 /root/snap
else
  warn "/root is not writable; skipping /root/snap creation. Snap/LXD may need provider-side filesystem support."
fi

# Install snapd only when snap is not present. Install LXD only when a usable LXD server is absent.
if ! command -v snap >/dev/null 2>&1; then
  log "Snap is not installed; installing snapd..."
  apt-get install -y snapd
  systemctl enable --now snapd.socket 2>/dev/null || true
  if [[ ! -e /snap ]]; then ln -s /var/lib/snapd/snap /snap 2>/dev/null || true; fi
  for _ in $(seq 1 30); do command -v snap >/dev/null 2>&1 && break; sleep 2; done
fi

LXD_READY=0
if command -v lxc >/dev/null 2>&1; then
  if lxc info >/dev/null 2>&1; then
    LXD_READY=1
    log "Existing LXD server detected; skipping LXD installation."
  fi
fi
if [[ "$LXD_READY" -eq 0 ]]; then
  if command -v snap >/dev/null 2>&1 && snap list lxd >/dev/null 2>&1; then
    log "LXD snap is already installed; starting it..."
    snap start lxd 2>/dev/null || true
  elif command -v snap >/dev/null 2>&1; then
    log "Installing LXD from Snap..."
    snap install lxd
  else
    die "Snap is unavailable. Install snapd or use a VPS image that supports Snap."
  fi
  for _ in $(seq 1 60); do
    if command -v lxc >/dev/null 2>&1 && lxc info >/dev/null 2>&1; then LXD_READY=1; break; fi
    sleep 2
  done
fi
[[ "$LXD_READY" -eq 1 ]] || die "LXD daemon did not become ready. Check: snap services lxd; journalctl -u snap.lxd.daemon -n 80"

# Initialize LXD only when no storage pool exists. Existing LXD configuration is preserved.
if ! lxc storage list --format csv 2>/dev/null | grep -q .; then
  log "No LXD storage pool found; running non-interactive initialization..."
  lxd init --auto || die "LXD auto-init failed. Check LXD storage/kernel/nesting support."
else
  log "Existing LXD storage pool detected; keeping current configuration."
fi

# Ensure the default storage pool exists for the bot's configured default.
if ! lxc storage show default >/dev/null 2>&1; then
  EXISTING_POOL="$(lxc storage list --format csv 2>/dev/null | head -n1 | cut -d, -f1 || true)"
  if [[ -n "$EXISTING_POOL" ]]; then
    warn "Storage pool 'default' does not exist; existing pool '$EXISTING_POOL' found. Set DEFAULT_STORAGE_POOL in $ENV_FILE to that name."
  else
    die "No usable LXD storage pool exists."
  fi
fi

# Install supported images once; aliases already present are left untouched.
install_image(){
  local remote="$1" alias="$2"
  if lxc image alias list 2>/dev/null | awk '{print $1}' | grep -Fxq "$alias"; then
    log "Image alias '$alias' already exists; skipping."
    return 0
  fi
  log "Downloading image $remote as alias $alias ..."
  if lxc image copy "$remote" local: --alias "$alias" --auto-update; then
    log "Image '$alias' installed."
  else
    warn "Could not download '$alias' ($remote). You can retry later with: lxc image copy '$remote' local: --alias '$alias' --auto-update"
  fi
}
install_image "ubuntu:20.04" "ubuntu-20.04"
install_image "ubuntu:22.04" "ubuntu-22.04"
install_image "ubuntu:24.04" "ubuntu-24.04"
install_image "images:debian/10" "debian-10"
install_image "images:debian/11" "debian-11"
install_image "images:debian/12" "debian-12"
install_image "images:debian/13" "debian-13"

log "Installing/updating AVM VPS Manager files..."
install -d -m 0755 "$INSTALL_DIR"
install -m 0644 "$SOURCE_DIR/AVM-VPS.py" "$INSTALL_DIR/AVM-VPS.py"
install -m 0644 "$SOURCE_DIR/requirements.txt" "$INSTALL_DIR/requirements.txt"

if [[ ! -x "$INSTALL_DIR/.venv/bin/python" ]]; then
  "$PYTHON_BIN" -m venv "$INSTALL_DIR/.venv"
fi
"$INSTALL_DIR/.venv/bin/python" -m pip install --upgrade pip
"$INSTALL_DIR/.venv/bin/python" -m pip install -r "$INSTALL_DIR/requirements.txt"
"$INSTALL_DIR/.venv/bin/python" -m py_compile "$INSTALL_DIR/AVM-VPS.py" || die "Python syntax check failed; bot was not started."

# Preserve existing environment settings and database. Ask for token only on first install.
if [[ ! -f "$ENV_FILE" ]]; then
  log "First-time configuration: Discord bot token is required."
  read -r -s -p "Discord Bot Token: " DISCORD_TOKEN_INPUT
  printf '\n'
  [[ -n "$DISCORD_TOKEN_INPUT" ]] || die "Discord token cannot be empty."
  read -r -p "Main Admin Discord User ID (optional, press Enter to skip): " MAIN_ADMIN_INPUT
  read -r -p "Bot prefix [ & ]: " PREFIX_INPUT
  PREFIX_INPUT="${PREFIX_INPUT:-&}"
  read -r -p "Public server IP (optional, default 127.0.0.1): " PUBLIC_IP_INPUT
  PUBLIC_IP_INPUT="${PUBLIC_IP_INPUT:-127.0.0.1}"
  {
    printf 'DISCORD_TOKEN=%q\n' "$DISCORD_TOKEN_INPUT"
    printf 'MAIN_ADMIN_ID=%q\n' "${MAIN_ADMIN_INPUT:-0}"
    printf 'BOT_NAME=%q\n' "AVM VPS Manager"
    printf 'BOT_DEVELOPER=%q\n' "AVM Team"
    printf 'BOT_VERSION=%q\n' "9.0-PRO"
    printf 'PREFIX=%q\n' "$PREFIX_INPUT"
    printf 'YOUR_SERVER_IP=%q\n' "$PUBLIC_IP_INPUT"
    printf 'DEFAULT_STORAGE_POOL=%q\n' "default"
    printf 'VPS_USER_ROLE_ID=%q\n' "0"
  } > "$ENV_FILE"
  chmod 600 "$ENV_FILE"
else
  log "Existing $ENV_FILE found; preserving token and configuration."
  chmod 600 "$ENV_FILE"
fi

# Create service only if missing; replace the unit so it always points to the current installation.
cat > "/etc/systemd/system/${SERVICE}.service" <<UNIT
[Unit]
Description=AVM VPS Manager Discord Bot
After=network-online.target snapd.service snap.lxd.daemon.service
Wants=network-online.target

[Service]
Type=simple
User=root
WorkingDirectory=${INSTALL_DIR}
EnvironmentFile=${ENV_FILE}
ExecStart=${INSTALL_DIR}/.venv/bin/python ${INSTALL_DIR}/AVM-VPS.py
Restart=on-failure
RestartSec=5
TimeoutStartSec=0

[Install]
WantedBy=multi-user.target
UNIT

systemctl daemon-reload
systemctl enable "$SERVICE"
systemctl restart "$SERVICE" || true

log "Installation finished."
echo "Bot status: systemctl status $SERVICE --no-pager"
echo "Live logs:  journalctl -u $SERVICE -f"
echo "Restart:    systemctl restart $SERVICE"
echo "Stop:       systemctl stop $SERVICE"
echo "LXD images: lxc image list"
echo "Config:     $ENV_FILE (permissions 600)"
