#!/usr/bin/env bash
#
# install.sh — Build and install the nft_reject / nft_reject_inet kernel modules
# on NVIDIA Jetson (L4T R36.x, kernel 5.15.x-tegra) so Cloudflare WARP can run
# in full-tunnel (TUN) mode.
#
# Why this is needed:
#   The stock Jetson kernel is built with `# CONFIG_NFT_REJECT is not set`, so the
#   nftables `reject` expression is unavailable. Cloudflare WARP installs an
#   nftables kill-switch firewall containing `reject` rules *before* it brings up
#   the tunnel; the rules fail to load, the firewall is aborted, and warp-svc
#   silently falls back to Disconnected. `warp-cli connect` reports "Success" but
#   the status never leaves Disconnected(Manual).
#
#   This script builds ONLY the two missing modules out-of-tree against the
#   already-present kernel source tree and Module.symvers, so the result matches
#   the running kernel's ABI exactly. It does NOT rebuild or flash the kernel
#   Image, so there is no risk to boot.
#
# Safe & reversible: run ./uninstall.sh to remove everything this adds.
#
set -euo pipefail

KREL="$(uname -r)"                       # e.g. 5.15.148-tegra
KVER="${KREL%-tegra}"                    # e.g. 5.15.148
BUILD="/lib/modules/${KREL}/build"
DEST="/lib/modules/${KREL}/kernel/net/netfilter"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
WORK="$(mktemp -d)"
PERSIST_FILE="/etc/modules-load.d/warp-nft-reject.conf"
STABLE_BASE="https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git/plain/net/netfilter"

log()  { printf '\033[1;32m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[!]\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31m[x]\033[0m %s\n' "$*" >&2; exit 1; }
cleanup() { rm -rf "$WORK"; }
trap cleanup EXIT

need_root_hint() {
  cat <<EOF

This step needs root. Re-run with sudo, e.g.:
    sudo ./install.sh
EOF
}

# ---------------------------------------------------------------------------
log "Cloudflare WARP nft_reject fix — Jetson L4T R36.x"
echo "    kernel: ${KREL}   (upstream base: v${KVER})"

# 1. Sanity checks ----------------------------------------------------------
case "$KREL" in
  *-tegra) ;;
  *) warn "Kernel '${KREL}' is not a -tegra kernel. This tool targets Jetson L4T. Continuing anyway." ;;
esac

[ -d "$BUILD" ] || die "Kernel build tree not found at $BUILD
    Install it with: sudo apt-get install nvidia-l4t-kernel-headers  (or the matching headers package)"
[ -f "$BUILD/Module.symvers" ] || die "Module.symvers missing in $BUILD — kernel source tree is incomplete."
[ -f "$BUILD/.config" ]        || die ".config missing in $BUILD."

# 2. Already working? -------------------------------------------------------
if modinfo nft_reject_inet >/dev/null 2>&1; then
  log "nft_reject_inet is already available on this system."
  if ! lsmod | grep -q '^nft_reject'; then
    warn "Module present but not loaded. Loading it now..."
    modprobe nft_reject_inet || { need_root_hint; die "modprobe failed."; }
  fi
  log "Nothing to build. WARP TUN mode should work — see test-warp.sh."
  exit 0
fi

for t in gcc make modprobe depmod; do command -v "$t" >/dev/null || die "missing required tool: $t"; done

# 3. Obtain matching source -------------------------------------------------
mkdir -p "$WORK/src"
cp "$SCRIPT_DIR/src/Kbuild" "$WORK/src/Kbuild"
fetch_ok=1
log "Fetching nft_reject sources for v${KVER} from kernel.org stable..."
for f in nft_reject.c nft_reject_inet.c; do
  if ! curl -fsSL --max-time 30 "${STABLE_BASE}/${f}?h=v${KVER}" -o "$WORK/src/$f"; then
    fetch_ok=0; break
  fi
done
if [ "$fetch_ok" -ne 1 ]; then
  warn "Could not fetch v${KVER} sources (offline or tag missing). Falling back to bundled v5.15.148 source."
  cp "$SCRIPT_DIR/src/nft_reject.c" "$SCRIPT_DIR/src/nft_reject_inet.c" "$WORK/src/"
fi

# 4. Build ------------------------------------------------------------------
log "Building modules against $BUILD ..."
make -C "$BUILD" M="$WORK/src" modules

# 5. Verify vermagic matches the running kernel -----------------------------
# Compare against a known-loaded stock module (nf_tables) rather than guessing.
want="$(modinfo "/lib/modules/${KREL}/kernel/net/netfilter/nf_tables.ko" 2>/dev/null | awk -F': *' '/^vermagic/{print $2}')"
[ -n "$want" ] || want="${KREL} SMP preempt mod_unload modversions aarch64"
for m in nft_reject nft_reject_inet; do
  got="$(modinfo "$WORK/src/$m.ko" | awk -F': *' '/^vermagic/{print $2}')"
  [ "$got" = "$want" ] || die "vermagic mismatch for $m:
       built: '$got'
     kernel: '$want'
   Refusing to install a module the kernel would reject."
done
log "vermagic verified: $want"

# 6. Install ----------------------------------------------------------------
log "Installing modules into $DEST"
install -m 0644 "$WORK/src/nft_reject.ko" "$WORK/src/nft_reject_inet.ko" "$DEST/" \
  || { need_root_hint; die "cannot write to $DEST"; }
depmod -a || { need_root_hint; die "depmod failed"; }

# 7. Load + persist ---------------------------------------------------------
log "Loading nft_reject_inet"
modprobe nft_reject_inet || { need_root_hint; die "modprobe failed — are you root?"; }
echo "nft_reject_inet" > "$PERSIST_FILE" || warn "could not write $PERSIST_FILE (module won't auto-load on boot)"

# 8. Done -------------------------------------------------------------------
log "Loaded modules:"; lsmod | grep -E '^nft_reject|^nf_reject' || true
log "Success — the nftables reject expression is now available."
cat <<EOF

Next: switch WARP to full-tunnel mode and connect:
    warp-cli mode warp
    warp-cli connect
    warp-cli status            # -> Connected

Validate with:
    ./test-warp.sh
EOF
