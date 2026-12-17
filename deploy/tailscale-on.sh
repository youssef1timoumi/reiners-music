#!/bin/sh
# Once Tailscale is set up on this server (`tailscale up`), point Reiner's Music at its
# Tailscale address and restart it. Run from this folder.
set -eu
ip=$(tailscale ip -4 | head -n1)
[ -n "$ip" ] || { echo "No Tailscale address: run 'tailscale up' first." >&2; exit 1; }
touch .env
grep -v '^REINERS_LISTEN=\|^REINERS_PUBLIC_HOST=' .env > .env.new || true
printf 'REINERS_LISTEN=%s:26541\nREINERS_PUBLIC_HOST=%s\n' "$ip" "$ip" >> .env.new
mv .env.new .env
chmod 600 .env
docker compose up -d --force-recreate
echo "Listening on $ip:26541, for your Tailscale network only."
echo "Give someone a key: docker compose run --rm reiners-music add-key <name>"
