#!/bin/sh
# Copy gateway files into system locations. It does NOT configure Nginx or DNS
# automatically: follow docs/vps-setup.md and edit the example configs first.
set -eu

if [ "$(id -u)" -ne 0 ]; then
  echo "Please run as root" >&2
  exit 1
fi

SCRIPT_DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
ROOT_DIR=$(CDPATH= cd -- "$SCRIPT_DIR/../.." && pwd)

install -d -m 0755 /opt/rdp-gateway
install -d -m 0755 /etc/rdp-gateway
install -d -m 0755 /var/lib/rdp-gateway
install -d -m 0755 /var/www/rdp-gateway
install -d -m 0755 /etc/nginx/stream.d

install -m 0755 "$SCRIPT_DIR/rdp-switch.py" /opt/rdp-gateway/rdp-switch.py
install -m 0644 "$SCRIPT_DIR/rdp-switch.service" /etc/systemd/system/rdp-switch.service
install -m 0644 "$SCRIPT_DIR/web/index.html" /var/www/rdp-gateway/index.html
install -m 0644 "$SCRIPT_DIR/web/rdp-switch.html" /var/www/rdp-gateway/rdp-switch.html

if [ ! -f /etc/rdp-gateway/config.env ]; then
  install -m 0600 "$ROOT_DIR/.env.example" /etc/rdp-gateway/config.env
  echo "Created /etc/rdp-gateway/config.env — edit PUBLIC_HOST and paths before starting."
else
  echo "Keeping existing /etc/rdp-gateway/config.env"
fi

echo "Files installed. Next steps:"
echo "  1. Edit /etc/rdp-gateway/config.env"
echo "  2. Configure Nginx HTTPS site and stream include per docs/vps-setup.md"
echo "  3. Create Basic Auth file /etc/nginx/.rdp_switch_htpasswd"
echo "  4. systemctl daemon-reload && systemctl enable --now rdp-switch"
