<div align="center">

<img src="assets/letter.svg" width="560" alt="A Jetson hands a letter stamped NO out of its Ethernet port to a small parcel in a tie">

# warp-nft-fix

</div>

Cloudflare WARP doesn't connect on a Jetson. `warp-cli connect` prints `Success`, but `warp-cli status` stays on `Disconnected` and gives `Manual Disconnection` as the reason. I never disconnected anything.

It turned out to be the kernel. WARP sets up a firewall before it opens the tunnel, and some of the rules use `reject`. NVIDIA builds the Jetson kernel without `reject`, so the firewall doesn't load and WARP stops there. You only find that out in the log.

This script builds the two missing kernel modules and installs them. It works on JetPack 6 and JetPack 7, and you don't have to flash anything.

```sh
sudo apt update
sudo apt install --no-install-recommends git dkms
git clone https://github.com/clover1417/warp-nft-fix.git
cd warp-nft-fix
sudo ./install.sh
```

Then [connect WARP](#connect-warp) again. To see first if your board has this problem, run [this check](#check-your-board).

![A firewall rule with reject fails on a Jetson kernel, the script runs, and the same rule works](docs/demo.gif)

*NVIDIA's JetPack 7.2 kernel in an emulator on my laptop, sped up. The same rule fails before the script and works after it.*

## What's missing

A firewall can `accept` a connection, `drop` it or `reject` it. With `drop` the other side gets no answer at all, so it keeps trying, and on Linux that goes on for about two minutes. With `reject` it gets an answer right away. More or less this one:

```text
   +----------------------------------------------+
   |                                    +------+  |
   |  From: port 443                    |  RST |  |
   |                                    +------+  |
   |  Dear packet,                                |
   |                                              |
   |  thank you for your interest in port 443.    |
   |  We received many strong packets today and   |
   |  have decided not to continue with yours.    |
   |                                              |
   |  Please do not retransmit.                   |
   |                                              |
   +----------------------------------------------+
```

A Jetson can only do the first two. NVIDIA's kernel settings have this line, on JetPack 6 and on JetPack 7:

```text
# CONFIG_NFT_REJECT is not set
```

So this is what ends up in `journalctl -u warp-svc`:

```text
ERROR firewall::linux: Failed to start firewall with exit code: exit status: 1
nft: Could not process rule: No such file or directory
        ip protocol tcp reject with tcp reset
        reject
```

The missing part is `nft_reject` and `nft_reject_inet`. They're normal Linux modules, about six kilobytes of source together, and this repository has a copy for each kernel. NVIDIA's kernel itself stays the way it is.

## Check your board

```sh
echo 'table inet test { chain test { reject; }; }' | sudo nft -c -f - && echo works
```

This checks a rule with `reject` without adding it.

If you get `Could not process rule: No such file or directory`, this repository is for you. If you get `works`, your kernel already has `reject` and WARP fails for some other reason. Look in `journalctl -u warp-svc -n 50`.

## What the installer does

It picks the source for your kernel, builds the modules in a temporary folder and installs them only if the build worked. After that they load on every boot. If something is missing, it stops before it changes anything and prints the command you need. If apt has already installed a newer kernel and you're still running the old one, it asks you to reboot first.

The `apt install` line skips the recommended packages because `dkms` also pulls in headers for Ubuntu's own kernel, and a Jetson doesn't use that one.

If you installed the first version in June, run `git pull` and then `sudo ./install.sh`. It removes the old files.

## Connect WARP

If WARP isn't installed or registered yet, start with [Cloudflare's guide](https://developers.cloudflare.com/warp-client/get-started/linux/). Then:

```sh
warp-cli mode warp
warp-cli connect
warp-cli status
```

It should say `Connected` now. `./test-warp.sh` then asks Cloudflare whether your traffic really comes through WARP. The line you want is `warp=on`.

To start WARP at every boot:

```sh
sudo systemctl enable warp-svc
```

### If the screen starts flashing

After this a small window kept opening and closing on my Jetson, every few seconds, and I couldn't click on anything. It's `warp-taskbar`, the tray icon. It crashes on Wayland, gets restarted and crashes again. The tunnel works without it, so I turned it off:

```sh
systemctl --user mask warp-taskbar.service
systemctl --user stop warp-taskbar.service
```

## Kernel updates

With the first version you had to run the script again after every kernel update. Now DKMS does it. When apt installs a new Jetson kernel, the modules are built for it in the same update, and they're there after the reboot.

This needs NVIDIA's kernel headers, which JetPack normally installs. If they're missing, `install.sh` tells you how to get the right version.

## If you only need WARP for one program

Then you don't need this. In proxy mode WARP doesn't set up that firewall, so it works on the kernel you already have:

```sh
warp-cli mode proxy
warp-cli connect
curl --proxy socks5://127.0.0.1:40000 https://www.cloudflare.com/cdn-cgi/trace
```

Point your browser or script at `socks5://127.0.0.1:40000`. You only need the modules if the whole board should go through WARP.

## Limits

- It only supports Linux 5.15 (JetPack 6) and Linux 6.8 (JetPack 7). On any other kernel the installer stops and changes nothing.
- It only adds `reject`. JetPack 6 doesn't have `masquerade` either, for example. From what I can see in the WARP client, that one is only used when the board routes traffic for other machines, and I haven't tried it. If WARP fails on something else that's missing, please [open an issue](https://github.com/clover1417/warp-nft-fix/issues) with the line from the log.
- The kernel log will say that an unsigned module from outside the kernel was loaded. That's normal, these two aren't signed by NVIDIA.

## Tested on

| Jetson Linux | Kernel | How |
| --- | --- | --- |
| 36.4.7 (JetPack 6) | `5.15.148-tegra` | On my Orin NX in June 2026, with the first version. WARP connected, `warp=on`, and it came back after a reboot |
| 36.4.7 to 36.5.2 (JetPack 6) | `5.15.148-tegra` to `5.15.199-tegra` | In an emulator, December 2026. Install, reboot, kernel update, uninstall |
| 39.2.0 to 39.2.2 (JetPack 7.2) | `6.8.12-1021-tegra` to `6.8.12-1029-tegra` | In an emulator, December 2026. The same steps |
| 36.5.0, 38.4.0 | `5.15.185-tegra`, `6.8.12-tegra` | It builds. I haven't loaded it |

The emulator runs NVIDIA's kernel and packages. I load rules like the ones WARP uses and check that connections get refused, TCP and UDP, over IPv4 and IPv6. WARP itself isn't part of that test. I haven't run the new version on a real board yet, and I haven't seen WARP connect on JetPack 7. If you try it, please [tell me how it went](https://github.com/clover1417/warp-nft-fix/issues).

## Uninstall

```sh
sudo ./uninstall.sh
```

This removes the modules for every kernel, the DKMS entry and the file that loads them at boot, and also what the first version installed. WARP goes back to proxy mode. If a firewall is still using the modules, they stay in memory until the next reboot.

## Changing something

`src/5.15` has the two files from Linux 5.15, unchanged. `src/6.8` has the ones from Linux 6.8.12 with one small change. NVIDIA took a newer version of one function into JetPack 7.2 and kept the version number, so `src/Kbuild` looks at your headers to see which one you have. When you change something in `src`, raise `PACKAGE_VERSION` in `dkms.conf` too.

`docs/demo.sh` records the GIF. The commands are at the top of the file.

## License

[GPL-2.0-only](LICENSE), because the source comes from the Linux kernel. This isn't made by NVIDIA or Cloudflare.
