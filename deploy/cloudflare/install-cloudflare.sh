#!/usr/bin/env bash
# Install the Cloudflare Tunnel edition of the on-demand RDP gateway on the
# always-on home Linux device.
#
# Supports systemd (Debian/Ubuntu/etc.) and Alpine/OpenRC. Run as root from the
# repository root:
#
#   sudo bash deploy/cloudflare/install-cloudflare.sh
#
# Optional environment:
#   INIT_SYSTEM=systemd|openrc   force the init system
#
# Prerequisites:
#   - cloudflared and python3 installed
#   - /etc/cloudflared/switch.yml and /etc/cloudflared/rdp.yml prepared from
#     deploy/cloudflare/*.yml.example with your tunnel UUIDs and hostnames
set -euo pipefail

SRC="$(cd "$(dirname "$0")" && pwd)"
REPO_ROOT="$(cd "$SRC/../.." && pwd)"

INIT="${INIT_SYSTEM:-}"
if [ -z "$INIT" ]; then
  if command -v systemctl >/dev/null 2>&1; then
    INIT=systemd
  elif command -v rc-service >/dev/null 2>&1; then
    INIT=openrc
  else
    echo "error: cannot detect init system; set INIT_SYSTEM=systemd|openrc" >&2
    exit 1
  fi
fi

if ! command -v cloudflared >/dev/null 2>&1; then
  echo "error: cloudflared not found in PATH." >&2
  echo "  Alpine: apk add --no-cache cloudflared python3" >&2
  echo "  Debian/Ubuntu: install cloudflared from Cloudflare's package repo, then apt install -y python3" >&2
  exit 1
fi
CLOUDFLARED_BIN="$(command -v cloudflared)"

if ! command -v python3 >/dev/null 2>&1; then
  echo "error: python3 not found. Alpine: apk add --no-cache python3" >&2
  exit 1
fi

CONFIGS_READY=1
for f in /etc/cloudflared/switch.yml /etc/cloudflared/rdp.yml; do
  if [ ! -f "$f" ]; then
    echo "warning: $f not found; create it from deploy/cloudflare/*.yml.example" >&2
    CONFIGS_READY=0
  fi
done

install -d -m 0755 /usr/local/bin /etc/rdp-gateway-cf /var/www/rdp-gateway-cf /var/lib/rdp-gateway-cf
install -d -m 0700 /etc/cloudflared
install -m 0755 "$SRC/rdp-switch-cf.py" /usr/local/bin/rdp-switch-cf.py
install -m 0644 "$SRC/web/rdp-switch.html" /var/www/rdp-gateway-cf/rdp-switch.html

if [ ! -f /etc/rdp-gateway-cf/config.env ]; then
  install -m 0644 "$SRC/config.env.example" /etc/rdp-gateway-cf/config.env
  sed -i "s|^CONNECTOR_MANAGER=.*|CONNECTOR_MANAGER=$INIT|" /etc/rdp-gateway-cf/config.env
  echo "created /etc/rdp-gateway-cf/config.env (review values before use)"
fi

restart_or_start_openrc() {
  svc="$1"
  if rc-service "$svc" status >/dev/null 2>&1; then
    rc-service "$svc" restart
  else
    rc-service "$svc" start
  fi
}

if [ "$INIT" = "systemd" ]; then
  for unit in cloudflared-switch.service cloudflared-rdp.service rdp-switch-cf.service; do
    sed "s|/usr/bin/cloudflared|$CLOUDFLARED_BIN|g" "$SRC/$unit" > "/etc/systemd/system/$unit"
  done
  systemctl daemon-reload
  systemctl enable cloudflared-switch.service rdp-switch-cf.service
  # The RDP connector is strictly on-demand: never enable or start it at boot.
  systemctl disable cloudflared-rdp.service >/dev/null 2>&1 || true
  systemctl stop cloudflared-rdp.service >/dev/null 2>&1 || true
  if [ "$CONFIGS_READY" = "1" ]; then
    systemctl restart cloudflared-switch.service rdp-switch-cf.service
  else
    echo "tunnel configs missing: services installed and enabled, but not started yet"
  fi
elif [ "$INIT" = "openrc" ]; then
  for svc in cloudflared-switch cloudflared-rdp rdp-switch-cf; do
    sed "s|/usr/bin/cloudflared|$CLOUDFLARED_BIN|g" "$SRC/$svc.openrc" > "/etc/init.d/$svc"
    chmod 0755 "/etc/init.d/$svc"
  done
  rc-update add cloudflared-switch default >/dev/null
  rc-update add rdp-switch-cf default >/dev/null
  # The RDP connector is strictly on-demand: not in any runlevel.
  rc-update del cloudflared-rdp default >/dev/null 2>&1 || true
  rc-service cloudflared-rdp stop >/dev/null 2>&1 || true
  if [ "$CONFIGS_READY" = "1" ]; then
    restart_or_start_openrc cloudflared-switch
    restart_or_start_openrc rdp-switch-cf
  else
    echo "tunnel configs missing: services installed and enabled, but not started yet"
  fi
else
  echo "error: unsupported INIT_SYSTEM=$INIT" >&2
  exit 1
fi

echo "done."
echo "  1. Edit /etc/rdp-gateway-cf/config.env (hostnames, Windows user, LAN address)."
echo "  2. Ensure /etc/cloudflared/switch.yml and /etc/cloudflared/rdp.yml are correct."
echo "  3. Protect switch.example.com and rdp.example.com with Cloudflare Access."
echo "  4. Open https://switch.example.com/ and enable the gateway to test."