#!/usr/bin/env bash
#
# test-warp.sh — Validate that Cloudflare WARP works in full-tunnel (TUN) mode.
# Switches WARP to warp mode, connects, and checks that traffic egresses through
# Cloudflare (warp=on). Does not need root.
#
set -uo pipefail

TRACE="https://www.cloudflare.com/cdn-cgi/trace"
log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

command -v warp-cli >/dev/null || die "warp-cli not found."

if ! lsmod | grep -q '^nft_reject'; then
  warn "nft_reject is not loaded. Run ./install.sh first (TUN mode will fail without it)."
fi

log "Direct (no WARP):"
curl -s --max-time 10 "$TRACE" | grep -E '^(warp|ip|colo)=' | sed 's/^/    /' || warn "no direct connectivity?"

log "Switching WARP to full-tunnel mode and connecting..."
warp-cli mode warp        >/dev/null 2>&1
warp-cli connect          >/dev/null 2>&1

# Wait up to 20s for Connected
ok=0
for i in $(seq 1 10); do
  sleep 2
  s="$(warp-cli status 2>/dev/null | head -1)"
  printf '    t+%02ds: %s\n' "$((i*2))" "$s"
  echo "$s" | grep -qi 'Connected' && { ok=1; break; }
done
[ "$ok" -eq 1 ] || die "WARP did not reach Connected. Check: journalctl -u warp-svc -n 50"

log "Through WARP (TUN):"
out="$(curl -s --max-time 15 "$TRACE" | grep -E '^(warp|ip|colo)=')"
echo "$out" | sed 's/^/    /'
echo "$out" | grep -q '^warp=on' \
  && log "PASS — traffic is going through Cloudflare WARP in full-tunnel mode." \
  || die "warp= is not 'on'. Tunnel is up but egress is not WARP — investigate."
