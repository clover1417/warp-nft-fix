#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -uo pipefail

TRACE="https://www.cloudflare.com/cdn-cgi/trace"
log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

command -v warp-cli >/dev/null || die "warp-cli not found."

if ! grep -q '^nft_reject_inet ' /proc/modules && [[ $(modinfo -n nft_reject_inet 2>/dev/null) != '(builtin)' ]]; then
  warn "nft_reject_inet is not loaded. Run sudo ./install.sh first."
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
  grep -Eqi '^(Status update:[[:space:]]*)?Connected[[:space:]]*$' <<< "$s" && { ok=1; break; }
done
[ "$ok" -eq 1 ] || die "WARP did not reach Connected. Check: journalctl -u warp-svc -n 50"

log "Through WARP (TUN):"
out="$(curl -s --max-time 15 "$TRACE" | grep -E '^(warp|ip|colo)=')"
echo "$out" | sed 's/^/    /'
echo "$out" | grep -q '^warp=on' \
  && log "PASS: traffic is going through Cloudflare WARP in full-tunnel mode." \
  || die "WARP reports Connected, but the trace did not return warp=on."
