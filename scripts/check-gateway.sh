#!/bin/sh
# Quick health check for the on-demand RDP gateway.
# Usage:
#   ./check-gateway.sh rdp.example.com [user]
# If [user] is supplied, you will be prompted by curl for the Basic Auth password.
set -eu

DOMAIN=${1:-}
USER_NAME=${2:-}

if [ -z "$DOMAIN" ]; then
  echo "Usage: $0 <gateway-domain> [basic-auth-user]" >&2
  exit 2
fi

echo "== HTTPS /health =="
curl -fsS --max-time 8 "https://$DOMAIN/health"
echo

echo "== local rdp-switch service =="
if command -v systemctl >/dev/null 2>&1; then
  systemctl is-active rdp-switch || true
fi

echo "== listening sockets (public port should be absent when OFF) =="
if command -v ss >/dev/null 2>&1; then
  ss -lntp 2>/dev/null | grep -E ':(33890|23389|9393)\b' || true
else
  netstat -lnt 2>/dev/null | grep -E ':(33890|23389|9393)\b' || true
fi

if [ -n "$USER_NAME" ]; then
  echo "== switch API status (Basic Auth) =="
  curl -fsS --max-time 8 -u "$USER_NAME" "https://$DOMAIN/rdp-switch/api/status"
  echo
fi
