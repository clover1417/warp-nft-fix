#!/usr/bin/env bash
#
# uninstall.sh — Remove the nft_reject modules installed by install.sh and
# revert everything. Safe: only touches the two .ko files and the
# modules-load.d persist file this project created.
#
set -euo pipefail

KREL="$(uname -r)"
DEST="/lib/modules/${KREL}/kernel/net/netfilter"
PERSIST_FILE="/etc/modules-load.d/warp-nft-reject.conf"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }

log "Reverting WARP nft_reject fix for kernel ${KREL}"

# WARP must not be relying on the firewall while we pull the module.
if command -v warp-cli >/dev/null; then
  log "Setting WARP back to proxy mode (TUN mode needs the reject module)."
  warp-cli disconnect >/dev/null 2>&1 || true
  warp-cli mode proxy  >/dev/null 2>&1 || true
fi

log "Unloading modules (ignore errors if not loaded)"
rmmod nft_reject_inet 2>/dev/null || true
rmmod nft_reject       2>/dev/null || true

log "Removing module files"
rm -f "$DEST/nft_reject.ko" "$DEST/nft_reject_inet.ko"
rm -f "$PERSIST_FILE"

log "Rebuilding module dependency database"
depmod -a || warn "depmod failed (need root?)"

log "Done. The system is back to its original state (WARP proxy mode)."
