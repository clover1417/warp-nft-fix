# warp-nft-fix — Cloudflare WARP full-tunnel mode on NVIDIA Jetson (L4T R36.x)

Make **Cloudflare WARP (`1.1.1.1`) connect in full-tunnel (TUN) mode** on NVIDIA
Jetson devices running **Jetson Linux / L4T R36.x** (kernel `5.15.x-tegra`,
e.g. JetPack 6.x on Orin Nano / Orin NX).

No kernel reflash. No boot risk. Two small kernel modules, fully reversible.

---

## The problem

On a stock Jetson R36.x kernel, `warp-cli connect` reports **`Success`** but the
status stays **`Disconnected (Manual)`** and never reaches `Connecting`:

```
$ warp-cli connect
Success
$ warp-cli status
Status update: Disconnected
Reason: Manual Disconnection
```

`warp-svc` logs reveal the real cause:

```
ERROR firewall::linux: Failed to start firewall with exit code: exit status: 1
nft: Could not process rule: No such file or directory
        ip protocol tcp reject with tcp reset
        reject
WARN  warp::warp_service: Unable to update firewall ... nft command failed with return code: 256
```

## Root cause

Cloudflare WARP installs an **nftables kill-switch firewall** (containing
`reject` rules) **before** it brings up the tunnel. The Jetson kernel is built
with the nftables *reject* expression **disabled**:

```
$ zcat /proc/config.gz | grep NFT_REJECT
# CONFIG_NFT_REJECT is not set
```

So the `reject` rule cannot load, the firewall is aborted, and `warp-svc`
silently reverts to Disconnected. (Proxy mode works because it does not install
the kill-switch firewall — see [Alternative](#alternative-proxy-mode).)

## The fix

Build **only the two missing modules** — `nft_reject` and `nft_reject_inet` —
out-of-tree against the kernel source tree and `Module.symvers` already present
at `/lib/modules/$(uname -r)/build`, so the result matches the running kernel's
ABI **exactly**. The kernel `Image` is never touched, so there is **no risk to
boot**, and uninstalling is just removing two files.

This works because Jetson R36.x ships the configured kernel source +
`Module.symvers`, does **not** enforce module signing
(`# CONFIG_MODULE_SIG_FORCE is not set`), and sets `EXTRAVERSION = -tegra`, so a
locally built module gets the exact `5.15.x-tegra` vermagic.

---

## Requirements

- NVIDIA Jetson on **L4T R36.x**, kernel `5.15.x-tegra`
- Kernel headers/source present: `/lib/modules/$(uname -r)/build`
  (package `nvidia-l4t-kernel-headers`; ships by default on most JetPack 6 images)
- Build tools: `gcc make bc` (preinstalled on JetPack), plus internet access to
  fetch the matching source (a copy of v5.15.148 is bundled as fallback)
- `cloudflare-warp` installed (`warp-cli`, `warp-svc`)

## Install

```bash
git clone https://github.com/<you>/warp-nft-fix.git
cd warp-nft-fix
sudo ./install.sh
```

`install.sh` will: verify the kernel tree → fetch the matching `nft_reject`
source for your exact kernel version → build the two modules → verify the
vermagic matches → install them under `/lib/modules/$(uname -r)/kernel/net/netfilter/`
→ `depmod` → load them → make them load on every boot via
`/etc/modules-load.d/warp-nft-reject.conf`.

## Use WARP in full-tunnel mode

```bash
warp-cli mode warp
warp-cli connect
warp-cli status        # -> Connected
```

To start automatically on every boot:

```bash
sudo systemctl enable warp-svc
```

> **Heads-up — the tray app may crash-loop and flash your screen.**
> On Jetson desktop images `warp-taskbar` (the 1.1.1.1 GUI tray app) can crash
> repeatedly (`status=5/TRAP`) under Wayland, popping a window open/closed every
> few seconds and making the desktop unusable. This is the **GUI indicator only**
> — it does **not** affect the tunnel. If it happens, mask it (the CLI keeps
> working fine):
> ```bash
> systemctl --user mask warp-taskbar.service
> systemctl --user stop warp-taskbar.service
> ```

## Validate

```bash
./test-warp.sh
```

Expected: `warp=on` when querying `https://www.cloudflare.com/cdn-cgi/trace`
through the tunnel.

## Uninstall / revert

```bash
sudo ./uninstall.sh
```

Removes the two modules and the boot-load file, rebuilds the module DB, and
switches WARP back to proxy mode. The system returns to its original state.

---

## Alternative: proxy mode (no kernel changes)

If you only need a **single application** (e.g. a browser or a script) to use
WARP, you don't need this fix at all. WARP **proxy mode** does not install the
kill-switch firewall and works on the stock kernel:

```bash
warp-cli mode proxy
warp-cli connect              # -> Connected
# SOCKS5 proxy on 127.0.0.1:40000
curl --proxy socks5://127.0.0.1:40000 https://www.cloudflare.com/cdn-cgi/trace
```

Point your app at `socks5://127.0.0.1:40000`. Use full-tunnel mode (this repo)
when you want the **whole device** routed through WARP automatically.

---

## How it was diagnosed

1. `warp-cli connect` returned `Success` but status stayed `Disconnected(Manual)`,
   never entering `Connecting`.
2. `journalctl -u warp-svc` showed the nftables firewall failing on `reject` rules
   with `nft: Could not process rule: No such file or directory`.
3. `zcat /proc/config.gz | grep NFT_REJECT` → `# CONFIG_NFT_REJECT is not set`,
   while `CONFIG_NF_REJECT_IPV4/6=m` were present — i.e. the low-level reject
   helpers existed but the nftables *expression* modules were never built.
4. Built `nft_reject` + `nft_reject_inet` against the on-disk kernel tree;
   vermagic and modversions matched, so they load into the running kernel.

## Notes & troubleshooting

- **Kernel updates:** an `apt` kernel upgrade replaces the modules directory.
  Re-run `sudo ./install.sh` after any kernel update.
- **Headers missing:** `sudo apt-get install nvidia-l4t-kernel-headers`.
- **vermagic mismatch:** `install.sh` refuses to install a mismatched module.
  Ensure the headers package matches the running kernel (`uname -r`).
- **Still Disconnected after install:** confirm the module is loaded
  (`lsmod | grep nft_reject`) and inspect `journalctl -u warp-svc -n 50` for any
  *other* missing nftables feature.
- **Screen flashing / can't interact after enabling TUN:** the `warp-taskbar`
  GUI app is crash-looping (see the heads-up above). Mask it with
  `systemctl --user mask warp-taskbar.service && systemctl --user stop warp-taskbar.service`.
  The tunnel is unaffected.
- **Tested working on:** Jetson Orin NX (R36.4.7, kernel `5.15.148-tegra`) —
  full-tunnel `warp=on`, tray app masked, auto-start on boot.

## License

GPL-2.0-only. `src/nft_reject.c` and `src/nft_reject_inet.c` are taken verbatim
from the Linux kernel (`net/netfilter/`, v5.15.148) and are GPL-2.0; the build
and install scripts are released under the same license. This project is not
affiliated with NVIDIA or Cloudflare.
