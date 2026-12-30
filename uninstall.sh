#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*" >&2; }
fail() { warn "$*"; failed=1; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

(( EUID == 0 )) || die "Root is required. Run: sudo ./uninstall.sh"

failed=0
if command -v warp-cli >/dev/null; then
  log "Disconnecting WARP and switching to proxy mode"
  # warp-cli refuses root, because the WARP terms were accepted by the user.
  warp() { sudo -Hu "${SUDO_USER:-root}" warp-cli "$@" </dev/null >/dev/null; }
  warp disconnect || warn "Could not disconnect WARP."
  warp mode proxy || warn "Could not switch WARP to proxy mode. Run later: warp-cli mode proxy"
fi

log "Unloading nft_reject modules"
for module in nft_reject_inet nft_reject; do
  grep -q "^$module " /proc/modules || continue
  rmmod "$module" 2>/dev/null || warn "$module will stay in memory until the next reboot."
done

log "Removing warp-nft-fix and its boot file"
rm -f /etc/modules-load.d/warp-nft-reject.conf || fail "Could not remove the boot file."

# Save the paths before DKMS removes them. Running depmod on an empty kernel directory repopulates it.
shopt -s nullglob
files=(/lib/modules/*/kernel/net/netfilter/nft_reject{,_inet}.ko
       /lib/modules/*/updates/dkms/nft_reject{,_inet}.ko{,.gz,.xz,.zst})
if command -v dkms >/dev/null; then
  dkms status -m warp-nft-fix | sed 's/[,:].*//' | sort -u |
    xargs -r -n1 dkms remove --all --no-depmod || fail "Could not remove all DKMS entries."
fi
rm -rf /var/lib/dkms/warp-nft-fix || fail "Could not remove the DKMS records."
rm -rf /usr/src/warp-nft-fix-[0-9]* || fail "Could not remove the DKMS sources."

declare -A kernels=()
for file in "${files[@]}"; do
  if [[ -f $file ]]; then
    mark=$(modinfo -F intree "$file") || { fail "Could not inspect $file. Keeping it."; continue; }
    [[ $mark == Y ]] && continue
  fi
  rm -f "$file" || fail "Could not remove $file."
  path=${file#/lib/modules/}
  kernels[${path%%/*}]=1
done
for kernel in "${!kernels[@]}"; do
  dir=/lib/modules/$kernel
  rmdir --ignore-fail-on-non-empty "$dir/updates/dkms" "$dir/updates" "$dir" 2>/dev/null || true
  [[ ! -d $dir ]] || depmod -a "$kernel" || fail "Could not update module dependencies for $kernel."
done

(( failed == 0 )) || die "Some steps failed. See the warnings above."
log "Removed the WARP nft_reject fix."
