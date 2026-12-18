# Etisalat Sercomm S3 (AC2100) — OpenWrt 25.12.6 Complete Firmware, Control Center UI & Zero-to-Pro Guide

Complete, clean, **from-zero (`0`)** package for turning the **Sercomm S3 / Etisalat S3 AC2100** (`MediaTek MT7621AT`) into a high-feature OpenWrt 25.12.6 router with:

- **Argon Modern Dark UI + Sercomm S3 Control Center** (`Status → Overview`)
- **PassWall2 + Xray Core** (with `dnsmasq-full`, `kmod-nft-tproxy`, `kmod-nft-socket`, `geoview`, `geoip`, `geosite`, 1-click **Stop/Start PassWall2 & Xray** button — **clean default config, zero personal V2Ray nodes included**)
- **Tailscale VPN** (Remote Router UI, Subnet Router `192.168.1.0/24`, Exit Node, Remote NAS)
- **USB Storage, Samba4 NAS & MiniDLNA** (`\\192.168.1.1\USB`, existing NAS credentials preserved) with a dedicated `Services → NAS & Media` page. MiniDLNA shares USB media with TVs and apps that support DLNA; VLC can also play directly from the SMB share without router-side transcoding. Supported filesystems depend on installed kernel drivers; see limitations below.
- **Plug-and-Play USB Network Adapters & Phone Tethering** (`rtl8152`, `asix`, `ax88179`, Android `RNDIS`/`NCM`, iPhone `ipheth`, `QMI`/`MBIM` auto-bound to `usbwan`)
- **Wired AP Mode** and multi-core performance tuning: `irqbalance`, RPS packet steering, TCP BBR, ZRAM (if present), optional lower-priority USB swap, AdBlock Fast, SQM CAKE QoS, Aria2, File Manager, Web Terminal (`ttyd`), and live CPU/temperature/RAM gauges. Flow offloading stays disabled with PassWall2 to avoid MT7621 PPE conflicts.
- **Travelmate is intentionally removed** by the installer to reclaim storage; wireless repeater mode is therefore disabled. CPU overclocking is not applied: the stock MT7621 kernel does not expose a safe runtime clock control, and direct PLL writes risk a router lockup.

---

## Hardware & Router Views

<p align="center">
  <img src="assets/router/front.png" alt="Sercomm S3 Front" width="380"/>
  &nbsp;&nbsp;
  <img src="assets/router/rear.png" alt="Sercomm S3 Rear Ports" width="380"/>
</p>

### Sercomm S3 Specifications (OpenWrt `ramips/mt7621`)

| Component | Specification |
|---|---|
| **Model / Brand** | Sercomm S3 (Etisalat S3) AC2100 Dual-Band |
| **Target / Architecture** | `ramips/mt7621` • `mipsel_24kc` |
| **SoC / CPU** | MediaTek `MT7621AT` • 880 MHz Dual-Core (4 Threads) |
| **RAM / Flash** | 256 MiB DDR3 RAM • 128 MiB NAND Flash (`MXIC MX30LF1G18AC`) |
| **2.4 GHz Wi-Fi (`radio0`)** | MediaTek `MT7603EN` (802.11 b/g/n) — tuned for **maximum range** (`HT20`, `22 dBm`, `US`) |
| **5 GHz Wi-Fi (`radio1`)** | MediaTek `MT7615N` (802.11 a/n/ac) — tuned for **maximum speed** (`VHT80`, Ch 36, `23 dBm`, `US`) |
| **Ports** | 5× Gigabit Ethernet (1× Red WAN + 4× Yellow LAN1–4), 1× **USB 3.0** |
| **Serial UART** | Yes — `57600 8N1` (JTAG not populated) |
| **Bootloader / Slots** | U-Boot 1.1.3 dual-slot (`Sercomm0` = OpenWrt Slot 0, `Sercomm1` = Stock OEM Slot 1) |

<details>
<summary>Flash Partition Layout (`mtd0`–`mtd10`) & Device Factory Data (`mtd2`)</summary>

```text
dev:    size     erasesize  name
mtd0:   00100000 00020000   "u-boot"
mtd1:   00100000 00020000   "dynamic partition map"
mtd2:   00100000 00020000   "Factory"
mtd3:   00100000 00020000   "Boot Flag"
mtd4:   00600000 00020000   "kernel"        (Slot 0)
mtd5:   00600000 00020000   "Kernel 2"      (Slot 1)
mtd6:   02000000 00020000   "File System 1" (Slot 0)
mtd7:   02000000 00020000   "File System 2" (Slot 1)
mtd8:   01400000 00020000   "Configuration/log"
mtd9:   01b80000 00020000   "application tmp buffer (Ftool)"
mtd10:  04f80000 00020000   "ubi"
```

`mtd2` offsets: `0x21000` MAC Address • `0x21010` Serial Number / SuperUser Password • `0x21070` WPS PIN • `0x210E0` Stock `admin` Password.

</details>

---

## Live UI Screenshots

### Control Center UI preview
![Sercomm S3 Control Center UI preview](docs/screenshots/dashboard-ui-preview.png)

This is a cropped UI preview; old service-status cards are omitted and Wi-Fi details are hidden.

### PassWall2 UI
![PassWall2 settings with the configured node name concealed](docs/screenshots/passwall2-ui.png)

PassWall2/Xray was running when this screenshot was captured. The selected node name is concealed.

### NAS & Media page with VLC option
![NAS and media page with the SMB/VLC option](docs/screenshots/nas-media-vlc-ui.png)

The personal volume label and LAN address are concealed in this screenshot.

### USB storage shared with Windows
![Full, uncropped Windows view of the mapped USB share](docs/screenshots/usb-share-file-explorer.png)

This is the full, unmodified and uncropped File Explorer screenshot. VLC was able to open and parse a media file from the mapped share; full playback was not verified in this test.

### MiniDLNA library status
![MiniDLNA media-library status page](docs/screenshots/minidlna-library-status.png)

Captured while the live media scan was running. The counts change as scanning proceeds; at capture, MiniDLNA showed audio and image files but no indexed videos.

### Web Terminal
![Web Terminal with security notice concealed](docs/screenshots/web-terminal-redacted.png)

The security notice is concealed in this screenshot.

### AdBlock Fast status
![AdBlock Fast failure status with security notice concealed](docs/screenshots/adblock-status-redacted.png)

This screenshot records a failure state: AdBlock Fast had failed to start at capture time. The security notice is concealed.

---

## Login Setup & Security

> Set unique, strong root, Wi-Fi, and NAS credentials before exposing the router to any untrusted network. Do not enable Tailscale remote access until LuCI authentication is secured.

| Service / Stage | Address / Name | Username | Default Password / Key |
|---|---|---|---|
| **1. Stock Router (Before Unlock)** | `http://192.168.1.1` | `admin` | Printed on your router bottom sticker |
| **2. Unlock Config File** | `stock-unlock/Sercomm_s3_config.cfg` | — | Follow the authorized device-specific stock unlock procedure |
| **3. Stock After Unlock (Web UI & SSH)** | `http://192.168.1.1` / `ssh SuperUser@192.168.1.1` | Device-specific stock accounts | Use the password set on your own router; change any shared/default credentials |
| **4. OpenWrt LuCI Web UI** | `http://192.168.1.1` | `root` | Set a unique password before network access |
| **5. OpenWrt SSH / Web Terminal** | `ssh root@192.168.1.1` (`:22` / `:7681`) | `root` | Same as the configured LuCI root password |
| **6. OpenWrt Wi-Fi (2.4 GHz & 5 GHz)** | Configured wireless networks | — | Use a unique private passphrase; do not publish it |
| **7. Samba4 NAS File Share** | `\\192.168.1.1\USB` (Windows) / `smb://192.168.1.1/USB` | Configured NAS account | Set a unique password in **Services → NAS Password** |
| **8. DLNA / VLC media** | DLNA library in a compatible TV/app, or SMB `\\192.168.1.1\USB` | DLNA client / NAS user | MiniDLNA serves indexed USB files; VLC can open the Samba path using your configured NAS credentials |

---

## Included Files & Checksums

| File | Size | SHA-256 | Purpose |
|---|---|---|---|
| [`firmware/openwrt_25_12_6_etisalat_s3_wifi_factory.img`](firmware/openwrt_25_12_6_etisalat_s3_wifi_factory.img) | 7.97 MiB | `7069a1859e8bba7bf1b0bad913dd2e547b67990deb43f7b8c747915f1fb1cf50` | **Step 4:** Clean OpenWrt 25.12.6 **Factory** image with Wi-Fi pre-enabled; change its passphrase during setup |
| [`firmware/openwrt-ramips-mt7621-etisalat_s3-squashfs-factory.img`](firmware/openwrt-ramips-mt7621-etisalat_s3-squashfs-factory.img) | 8.31 MiB | `81c0a00e3a44676bc0e932bd8d629fb23ff86749b203adc18ce07c03fdaacfc3` | Official vanilla OpenWrt factory image (Wi-Fi off by default — requires Ethernet LAN cable on first boot) |
| [`firmware/openwrt_25_12_6_etisalat_s3_v2_sysupgrade.bin`](firmware/openwrt_25_12_6_etisalat_s3_v2_sysupgrade.bin) | 33.29 MiB | `3b307fec6f5cf198a5ef9daf67318e36291168a251cdb797381be639ee7d9ae` | **Step 5:** All-in-One **Sysupgrade** image (Argon, PassWall2 + Xray, Tailscale, Samba4, MiniDLNA, SQM, AdBlock, Aria2, FileManager, ZRAM, exFAT/NTFS3/ext4 — **zero personal V2Ray nodes**). The Step 6 installer enables MiniDLNA and removes the experimental browser player page. |
| [`stock-unlock/Sercomm_s3_config.cfg`](stock-unlock/Sercomm_s3_config.cfg) | ~1 KB | — | Stock config unlock file (enables `SuperUser` SSH; use only with an authorized device and keep unlock credentials private) |
| [`stock-unlock/cfgtool.py`](stock-unlock/cfgtool.py) | 3.1 KB | — | Optional unpacker/repacker to modify your own stock `.cfg` backup |
| [`scripts/install_s3_control_center.sh`](scripts/install_s3_control_center.sh) | 74 KB | — | **Step 6:** Installs Control Center UI, CPU/Temp/RAM meter, USB auto-mount/tether hotplugs, BBR/IRQ boost, and NAS setup |
| [`docs/Sercomm_S3_OpenWrt_Guide.pdf`](docs/Sercomm_S3_OpenWrt_Guide.pdf) | 2 pages | — | Printable quick-reference PDF manual |

---

## Step-by-Step Installation From Zero (`0 → Pro`)

> **Recommendation:** Use an RJ45 Ethernet cable connected to **LAN1–LAN4** during Steps 1–4. Flashing `mtdblock3` or factory firmware over Wi-Fi risks bricking if the connection drops mid-write.

### Step 1 — Back Up Your Stock Config & Unlock `SuperUser` SSH
1. Connect your PC to the stock router (`http://192.168.1.1`) and log in as `admin` (password on bottom sticker).
2. Save a backup first under **Settings → Configuration → Save to Computer**.
3. On the same page, upload **`stock-unlock/Sercomm_s3_config.cfg`** and follow the authorized device-specific unlock procedure. Keep all unlock credentials private.
4. Wait ~1–2 minutes for the router to apply and reboot.

### Step 2 — (Recommended) Back Up All MTD Partitions (`mtd0`–`mtd10`)
1. Start a TFTP server on your PC (e.g. **Tftpd64**) and set PC IP to `192.168.1.2`.
2. Connect via SSH:
   ```sh
   ssh SuperUser@192.168.1.1
   ```
   Password: Use the authorized stock-device password and keep it private.
3. Enter BusyBox shell and dump all flash partitions:
   ```sh
   sh
   cd /tmp
   for i in 0 1 2 3 4 5 6 7 8 9 10; do
     nanddump -f mtd$i /dev/mtd$i
     tftp -l mtd$i -p 192.168.1.2
     md5sum mtd$i >> mtd.md5
     rm mtd$i
   done
   tftp -l mtd.md5 -p 192.168.1.2
   ```

### Step 3 — Flip Boot Flag to `Sercomm1`
In the same `SuperUser` `sh` session on `192.168.1.1`, run:
```sh
printf 1 | dd bs=1 seek=7 count=1 of=/dev/mtdblock3
reboot
```

### Step 4 — Flash OpenWrt Factory Image
1. After reboot, log back into `http://192.168.1.1` using the authorized stock-device account and its private password.
2. Go to firmware upgrade and upload **`firmware/openwrt_25_12_6_etisalat_s3_wifi_factory.img`** *(rename to remove extra dots if the stock uploader complains, e.g. `s3_wifi_factory.img`)*.
3. Wait **3–5 minutes** without powering off. OpenWrt boots into Slot 0 (`Boot Flag : Sercomm0`) and keeps your OEM firmware safe in Slot 1!
4. Connect using your configured Wi-Fi passphrase or Ethernet, then open `http://192.168.1.1` and set a strong root password before proceeding.

### Step 5 — Upgrade to the All-in-One OpenWrt 25.12.6 Sysupgrade
1. In LuCI, go to **System → Backup / Flash Firmware → Flash image…**.
2. Upload **`firmware/openwrt_25_12_6_etisalat_s3_v2_sysupgrade.bin`**.
   - Check **"Keep settings"** only if upgrading from this same series, or uncheck for a clean flash.
3. Wait 2–3 minutes until the configured Wi-Fi network becomes available.
4. Set your root password immediately under **System → Administration**.

### Step 6 — Install Sercomm S3 Control Center, USB Auto-Plug & Speed Boost
Copy `scripts/` and `assets/` to your router and run the setup script once over SSH (make sure WAN/Internet is connected to auto-install `irqbalance`, `kmod-tcp-bbr`, and USB-net drivers):

```powershell
# From PowerShell inside this repo folder:
scp -O -r scripts assets root@192.168.1.1:/tmp/
ssh root@192.168.1.1 "S3_PRESERVE_SETTINGS=1 sh /tmp/scripts/install_s3_control_center.sh"
```

For a clean first-time setup, omit `S3_PRESERVE_SETTINGS=1`. On an already configured router, keep it to preserve the existing Wi-Fi credentials, Samba users/passwords, firewall, and PassWall2 settings. Set unique credentials; do not reuse or publish defaults.

After it finishes:
- Hard-refresh `http://192.168.1.1` (`Ctrl+F5`) to see the **Sercomm S3 Control Center**.
- **USB NAS (`\\192.168.1.1\USB`)** is available after you configure a unique Samba account under **Services → NAS Password**.

---

## Using Key Features

### 1. USB Storage & Windows/Mac NAS (`\\192.168.1.1\USB`)
- Plug in USB storage formatted as **exFAT, NTFS3, FAT/VFAT, ext2/3/4, HFS+, or ISO9660** (subject to installed kernel drivers). The installer also attempts to add UDF support when feeds are reachable. Partitioned drives and supported whole-disk filesystems are mounted under `/mnt/<dev>` with read/write attempts and safe read-only fallback where applicable. Encrypted, LVM, RAID, and unknown filesystems are not automatically unlocked or reformatted.
- The main cross-platform drive automatically shares as **`\\192.168.1.1\USB`** (showing real GB/TB capacity, not internal flash!), and every extra drive/partition gets its own unique Samba share name automatically.
- **Live Samba URL Links in UI:** Every plugged-in drive card and the **NAS & Media** card in **Status → Overview** update automatically every 5 seconds with clickable **`smb://`** links, Windows **`\\192.168.1.1\<share>`** paths, 1-click **Copy** buttons, and a **Refresh USB** button.
- Unplugging a drive automatically unmounts stale paths and removes empty `/mnt/` folders, while preserving your custom NAS password/users (`/etc/s3_nas.conf`).
- **Windows:** Open **File Explorer** (not browser!) and paste `\\192.168.1.1\USB` (**backslashes**, not `//`), then authenticate with your configured Samba account.
- **macOS / iOS / Android:** Connect to `smb://192.168.1.1/USB` using your configured Samba account, or browse files in LuCI via **System → File Manager**.
- **DLNA library:** MiniDLNA shares the configured USB media directory with DLNA-compatible TVs and apps on the LAN. Select the router's **Sercomm S3 Media** library in the client. The web page at `http://192.168.1.1:8200/` is a server/status page, not a Netflix-style video browser or player.
- **VLC / SMB playback:** In **Services → NAS & Media**, use **Open SMB in VLC** if your browser offers the VLC protocol handler. Otherwise open VLC → **Media → Open Network Stream** and enter `smb://192.168.1.1/USB`, then authenticate using your configured NAS username/password. Over Tailscale use the displayed Tailscale IP. Large video files play directly through SMB; the router does not transcode.
- **Netflix-style UI limitation:** This router is a 256 MiB MIPS device. It can index and serve files, but a full web catalog/player with transcoding like Jellyfin/Plex is not a realistic fit. Use a DLNA-capable TV/app for a library-style experience, or run a media server on a more powerful computer and keep the router as USB/Samba storage.
- **Optional USB swap:** ZRAM is preferred (priority 100). The installer enables an existing USB swap partition at lower priority; otherwise it creates at most one 512 MiB swapfile on writable ext4 with at least 640 MiB free, only if the kernel supports it. It does not repartition or format drives. Eject USB storage cleanly; removable swap may be in use.
- All OpenWrt packages live on internal NAND flash (`~10.5 MiB` free) — unplugging the USB drive never affects router operation.

### 2. USB Network Adapters & Phone Tethering (`usbwan`)
- Plug in a USB Ethernet dongle (`RTL8152`, `ASIX AX88179`) or enable USB Tethering on Android (`RNDIS`/`NCM`) or iPhone (`ipheth`) — it automatically attaches to `network.usbwan` DHCP inside the `wan` firewall zone.

### 3. PassWall2 + Xray (Add Your Own Node)
- **Clean Repo Guarantee:** No personal V2Ray/VLESS/Trojan configs are included.
- Open **Services → PassWall2**, add your node or subscription link, select it as Main Node, and start it.
- Click **Stop PassWall2 & Xray** anytime directly on **Status → Overview** or **Status → PassWall2**.
- **Stability defaults applied by the setup script:** Remote DNS over HTTPS (`DoH`: `https://1.1.1.1/dns-query,1.1.1.1`, `UseIPv4`), `tcp_proxy_way='redirect'`, `start_delay='20'`, and `fw4` flow offloading disabled (`0`) to avoid MT7621 hardware NAT conflicts and Xray `closed pipe` DNS errors.
- *Note:* With PassWall2 `accept_icmp='0'`, `ping 1.1.1.1` may show 100% loss even when browsing works normally — test with `https://` or `nslookup`.
- *Performance note:* Direct hardware-offloaded WAN (with PassWall2 stopped and offloading enabled) reaches ~40+ Mbps; software TLS inside Xray on the 880 MHz MIPS MT7621AT CPU (no AES-NI hardware crypto) typically tops out around ~12–20 Mbps.

### 4. Wired AP Mode
- Plug the modem cable into the **red WAN port** and configure the normal OpenWrt LAN/Wi-Fi settings as needed.
- Travelmate is removed to free storage, so the wireless repeater controls are intentionally disabled by this installer. Reinstall Travelmate and restore its configuration to use that feature.

### 5. Tailscale Remote Access
- Open **Services → Tailscale** (or run `tailscale up --advertise-routes=192.168.1.0/24` in **Services → Terminal**) and authorize the router. Then open LuCI at `http://100.x.y.z`, NAS at `\\100.x.y.z\USB`, or **Services → NAS & Media** for remote share links. Remote access requires a logged-in router and appropriate tailnet ACLs.

### CPU Clock
- The installer does not overclock the MT7621AT. Standard OpenWrt on this device has no supported runtime CPU-frequency control, and writing PLL registers can hang the SoC or damage stability. The Control Center reports CPU load and temperature instead.

---

## Return to Stock OEM Firmware

Stock OEM firmware remains untouched in Slot 1 (`Sercomm1`). To revert:
```sh
ssh root@192.168.1.1
printf 1 | dd bs=1 seek=7 count=1 of=/dev/mtdblock3
reboot
```
The router boots OEM Slot 1 and automatically restores Slot 0.

---

## Credits
- Official OpenWrt Etisalat / Sercomm S3 support (`ramips/mt7621` — [OpenWrt Forum Thread](https://forum.openwrt.org/t/openwrt-for-sercomm-model-s3/147649))
- Bootflag unlock community config (`Sercomm_s3_config.cfg`) & `cfgtool.py` (MIT, r3d5ky)
- Custom Argon Control Center, live SVG LED/Port overlays, CPU/Temp/RAM meter, async Wi-Fi Extender UI, NAS Password UI, USB Storage/Net hotplugs, and performance tuning built for OpenWrt 25.12.6.
