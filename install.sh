#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-2.0-only
set -euo pipefail

log() { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
die() { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }

in_tree() {
  local mark
  mark=$(modinfo -F intree "$1") || die "Could not inspect $1."
  [[ $mark == Y ]]
}

kernel_provides_reject() {
  local file
  file=$(modinfo -n nft_reject_inet 2>/dev/null) || return 1
  [[ $file == '(builtin)' ]] || in_tree "$file"
}

(( EUID == 0 )) || die "Root is required. Run: sudo ./install.sh"
kernel=$(uname -r)
if kernel_provides_reject; then
  log "Kernel $kernel already provides nft_reject_inet."
else
  cd -- "$(dirname -- "${BASH_SOURCE[0]}")"
  source ./dkms.conf
  [[ $kernel =~ $BUILD_EXCLUSIVE_KERNEL ]] || die "Unsupported kernel: $kernel.
This fix covers JetPack 6 on Linux 5.15 and JetPack 7 on Linux 6.8. Nothing was changed."
  command -v dkms >/dev/null || die "DKMS is required. Run: sudo apt install --no-install-recommends dkms"
  build=/lib/modules/$kernel/build
  if [[ ! -f $build/Makefile || ! -f $build/.config || ! -s $build/Module.symvers ||
        ! -f $build/include/net/netfilter/nft_reject.h || ! -f $build/include/net/netfilter/nf_tables.h ]] ||
     ! grep -Fxq "$kernel" "$build/include/config/kernel.release" 2>/dev/null; then
    if [[ $(dpkg-query -W -f='${db:Status-Status}' nvidia-l4t-kernel 2>/dev/null) != installed ]]; then
      die "Install the headers for $kernel so that /lib/modules/$kernel/build exists."
    fi
    if ! dpkg-query -L nvidia-l4t-kernel | grep -F "/lib/modules/$kernel/" >/dev/null; then
      die "A newer NVIDIA kernel is installed. Reboot to start it:
    sudo reboot
After reboot, run: sudo ./install.sh"
    fi
    die "Missing or mismatched headers for $kernel. Run:
    sudo apt install nvidia-l4t-kernel-headers=\"\$(dpkg-query -W -f='\${Version}' nvidia-l4t-kernel)\""
  fi

  # Build separately so a failed rebuild leaves the installed version working.
  work=$(mktemp -d)
  trap 'rm -rf "$work"' EXIT
  package=$PACKAGE_NAME/$PACKAGE_VERSION
  src=$work/$PACKAGE_NAME-$PACKAGE_VERSION
  mkdir -p "$src"/{5.15,6.8}
  cp dkms.conf src/Kbuild "$src/"
  cp src/5.15/*.c "$src/5.15/"
  cp src/6.8/*.c "$src/6.8/"

  log "Building $package for $kernel"
  stage=("$package" -k "$kernel" --dkmstree "$work" --sourcetree "$work")
  if ! dkms build "${stage[@]}"; then
    find "$work" -name make.log -exec cat {} + >&2
    die "DKMS build failed for $kernel."
  fi
  want=$(modinfo -F vermagic nf_tables 2>/dev/null || true)
  for module in "${BUILT_MODULE_NAME[@]}"; do
    got=$(modinfo -F vermagic "$(find "$work" -name "$module.ko*" -print -quit)")
    [[ ${got%% *} == "$kernel" && ( -z $want || $got == "$want" ) ]] ||
      die "Incompatible vermagic for $module: $got"
  done
  dkms mktarball "${stage[@]}" --archive "$work/fix.tar"

  dkms status -m "$PACKAGE_NAME" | sed 's/[,:].*//' | sort -u | xargs -r -n1 dkms remove --all
  rm -rf /usr/src/warp-nft-fix-[0-9]*
  # DKMS 2.8.7 does not delete the folder it unpacks this into.
  TMPDIR=$work dkms ldtarball "$work/fix.tar"
  for file in /lib/modules/"$kernel"/kernel/net/netfilter/nft_reject{,_inet}.ko; do
    [[ -f $file ]] || continue
    in_tree "$file" || rm -f "$file"
  done
  dkms install "$package" -k "$kernel"
fi

log "Loading nft_reject_inet and enabling it at boot"
modprobe nft_reject_inet || die "Could not load nft_reject_inet."
boot=/etc/modules-load.d/warp-nft-reject.conf
mkdir -p /etc/modules-load.d
echo nft_reject_inet > "$boot" || die "Could not write $boot."
log "The nftables reject expression is now available."
cat <<EOF

Next: switch WARP to full-tunnel mode and connect:
    warp-cli mode warp
    warp-cli connect
    warp-cli status            # -> Connected

Validate with:
    ./test-warp.sh
EOF
