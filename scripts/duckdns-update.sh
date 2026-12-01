#!/usr/bin/env bash
# Point the DuckDNS domain (and all its subdomains) at the k3s server's current public IP.
# Needed after a rebuild, because a new public IP comes with new infrastructure.
#
# One-time setup (the token is on https://www.duckdns.org after login; never commit it):
#   mkdir -p ~/.config/platform && read -rs -p "DuckDNS token: " t && printf '%s' "$t" > ~/.config/platform/duckdns.token && chmod 600 ~/.config/platform/duckdns.token
#
#   ./scripts/duckdns-update.sh
set -euo pipefail

DOMAIN="${DUCKDNS_DOMAIN:-platform-infra}" # <DOMAIN>.duckdns.org
TOKEN_FILE="${DUCKDNS_TOKEN_FILE:-$HOME/.config/platform/duckdns.token}"
RG="rg-platform-prod"

if [[ ! -s "$TOKEN_FILE" ]]; then
  echo "No DuckDNS token at $TOKEN_FILE (see the setup line at the top of this script)." >&2
  exit 1
fi

if ! grep -Eqx '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' "$TOKEN_FILE"; then
  echo "$TOKEN_FILE doesn't look like a DuckDNS token (expected xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx). Save it again." >&2
  exit 1
fi

ip=$(az network public-ip show -g "$RG" -n pip-k3s-server --query ipAddress -o tsv)
# Token goes in a curl config read from stdin, so it never shows up in the process list.
answer=$(printf 'url = "https://www.duckdns.org/update?domains=%s&token=%s&ip=%s"\n' "$DOMAIN" "$(cat "$TOKEN_FILE")" "$ip" |
  curl -fsS --max-time 20 -K -)
if [[ "$answer" != "OK" ]]; then
  echo "DuckDNS update failed (answer: $answer)" >&2
  exit 1
fi
echo "$DOMAIN.duckdns.org -> server public IP (updated)"
