#!/bin/sh
# Sercomm S3 AC2100 (OpenWrt 25.12.6) - Clean Setup Script
# Installs: S3 Control Center UI, USB Auto-Mount & USB-Net Tethering, Samba4,
#           Multi-core IRQ/RPS/BBR tuning, Wi-Fi tuning, and clean PassWall2 defaults.
set -e
export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
PRESERVE_SETTINGS="${S3_PRESERVE_SETTINGS:-0}"
WIFI_CONFIG_CHANGED=0

if [ "$PRESERVE_SETTINGS" != "1" ]; then
echo "[1/6] Configuring Wi-Fi (2.4G Max Range + 5G Max Speed, US regdomain)..."
uci set wireless.radio0.country='US'
uci set wireless.radio0.channel='1'
uci set wireless.radio0.htmode='HT20'
uci set wireless.radio0.txpower='22'
uci set wireless.radio0.legacy_rates='1'
uci set wireless.radio0.disabled='0'
uci set wireless.default_radio0.ssid='ETI1571D0'
uci set wireless.default_radio0.encryption='psk2'
uci set wireless.default_radio0.key='123456789'
uci set wireless.default_radio0.disassoc_low_ack='0'

uci set wireless.radio1.country='US'
uci set wireless.radio1.channel='36'
uci set wireless.radio1.htmode='VHT80'
uci set wireless.radio1.txpower='23'
uci set wireless.radio1.short_gi='1'
uci set wireless.radio1.disabled='0'
uci set wireless.default_radio1.ssid='ETI1571D0_5G'
uci set wireless.default_radio1.encryption='psk2'
uci set wireless.default_radio1.key='123456789'
uci set wireless.default_radio1.wmm='1'
uci commit wireless
else
	echo "[1/6] Preserving existing Wi-Fi settings..."
fi
/etc/init.d/usteer stop >/dev/null 2>&1 || true
/etc/init.d/usteer disable >/dev/null 2>&1 || true

echo "[2/6] Installing NAS/media, swap tools, performance & USB network packages..."
if apk update; then
	if ! apk add --no-cache irqbalance kmod-tcp-bbr samba4-server \
		luci-app-filemanager luci-app-minidlna minidlna swap-utils \
		kmod-usb-net-rndis kmod-usb-net-cdc-ether kmod-usb-net-cdc-ncm \
		kmod-usb-net-qmi-wwan kmod-usb-net-cdc-mbim \
		kmod-usb-net-rtl8152 kmod-usb-net-asix kmod-usb-net-asix-ax88179 kmod-usb-net-ipheth \
		kmod-fs-udf; then
		echo "[WARN] Some optional packages could not be installed; check Internet/feed availability." >&2
	fi
else
	echo "[WARN] Package index update failed; continuing with packages already installed." >&2
fi

if [ -x /etc/init.d/minidlna ]; then
	if uci -q show minidlna.config >/dev/null 2>&1; then
		uci -q set minidlna.config.enabled='1'
		uci -q commit minidlna
	fi
	/etc/init.d/minidlna enable
	/etc/init.d/minidlna restart
fi

if [ -x /etc/init.d/travelmate ]; then
	/etc/init.d/travelmate stop >/dev/null 2>&1 || true
	/etc/init.d/travelmate disable >/dev/null 2>&1 || true
fi
if apk info -e luci-app-travelmate >/dev/null 2>&1; then
	if ! apk del luci-app-travelmate travelmate; then
		echo "[WARN] Travelmate and its LuCI app could not be removed; check package dependencies." >&2
	fi
elif apk info -e travelmate >/dev/null 2>&1; then
	if ! apk del travelmate; then
		echo "[WARN] Travelmate could not be removed; check package dependencies." >&2
	fi
fi
uci -q set travelmate.global.trm_enabled='0' 2>/dev/null || true
uci -q commit travelmate 2>/dev/null || true
if uci -q show wireless.trm_sta >/dev/null 2>&1; then
	uci -q delete wireless.trm_sta
	uci commit wireless
	WIFI_CONFIG_CHANGED=1
fi

echo "[3/6] Setting default NAS user (username: user / password: user)..."
if [ "$PRESERVE_SETTINGS" != "1" ]; then
	if ! grep -q '^user:' /etc/passwd 2>/dev/null; then
		echo 'user:x:1000:1000:NAS:/tmp:/bin/false' >> /etc/passwd
	fi
	if command -v smbpasswd >/dev/null 2>&1; then
		printf 'user\nuser\n' | smbpasswd -a -s user >/dev/null 2>&1 || true
	fi
else
	echo "[3/6] Preserving existing Samba users and passwords..."
fi
uci set samba4.@samba[0].name='SercommS3'
uci set samba4.@samba[0].description='Sercomm S3 NAS'
uci set samba4.@samba[0].enable_extra_tuning='1'
uci set samba4.@samba[0].macos='1'
uci commit samba4

echo "[4/6] Writing USB Storage & USB Network Hotplug Auto-Add scripts..."
cat << 'EOF_SWAP' > /usr/sbin/s3-usb-swap
#!/bin/sh
export PATH="/usr/sbin:/usr/bin:/sbin:/bin"

case "$1" in
	stop)
		awk 'NR > 1 && ($1 ~ /^\/dev\/(sd[a-z]|mmcblk[0-9]|nvme[0-9]n[0-9])/ || $1 ~ /^\/mnt\/(sd[a-z]|mmcblk|nvme)/) { print $1 }' /proc/swaps 2>/dev/null |
		while IFS= read -r swapdev; do
			[ -n "$swapdev" ] || continue
			swapoff "$swapdev" || logger -t s3-usb-swap "Could not disable $swapdev before USB removal"
		done
		;;
	start)
		[ -x /usr/sbin/swapon ] || exit 0
		block info 2>/dev/null | while IFS= read -r line; do
			case "$line" in
				*'TYPE="swap"'*)
					swapdev="${line%%:*}"
					case "$swapdev" in /dev/sd*|/dev/mmcblk*|/dev/nvme*) ;; *) continue ;; esac
					awk -v d="$swapdev" 'NR > 1 && $1 == d { found=1 } END { exit found ? 0 : 1 }' /proc/swaps && continue
					swapon -p 10 "$swapdev" || logger -t s3-usb-swap "Could not enable existing USB swap partition $swapdev"
					;;
			esac
		done

		# Use at most one 512 MiB swapfile, and only on writable ext4 with ample free space.
		awk 'NR > 1 && ($1 ~ /^\/dev\/(sd[a-z]|mmcblk[0-9]|nvme[0-9]n[0-9])/ || $1 ~ /^\/mnt\/(sd[a-z]|mmcblk|nvme)/) { found=1 } END { exit found ? 0 : 1 }' /proc/swaps && exit 0
		for mp in /mnt/sd* /mnt/mmcblk* /mnt/nvme*; do
			[ -d "$mp" ] || continue
			fstype="$(awk -v m="$mp" '$2 == m { print $3; exit }' /proc/mounts)"
			[ "$fstype" = "ext4" ] || continue
			avail_kb="$(df -Pk "$mp" 2>/dev/null | awk 'END { print $4 + 0 }')"
			[ "${avail_kb:-0}" -ge 640000 ] || continue
			swapfile="$mp/.s3-swapfile"
			if [ ! -e "$swapfile" ]; then
				if ! dd if=/dev/zero of="$swapfile" bs=1M count=512 2>/dev/null; then
					rm -f "$swapfile"
					logger -t s3-usb-swap "Could not allocate swapfile on $mp"
					continue
				fi
			elif [ "$(wc -c < "$swapfile" 2>/dev/null)" -ne 536870912 ]; then
				logger -t s3-usb-swap "Skipping existing $swapfile because its size is not 512 MiB"
				continue
			fi
			chmod 600 "$swapfile" || continue
			if mkswap "$swapfile" >/dev/null 2>&1 && swapon -p 10 "$swapfile"; then
				logger -t s3-usb-swap "Enabled 512 MiB USB swap on $swapfile (priority 10; ZRAM remains preferred)"
				exit 0
			fi
			logger -t s3-usb-swap "This kernel/filesystem does not support a swapfile on $mp"
		done
		;;
	*)
		echo "Usage: $0 start|stop" >&2
		exit 2
		;;
esac
EOF_SWAP
chmod 755 /usr/sbin/s3-usb-swap

cat << 'EOF_USB' > /usr/sbin/s3-usb-sync
#!/bin/sh
export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
LOCK="/var/run/s3_usb_sync.lock"
STATE_CONF="/etc/s3_nas.conf"
SHARES_FILE="/tmp/s3_usb_shares"
SIG_FILE="/tmp/s3_usb_shares.sig"
mkdir -p /mnt /var/run

exec 9>"$LOCK"
flock -w 8 9 || exit 0

rm -f /tmp/s3_blk_cache

# 1. Load preserved NAS auth settings (default: user / password required)
GUEST_OK="no"
NAS_USERS=""
if [ -r "$STATE_CONF" ]; then
	. "$STATE_CONF" 2>/dev/null || true
fi
if [ -z "$NAS_USERS" ]; then
	NAS_USERS="$(uci -q get samba4.@sambashare[0].users || echo '')"
fi
if [ -z "$NAS_USERS" ] && [ -r /etc/samba/smbpasswd ]; then
	NAS_USERS="$(cut -d: -f1 /etc/samba/smbpasswd 2>/dev/null | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
fi
[ -z "$NAS_USERS" ] && [ "$GUEST_OK" != "yes" ] && NAS_USERS="user"

# 2. Cleanup stale/unplugged mounts under /mnt/*
awk '$1 ~ /^\/dev\/(sd|mmcblk|nvme)/ && $2 ~ /^\/mnt\// {print $1"|"$2}' /proc/mounts | while IFS='|' read -r mdev mmp; do
	if [ ! -b "$mdev" ]; then
		umount -l "$mmp" >/dev/null 2>&1 || true
		rmdir "$mmp" >/dev/null 2>&1 || true
	fi
done
for d in /mnt/sd* /mnt/mmcblk* /mnt/nvme*; do
	[ -d "$d" ] || continue
	awk -v mp="$d" '$2==mp{found=1} END{exit found?0:1}' /proc/mounts && continue
	rmdir "$d" >/dev/null 2>&1 || true
done

# 3. Helper: mount a block device regardless of filesystem (with rw -> force -> ro fallback)
mount_any_fs() {
	_dev="$1"
	_mp="$2"
	_fstype="$3"
	mkdir -p "$_mp"
	case "$_fstype" in
		swap|LVM2_member|crypto_LUKS)
			rmdir "$_mp" >/dev/null 2>&1 || true
			return 1
			;;
		exfat)
			mount -t exfat -o rw,iocharset=utf8,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t exfat -o rw,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t exfat -o ro,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		vfat|fat|msdos)
			mount -t vfat -o rw,utf8,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t vfat -o rw,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t vfat -o ro,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		ntfs|ntfs3)
			# Standard rw first, then force (handles Windows Fast-Startup / dirty flag), then ro fallback
			mount -t ntfs3 -o rw,iocharset=utf8,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t ntfs3 -o rw,force,iocharset=utf8,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t ntfs3 -o ro,force,iocharset=utf8 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t ntfs3 -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		hfsplus|hfs)
			# Journaled HFS+ may refuse rw; ro fallback guarantees files stay readable
			mount -t hfsplus -o rw "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t hfsplus -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		iso9660|udf)
			mount -t "$_fstype" -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		ext2|ext3|ext4|f2fs|xfs|btrfs)
			mount -t "$_fstype" -o rw "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -t "$_fstype" -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		"")
			mount -o rw,iocharset=utf8,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -o rw,utf8,umask=000 "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -o rw "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
		*)
			mount -t "$_fstype" -o rw "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -o rw "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			mount -o ro "$_dev" "$_mp" >/dev/null 2>&1 && return 0
			;;
	esac
	# Clean up empty mountpoint if mounting failed
	awk -v mp="$_mp" '$2==mp{found=1} END{exit found?0:1}' /proc/mounts || rmdir "$_mp" >/dev/null 2>&1 || true
	return 1
}

# 4. Build candidate list: all partitions + whole-disk "superfloppy" drives (no partition table)
cand_devs=""
for dev in /dev/sd[a-z][0-9]* /dev/mmcblk[0-9]p[0-9]* /dev/nvme[0-9]n[0-9]p[0-9]*; do
	[ -b "$dev" ] && cand_devs="$cand_devs $dev"
done
for disk in /dev/sd[a-z] /dev/mmcblk[0-9] /dev/nvme[0-9]n[0-9]; do
	[ -b "$disk" ] || continue
	has_part=0
	for p in "${disk}"[0-9]* "${disk}"p[0-9]*; do
		if [ -b "$p" ]; then has_part=1; break; fi
	done
	[ "$has_part" -eq 0 ] && cand_devs="$cand_devs $disk"
done

block info > /tmp/s3_blk_cache 2>/dev/null || true

# 5. Auto-mount any unmounted candidate block device
for dev in $cand_devs; do
	[ -b "$dev" ] || continue
	mp="$(awk -v d="$dev" '$1==d{print $2; exit}' /proc/mounts)"
	[ -n "$mp" ] && continue
	bname="$(basename "$dev")"
	binfo="$(grep -F "$dev:" /tmp/s3_blk_cache 2>/dev/null | head -n1)"
	fstype="$(echo "$binfo" | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p' | tr 'A-Z' 'a-z')"
	case "$fstype" in swap|lvm2_member|crypto_luks) continue ;; esac
	mount_any_fs "$dev" "/mnt/$bname" "$fstype" || true
done

# 6. Collect all currently mounted USB / external storage under /mnt/*
usb_list=""
primary_mp=""
while IFS='|' read -r dev mp fstype opts; do
	[ -n "$mp" ] || continue
	case "$mp" in /mnt/*) ;; *) continue ;; esac
	binfo="$(grep -F "$dev:" /tmp/s3_blk_cache 2>/dev/null | head -n1)"
	lbl="$(echo "$binfo" | sed -n 's/.*LABEL="\([^"]*\)".*/\1/p' | tr ' ' '_' | tr -cd 'A-Za-z0-9_-')"
	bdev="$(basename "$dev")"
	ro_flag="0"
	case ",$opts," in *,ro,*) ro_flag="1" ;; esac
	usb_list="${usb_list}${dev}|${mp}|${fstype}|${lbl:-$bdev}|${ro_flag}
"
	# Prefer cross-platform writable filesystem (exfat/ntfs3/vfat) as main \\IP\USB share
	if [ -z "$primary_mp" ]; then
		primary_mp="$mp"
	elif [ "$ro_flag" = "0" ]; then
		case "$fstype" in
			exfat|ntfs3|ntfs|vfat|fat)
				primary_mp="$mp"
				;;
		esac
	fi
done << EOF_MNT
$(awk '$1 ~ /^\/dev\/(sd|mmcblk|nvme)/ && $2 ~ /^\/mnt\// {print $1"|"$2"|"$3"|"$4}' /proc/mounts)
EOF_MNT

# 7. Assign unique Samba share names and write /tmp/s3_usb_shares
: > "$SHARES_FILE"
used_names=" "
if [ -n "$primary_mp" ]; then
	OLDIFS="$IFS"
	IFS='
'
	# Pass 1: primary mount gets share name "USB"
	for row in $usb_list; do
		IFS="$OLDIFS"
		[ -n "$row" ] || continue
		dev="$(echo "$row" | cut -d'|' -f1)"
		mp="$(echo "$row" | cut -d'|' -f2)"
		fstype="$(echo "$row" | cut -d'|' -f3)"
		lbl="$(echo "$row" | cut -d'|' -f4)"
		ro_flag="$(echo "$row" | cut -d'|' -f5)"
		[ "$mp" = "$primary_mp" ] || continue
		printf '%s|%s|%s|%s|%s|%s\n' "$dev" "$mp" "$fstype" "$lbl" "USB" "$ro_flag" >> "$SHARES_FILE"
		used_names="${used_names}USB "
	done
	# Pass 2: every additional partition/drive gets its own unique share name
	for row in $usb_list; do
		IFS="$OLDIFS"
		[ -n "$row" ] || continue
		dev="$(echo "$row" | cut -d'|' -f1)"
		mp="$(echo "$row" | cut -d'|' -f2)"
		fstype="$(echo "$row" | cut -d'|' -f3)"
		lbl="$(echo "$row" | cut -d'|' -f4)"
		ro_flag="$(echo "$row" | cut -d'|' -f5)"
		[ "$mp" = "$primary_mp" ] && continue
		sname="$lbl"
		[ -n "$sname" ] || sname="$(basename "$mp")"
		case "$used_names" in
			*" $sname "*) sname="${sname}_$(basename "$mp")" ;;
		esac
		case "$used_names" in
			*" $sname "*) sname="USB_$(basename "$mp")" ;;
		esac
		printf '%s|%s|%s|%s|%s|%s\n' "$dev" "$mp" "$fstype" "$lbl" "$sname" "$ro_flag" >> "$SHARES_FILE"
		used_names="${used_names}${sname} "
	done
	IFS="$OLDIFS"
fi

# 8. Only rebuild & restart Samba4 when shares or auth actually changed (or FORCE=1)
cur_sig="$(cat "$SHARES_FILE" 2>/dev/null; echo "AUTH:${GUEST_OK}:${NAS_USERS}")"
old_sig="$(cat "$SIG_FILE" 2>/dev/null || echo '')"
if [ "${FORCE:-0}" != "1" ] && [ "$cur_sig" = "$old_sig" ]; then
	exit 0
fi
printf '%s\n' "$cur_sig" > "$SIG_FILE"

while uci -q delete samba4.@sambashare[0]; do :; done
uci set samba4.@samba[0].enable_extra_tuning='1'
uci set samba4.@samba[0].macos='1'
uci set samba4.@samba[0].charset='UTF-8'

if [ -s "$SHARES_FILE" ]; then
	while IFS='|' read -r _dev mp _fs _lbl sname ro_flag; do
		[ -n "$mp" ] || continue
		[ -n "$sname" ] || continue
		ro_uci="no"
		[ "$ro_flag" = "1" ] && ro_uci="yes"
		uci add samba4 sambashare >/dev/null
		uci set samba4.@sambashare[-1].name="$sname"
		uci set samba4.@sambashare[-1].path="$mp"
		uci set samba4.@sambashare[-1].read_only="$ro_uci"
		uci set samba4.@sambashare[-1].guest_ok="$GUEST_OK"
		uci set samba4.@sambashare[-1].create_mask='0666'
		uci set samba4.@sambashare[-1].dir_mask='0777'
		uci set samba4.@sambashare[-1].force_root='1'
		if [ "$GUEST_OK" = "no" ] && [ -n "$NAS_USERS" ]; then
			uci set samba4.@sambashare[-1].users="$NAS_USERS"
		fi
	done < "$SHARES_FILE"
fi
uci commit samba4
/etc/init.d/samba4 restart >/dev/null 2>&1 || true
/usr/sbin/s3-usb-swap start
EOF_USB
chmod 755 /usr/sbin/s3-usb-sync

cat << 'EOF_BLK' > /etc/hotplug.d/block/20-s3-usb
#!/bin/sh
case "$ACTION" in
	add|change)
		(
			sleep 1
			/usr/sbin/s3-usb-sync
			sleep 3
			/usr/sbin/s3-usb-sync
		) </dev/null >/dev/null 2>&1 &
		;;
	remove)
		(
			/usr/sbin/s3-usb-swap stop
			sleep 1
			/usr/sbin/s3-usb-sync
		) </dev/null >/dev/null 2>&1 &
		;;
esac
exit 0
EOF_BLK
chmod 755 /etc/hotplug.d/block/20-s3-usb

if [ -z "$(uci -q get network.usbwan)" ]; then
	uci set network.usbwan=interface
	uci set network.usbwan.proto='dhcp'
	uci set network.usbwan.metric='15'
	uci commit network
fi
if ! uci -q get firewall.@zone[1].network | grep -qw 'usbwan'; then
	uci add_list firewall.@zone[1].network='usbwan'
	uci commit firewall
fi

cat << 'EOF_NET' > /etc/hotplug.d/net/20-s3-usbnet
#!/bin/sh
[ -n "$INTERFACE" ] || exit 0
case "$INTERFACE" in lo|br-lan|eth0|wan|lan1|lan2|lan3|lan4|phy*|tailscale*|wg*|tun*) exit 0 ;; esac
sysdev="$(readlink -f "/sys/class/net/$INTERFACE/device" 2>/dev/null || true)"
case "$sysdev" in */usb*) ;; *) case "$INTERFACE" in usb*|wwan*|rndis*|eth1|eth2|enx*) ;; *) exit 0 ;; esac ;; esac
if [ "$ACTION" = "add" ]; then
	uci set network.usbwan=interface
	uci set network.usbwan.device="$INTERFACE"
	uci set network.usbwan.proto='dhcp'
	uci set network.usbwan.metric='15'
	uci commit network
	/etc/init.d/network reload >/dev/null 2>&1 || true
	ubus call network.interface.usbwan up >/dev/null 2>&1 || true
elif [ "$ACTION" = "remove" ]; then
	cur="$(uci -q get network.usbwan.device || echo '')"
	[ "$cur" = "$INTERFACE" ] && ubus call network.interface.usbwan down >/dev/null 2>&1 || true
fi
exit 0
EOF_NET
chmod 755 /etc/hotplug.d/net/20-s3-usbnet

echo "[5/6] Configuring Hardware NAT Offload, BBR, IRQ Balance & Clean PassWall2..."
uci set network.globals.packet_steering='1'
uci commit network
if [ "$PRESERVE_SETTINGS" != "1" ]; then
	# Disable flow offloading when running PassWall2 (MT7621 PPE conflicts with fwmark/TPROXY)
	uci set firewall.@defaults[0].flow_offloading='0'
	uci set firewall.@defaults[0].flow_offloading_hw='0'
	uci commit firewall
	/etc/init.d/firewall restart >/dev/null 2>&1 || true
else
	echo "[5/6] Preserving current firewall and PassWall2 settings..."
fi

uci set irqbalance.irqbalance.enabled='1'
uci commit irqbalance
/etc/init.d/irqbalance enable >/dev/null 2>&1 || true
/etc/init.d/irqbalance restart >/dev/null 2>&1 || true

cat << 'EOF_BOOST' > /usr/sbin/s3-cpu-boost
#!/bin/sh
[ -w /proc/irq/20/smp_affinity ] && echo 2 > /proc/irq/20/smp_affinity 2>/dev/null || true
[ -w /proc/irq/28/smp_affinity ] && echo 2 > /proc/irq/28/smp_affinity 2>/dev/null || true
[ -w /proc/irq/31/smp_affinity ] && echo 4 > /proc/irq/31/smp_affinity 2>/dev/null || true
[ -w /proc/irq/30/smp_affinity ] && echo 8 > /proc/irq/30/smp_affinity 2>/dev/null || true
for rps in /sys/class/net/*/queues/rx-*/rps_cpus; do [ -w "$rps" ] && echo f > "$rps" 2>/dev/null || true; done
for rfc in /sys/class/net/*/queues/rx-*/rps_flow_cnt; do [ -w "$rfc" ] && echo 4096 > "$rfc" 2>/dev/null || true; done
echo 32768 > /proc/sys/net/core/rps_sock_flow_entries 2>/dev/null || true
EOF_BOOST
chmod 755 /usr/sbin/s3-cpu-boost

cat << 'EOF_SYSCTL' > /etc/sysctl.d/99-s3-boost.conf
vm.min_free_kbytes = 8192
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = bbr
net.core.rmem_max = 4194304
net.core.wmem_max = 4194304
net.core.rmem_default = 262144
net.core.wmem_default = 262144
net.ipv4.tcp_rmem = 4096 87380 4194304
net.ipv4.tcp_wmem = 4096 65536 4194304
net.core.netdev_max_backlog = 4096
net.netfilter.nf_conntrack_max = 32768
net.netfilter.nf_conntrack_tcp_timeout_established = 1800
EOF_SYSCTL
/etc/init.d/sysctl restart >/dev/null 2>&1 || true

if [ "$PRESERVE_SETTINGS" != "1" ]; then
cat << 'EOF_RC' > /etc/rc.local
/usr/sbin/s3-cpu-boost >/dev/null 2>&1 &
/usr/sbin/s3-usb-sync >/dev/null 2>&1 &
/usr/sbin/s3-usb-swap start >/dev/null 2>&1 &
exit 0
EOF_RC
fi

if [ "$PRESERVE_SETTINGS" != "1" ]; then
if [ -f /usr/lib/lua/luci/model/cbi/passwall2/client/global.lua ]; then
	sed -i 's/\.\. s\.port \.\./.. (s.port or "") ../g' /usr/lib/lua/luci/model/cbi/passwall2/client/global.lua
fi
if [ -f /etc/init.d/passwall2 ] && ! grep -q 'GOGC=' /etc/init.d/passwall2; then
	sed -i '/APP_FILE=/a export GOGC=250\nexport GOMEMLIMIT=135MiB' /etc/init.d/passwall2
fi
uci set passwall2.@global[0].enabled='0' 2>/dev/null || true
uci set passwall2.@global[0].remote_dns_protocol='doh' 2>/dev/null || true
uci set passwall2.@global[0].remote_dns_doh='https://1.1.1.1/dns-query,1.1.1.1' 2>/dev/null || true
uci set passwall2.@global[0].remote_dns_detour='remote' 2>/dev/null || true
uci set passwall2.@global[0].remote_dns_query_strategy='UseIPv4' 2>/dev/null || true
uci set passwall2.@global[0].dns_hosts='cloudflare-dns.com 1.1.1.1
dns.google.com 8.8.8.8' 2>/dev/null || true
uci set passwall2.@global_delay[0].start_delay='20' 2>/dev/null || true
uci set passwall2.@global_forwarding[0].tcp_proxy_way='redirect' 2>/dev/null || true
uci commit passwall2 2>/dev/null || true
fi

echo "[6/6] Installing Sercomm S3 Control Center UI & Router Cutouts..."
mkdir -p /www/luci-static/s3 /www/luci-static/resources/view/status/include /www/luci-static/resources/view/network /www/luci-static/resources/view/services
SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
[ -f "$SCRIPT_DIR/../assets/router/front.webp" ] && cp -f "$SCRIPT_DIR/../assets/router/front.webp" /www/luci-static/s3/front.webp
[ -f "$SCRIPT_DIR/../assets/router/rear.webp" ] && cp -f "$SCRIPT_DIR/../assets/router/rear.webp" /www/luci-static/s3/rear.webp
cat << 'EOF_RPCD' > /usr/libexec/rpcd/luci.s3hub
#!/bin/sh
export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
. /usr/share/libubox/jshn.sh

is_running() {
	pidof "$1" >/dev/null 2>&1 && echo 1 || echo 0
}

valid_user() {
	case "$1" in
		""|root|*[!a-zA-Z0-9_-]*) return 1 ;;
	esac
	[ "${#1}" -le 32 ]
}

case "$1" in
"list")
	json_init
	json_add_object "getStatus"
	json_close_object
	json_add_object "getPorts"
	json_close_object
	json_add_object "netDiag"
	json_close_object
	json_add_object "controlPasswall"
		json_add_string "action" "action"
	json_close_object
	json_add_object "scanWifi"
		json_add_string "band" "band"
	json_close_object
	json_add_object "startScan"
		json_add_string "band" "band"
	json_close_object
	json_add_object "getScan"
	json_close_object
	json_add_object "connectRepeater"
		json_add_string "device" "device"
		json_add_string "ssid" "ssid"
		json_add_string "channel" "channel"
		json_add_string "encryption" "encryption"
		json_add_string "key" "key"
	json_close_object
	json_add_object "disconnectRepeater"
	json_close_object
	json_add_object "getSambaUsers"
	json_close_object
	json_add_object "setSambaUser"
		json_add_string "username" "username"
		json_add_string "password" "password"
		json_add_int "require_auth" 1
	json_close_object
	json_add_object "delSambaUser"
		json_add_string "username" "username"
	json_close_object
	json_add_object "syncUsb"
	json_close_object
	json_dump
	json_cleanup
	;;
"call")
	case "$2" in
	"syncUsb")
		if ! FORCE=1 /usr/sbin/s3-usb-sync; then
			printf '{"ok":0,"error":"USB mount/share synchronization failed"}\n'
			exit 0
		fi
		printf '{"ok":1}\n'
		;;
	"controlPasswall")
		read -r input
		json_load "$input" || { printf '{"ok":0,"error":"invalid json"}\n'; exit 0; }
		json_get_var act "action"
		if [ "$act" = "stop" ]; then
			uci set passwall2.@global[0].enabled='0'
			uci commit passwall2
			/etc/init.d/passwall2 stop >/dev/null 2>&1 || true
			killall -9 xray chinadns-ng dns2socks microsocks sing-box hysteria 2>/dev/null || true
			/etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
			/etc/init.d/firewall reload >/dev/null 2>&1 || true
			printf '{"ok":1,"enabled":0,"xray":0}\n'
		elif [ "$act" = "start" ]; then
			uci set passwall2.@global[0].enabled='1'
			uci commit passwall2
			/etc/init.d/passwall2 restart >/dev/null 2>&1 &
			printf '{"ok":1,"enabled":1}\n'
		else
			printf '{"ok":0,"error":"unknown action"}\n'
		fi
		;;
	"getPorts")
		json_init
		json_add_array "listeners"
		lines="$(netstat -tulnp 2>/dev/null | awk 'NR>2 && ($1 ~ /^tcp/ || $1 ~ /^udp/) {
			proto=$1; local=$4; prog=$NF;
			n=split(local, a, ":"); port=a[n];
			sub(":" port "$", "", local);
			if (local=="") local="*";
			sub(/^[0-9]+\//, "", prog);
			print proto "|" local "|" port "|" prog
		}' | sort -t'|' -k3,3n -k1,1 | uniq)"
		OLDIFS="$IFS"
		IFS='
'
		for row in $lines; do
			IFS="$OLDIFS"
			proto="$(echo "$row" | cut -d'|' -f1)"
			addr="$(echo "$row" | cut -d'|' -f2)"
			port="$(echo "$row" | cut -d'|' -f3)"
			prog="$(echo "$row" | cut -d'|' -f4)"
			[ -z "$port" ] && continue
			json_add_object ""
			json_add_string "proto" "$proto"
			json_add_string "addr" "$addr"
			json_add_string "port" "$port"
			json_add_string "proc" "$prog"
			json_close_object
		done
		IFS="$OLDIFS"
		json_close_array

		conns="$(cat /proc/net/nf_conntrack 2>/dev/null | wc -l || echo 0)"
		rx_wan="$(cat /sys/class/net/wan/statistics/rx_bytes 2>/dev/null || echo 0)"
		tx_wan="$(cat /sys/class/net/wan/statistics/tx_bytes 2>/dev/null || echo 0)"
		rx_lan="$(cat /sys/class/net/br-lan/statistics/rx_bytes 2>/dev/null || echo 0)"
		tx_lan="$(cat /sys/class/net/br-lan/statistics/tx_bytes 2>/dev/null || echo 0)"
		wan_ip="$(ip -4 -o addr show dev wan 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		lan_ip="$(ip -4 -o addr show dev br-lan 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		ts_ip="$(ip -4 -o addr show dev tailscale0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		gw="$(ip route show default 2>/dev/null | awk '{print $3 " (" $5 ")"}' | head -n1)"
		clients="$(iw dev phy0-ap0 station dump 2>/dev/null | grep -c '^Station' || echo 0)"
		clients5="$(iw dev phy1-ap0 station dump 2>/dev/null | grep -c '^Station' || echo 0)"

		json_add_int "conntrack" "${conns:-0}"
		json_add_string "wan_rx" "$rx_wan"
		json_add_string "wan_tx" "$tx_wan"
		json_add_string "lan_rx" "$rx_lan"
		json_add_string "lan_tx" "$tx_lan"
		json_add_string "wan_ip" "${wan_ip:-Disconnected}"
		json_add_string "lan_ip" "${lan_ip:-192.168.1.1}"
		json_add_string "ts_ip" "${ts_ip:-Not connected}"
		json_add_string "gateway" "${gw:-None}"
		json_add_int "wifi2g_clients" "${clients:-0}"
		json_add_int "wifi5g_clients" "${clients5:-0}"
		json_dump
		json_cleanup
		;;
	"netDiag")
		p_wan="$(ping -c 1 -W 2 1.1.1.1 >/dev/null 2>&1 && echo 1 || echo 0)"
		p_dns="$(nslookup google.com 127.0.0.1 >/dev/null 2>&1 && echo 1 || echo 0)"
		printf '{"internet":%s,"dns":%s}\n' "$p_wan" "$p_dns"
		;;
	"startScan")
		read -r input
		req_band=""
		if [ -n "$input" ]; then
			json_load "$input" >/dev/null 2>&1 || true
			json_get_var req_band "band"
		fi
		rm -f /tmp/s3_scan_done /tmp/s3_scan.json /tmp/s3_scan.tmp
		(
			export PATH="/usr/sbin:/usr/bin:/sbin:/bin"
			. /usr/share/libubox/jshn.sh
			devs="phy1-ap0 phy0-ap0"
			[ "$req_band" = "5g" ] && devs="phy1-ap0"
			[ "$req_band" = "2g" ] && devs="phy0-ap0"
			json_init
			json_add_int "done" 1
			json_add_array "networks"
			for dev in $devs; do
				[ -d "/sys/class/net/$dev" ] || continue
				radio="radio1"
				[ "$dev" = "phy0-ap0" ] && radio="radio0"
				raw_scan="$(iwinfo "$dev" scan 2>/dev/null || true)"
				if [ -z "$raw_scan" ]; then
					sleep 1
					raw_scan="$(iwinfo "$dev" scan 2>/dev/null || true)"
				fi
				scan_out="$(printf '%s\n' "$raw_scan" | awk -v r="$radio" '
				BEGIN { ssid=""; ch=""; sig="-99"; enc="psk2"; band="" }
				/Cell [0-9]+/ {
					if (ssid != "") printf "%s|%s|%s|%s|%s|%s\n", r, band, ch, sig, enc, ssid
					ssid=""; ch=""; sig="-99"; enc="psk2"; band=""
				}
				/ESSID:/ { sub(/.*ESSID: "/, ""); sub(/"$/, ""); ssid=$0 }
				/Band:/ {
					if (match($0, /Band: [0-9.]+ GHz/)) band=substr($0, RSTART+6, RLENGTH-6)
					if (match($0, /Channel: [0-9]+/)) ch=substr($0, RSTART+9, RLENGTH-9)
				}
				/Signal:/ {
					if (match($0, /Signal: -?[0-9]+/)) sig=substr($0, RSTART+8, RLENGTH-8)
				}
				/Encryption:/ {
					if (index($0, "none") > 0) enc="none";
					else if (index($0, "SAE") > 0 && index($0, "PSK") > 0) enc="sae-mixed";
					else if (index($0, "SAE") > 0) enc="sae";
					else if (index($0, "mixed WPA/WPA2") > 0) enc="psk-mixed";
					else enc="psk2";
				}
				END { if (ssid != "") printf "%s|%s|%s|%s|%s|%s\n", r, band, ch, sig, enc, ssid }')"
				OLDIFS="$IFS"
				IFS='
'
				for row in $scan_out; do
					IFS="$OLDIFS"
					r="$(echo "$row" | cut -d'|' -f1)"
					band="$(echo "$row" | cut -d'|' -f2)"
					ch="$(echo "$row" | cut -d'|' -f3)"
					sig="$(echo "$row" | cut -d'|' -f4)"
					enc="$(echo "$row" | cut -d'|' -f5)"
					ssid="$(echo "$row" | cut -d'|' -f6-)"
					[ -z "$ssid" ] && continue
					[ "$ssid" = "unknown" ] && continue
					json_add_object ""
					json_add_string "radio" "$r"
					json_add_string "band" "${band:-Wi-Fi}"
					json_add_string "channel" "${ch:-auto}"
					json_add_int "signal" "${sig:--99}"
					json_add_string "encryption" "$enc"
					json_add_string "ssid" "$ssid"
					json_close_object
				done
				IFS="$OLDIFS"
			done
			json_close_array
			json_dump > /tmp/s3_scan.tmp
			json_cleanup
			mv /tmp/s3_scan.tmp /tmp/s3_scan.json
			touch /tmp/s3_scan_done
		) </dev/null >/dev/null 2>&1 &
		printf '{"started":1}\n'
		;;
	"getScan")
		if [ -f /tmp/s3_scan_done ] && [ -s /tmp/s3_scan.json ]; then
			cat /tmp/s3_scan.json
		else
			printf '{"done":0,"networks":[]}\n'
		fi
		;;
	"scanWifi")
		read -r input
		json_load "$input" >/dev/null 2>&1 || true
		json_get_var req_band "band"
		devs="phy1-ap0 phy0-ap0"
		[ "$req_band" = "5g" ] && devs="phy1-ap0"
		[ "$req_band" = "2g" ] && devs="phy0-ap0"

		json_init
		json_add_array "networks"
		for dev in $devs; do
			[ -d "/sys/class/net/$dev" ] || continue
			radio="radio1"
			[ "$dev" = "phy0-ap0" ] && radio="radio0"
			scan_out="$(iwinfo "$dev" scan 2>/dev/null | awk -v r="$radio" '
			BEGIN { ssid=""; ch=""; sig="-99"; enc="psk2"; band="" }
			/Cell [0-9]+/ {
				if (ssid != "") printf "%s|%s|%s|%s|%s|%s\n", r, band, ch, sig, enc, ssid
				ssid=""; ch=""; sig="-99"; enc="psk2"; band=""
			}
			/ESSID:/ { sub(/.*ESSID: "/, ""); sub(/"$/, ""); ssid=$0 }
			/Band:/ {
				if (match($0, /Band: [0-9.]+ GHz/)) band=substr($0, RSTART+6, RLENGTH-6)
				if (match($0, /Channel: [0-9]+/)) ch=substr($0, RSTART+9, RLENGTH-9)
			}
			/Signal:/ {
				if (match($0, /Signal: -?[0-9]+/)) sig=substr($0, RSTART+8, RLENGTH-8)
			}
			/Encryption:/ {
				if (index($0, "none") > 0) enc="none";
				else if (index($0, "SAE") > 0) enc="sae-mixed";
				else enc="psk2";
			}
			END { if (ssid != "") printf "%s|%s|%s|%s|%s|%s\n", r, band, ch, sig, enc, ssid }')"
			OLDIFS="$IFS"
			IFS='
'
			for row in $scan_out; do
				IFS="$OLDIFS"
				r="$(echo "$row" | cut -d'|' -f1)"
				band="$(echo "$row" | cut -d'|' -f2)"
				ch="$(echo "$row" | cut -d'|' -f3)"
				sig="$(echo "$row" | cut -d'|' -f4)"
				enc="$(echo "$row" | cut -d'|' -f5)"
				ssid="$(echo "$row" | cut -d'|' -f6-)"
				[ -z "$ssid" ] && continue
				json_add_object ""
				json_add_string "radio" "$r"
				json_add_string "band" "${band:-Wi-Fi}"
				json_add_string "channel" "${ch:-auto}"
				json_add_int "signal" "${sig:--99}"
				json_add_string "encryption" "$enc"
				json_add_string "ssid" "$ssid"
				json_close_object
			done
			IFS="$OLDIFS"
		done
		json_close_array
		json_dump
		json_cleanup
		;;
	"connectRepeater")
	printf '{"ok":0,"error":"Wi-Fi repeater is disabled because Travelmate was removed to free storage."}\n'
	;;
	"disconnectRepeater")
		uci -q delete wireless.trm_sta || true
		uci commit wireless
		wifi reload >/dev/null 2>&1 || true
		printf '{"ok":1}\n'
		;;
	"getSambaUsers")
		json_init
		json_add_array "users"
		if [ -r /etc/samba/smbpasswd ]; then
			for u in $(cut -d: -f1 /etc/samba/smbpasswd 2>/dev/null); do
				[ -n "$u" ] && json_add_string "" "$u"
			done
		fi
		json_close_array
		json_add_string "guest_ok" "$(uci -q get samba4.@sambashare[0].guest_ok || echo yes)"
		json_add_string "allowed_users" "$(uci -q get samba4.@sambashare[0].users || echo '')"
		json_dump
		json_cleanup
		;;
	"setSambaUser")
		read -r input
		json_load "$input" || { printf '{"ok":0,"error":"invalid json"}\n'; exit 0; }
		json_get_var uname "username"
		json_get_var upass "password"
		json_get_var req_auth "require_auth"
		if ! valid_user "$uname"; then
			printf '{"ok":0,"error":"Username must be 1-32 letters/numbers/_/- and not root"}\n'
			exit 0
		fi
		if [ -z "$upass" ]; then
			printf '{"ok":0,"error":"Password cannot be empty"}\n'
			exit 0
		fi
		if ! grep -q "^${uname}:" /etc/passwd 2>/dev/null; then
			uid=1000
			while grep -q ":${uid}:" /etc/passwd 2>/dev/null; do uid=$((uid + 1)); done
			printf '%s:x:%d:1000:NAS:/tmp:/bin/false\n' "$uname" "$uid" >> /etc/passwd
		fi
		printf '%s\n%s\n' "$upass" "$upass" | smbpasswd -a -s "$uname" >/dev/null 2>&1 || {
			printf '{"ok":0,"error":"smbpasswd failed"}\n'
			exit 0
		}
		cur_users="$(cut -d: -f1 /etc/samba/smbpasswd 2>/dev/null | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
		if [ "${req_auth:-1}" = "1" ]; then
			gok="no"
		else
			gok="yes"
		fi
		printf 'GUEST_OK="%s"\nNAS_USERS="%s"\n' "$gok" "$cur_users" > /etc/s3_nas.conf
		idx=0
		while uci -q get "samba4.@sambashare[$idx]" >/dev/null 2>&1; do
			uci set "samba4.@sambashare[$idx].guest_ok=$gok"
			if [ "$gok" = "no" ] && [ -n "$cur_users" ]; then
				uci set "samba4.@sambashare[$idx].users=$cur_users"
			else
				uci -q delete "samba4.@sambashare[$idx].users" || true
			fi
			idx=$((idx + 1))
		done
		uci commit samba4
		FORCE=1 /usr/sbin/s3-usb-sync >/dev/null 2>&1 || /etc/init.d/samba4 restart >/dev/null 2>&1 || true
		printf '{"ok":1}\n'
		;;
	"delSambaUser")
		read -r input
		json_load "$input" || { printf '{"ok":0,"error":"invalid json"}\n'; exit 0; }
		json_get_var uname "username"
		if ! valid_user "$uname"; then
			printf '{"ok":0,"error":"Invalid username"}\n'
			exit 0
		fi
		smbpasswd -x "$uname" >/dev/null 2>&1 || true
		new_users="$(cut -d: -f1 /etc/samba/smbpasswd 2>/dev/null | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
		if [ -n "$new_users" ]; then
			gok="no"
		else
			gok="yes"
		fi
		printf 'GUEST_OK="%s"\nNAS_USERS="%s"\n' "$gok" "$new_users" > /etc/s3_nas.conf
		idx=0
		while uci -q get "samba4.@sambashare[$idx]" >/dev/null 2>&1; do
			uci set "samba4.@sambashare[$idx].guest_ok=$gok"
			if [ -n "$new_users" ]; then
				uci set "samba4.@sambashare[$idx].users=$new_users"
			else
				uci -q delete "samba4.@sambashare[$idx].users" || true
			fi
			idx=$((idx + 1))
		done
		uci commit samba4
		FORCE=1 /usr/sbin/s3-usb-sync >/dev/null 2>&1 || /etc/init.d/samba4 restart >/dev/null 2>&1 || true
		printf '{"ok":1}\n'
		;;
	"getStatus")
		json_init
		json_add_object "ports"
		for p in wan lan1 lan2 lan3 lan4; do
			c="0"; s="0"
			[ -r "/sys/class/net/$p/carrier" ] && c="$(cat "/sys/class/net/$p/carrier" 2>/dev/null || echo 0)"
			[ -r "/sys/class/net/$p/speed" ] && s="$(cat "/sys/class/net/$p/speed" 2>/dev/null || echo 0)"
			json_add_object "$p"
			json_add_int "up" "${c:-0}"
			json_add_int "speed" "${s:-0}"
			json_close_object
		done
		w2="0"; [ -d /sys/class/net/phy0-ap0 ] && [ "$(cat /sys/class/net/phy0-ap0/operstate 2>/dev/null)" = "up" ] && w2="1"
		w5="0"; [ -d /sys/class/net/phy1-ap0 ] && [ "$(cat /sys/class/net/phy1-ap0/operstate 2>/dev/null)" = "up" ] && w5="1"
		usb_up="0"; for _bd in /dev/sd[a-z] /dev/mmcblk[0-9] /dev/nvme[0-9]n[0-9]; do [ -b "$_bd" ] && { usb_up="1"; break; }; done
		json_add_int "wifi2g" "$w2"
		json_add_int "wifi5g" "$w5"
		json_add_int "usb" "$usb_up"
		json_close_object

		wan_ip="$(ip -4 -o addr show dev wan 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		usbwan_dev="$(uci -q get network.usbwan.device || echo '')"
		usbwan_ip=""
		[ -n "$usbwan_dev" ] && usbwan_ip="$(ip -4 -o addr show dev "$usbwan_dev" 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		json_add_object "uplink"
		json_add_string "wan_ip" "${wan_ip:-}"
		json_add_string "usbwan_dev" "${usbwan_dev:-}"
		json_add_string "usbwan_ip" "${usbwan_ip:-}"
		json_add_string "wwan_ssid" ""
		json_add_string "wwan_dev" ""
		json_add_string "wwan_ip" ""
		json_add_int "travelmate_enabled" "0"
		json_add_int "extender_available" "0"
		json_close_object

		lan_ip="$(ip -4 -o addr show dev br-lan 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		[ -n "$lan_ip" ] || lan_ip="192.168.1.1"
		ts_ip="$(ip -4 -o addr show dev tailscale0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		json_add_string "lan_ip" "$lan_ip"
		json_add_string "tailscale_ip" "${ts_ip:-}"
		nas_gok="no"; nas_usrs=""
		[ -r /etc/s3_nas.conf ] && . /etc/s3_nas.conf 2>/dev/null && nas_gok="${GUEST_OK:-no}" && nas_usrs="${NAS_USERS:-}"
		[ -z "$nas_usrs" ] && [ -r /etc/samba/smbpasswd ] && nas_usrs="$(cut -d: -f1 /etc/samba/smbpasswd 2>/dev/null | tr '\n' ' ' | sed 's/  */ /g; s/^ //; s/ $//')"
		json_add_string "nas_guest_ok" "${nas_gok:-no}"
		json_add_string "nas_users" "${nas_usrs:-user}"

		json_add_array "samba_shares"
		sidx=0
		while uci -q get "samba4.@sambashare[$sidx]" >/dev/null 2>&1; do
			sn="$(uci -q get "samba4.@sambashare[$sidx].name" || echo '')"
			sp="$(uci -q get "samba4.@sambashare[$sidx].path" || echo '')"
			if [ -n "$sn" ] && [ -n "$sp" ]; then
				json_add_object ""
				json_add_string "name" "$sn"
				json_add_string "path" "$sp"
				json_add_string "url" "\\\\${lan_ip}\\${sn}"
				json_add_string "smb_url" "smb://${lan_ip}/${sn}"
				if [ -n "$ts_ip" ]; then
					json_add_string "tailscale_url" "\\\\${ts_ip}\\${sn}"
					json_add_string "tailscale_smb_url" "smb://${ts_ip}/${sn}"
				fi
				json_close_object
			fi
			sidx=$((sidx + 1))
		done
		json_close_array

		json_add_array "usb_mounts"
		[ -f /tmp/s3_blk_cache ] || block info > /tmp/s3_blk_cache 2>/dev/null || true
		for line in $(df -k | awk '$1 ~ /^\/dev\/(sd|mmcblk|nvme)/ && $6 ~ /^\/mnt\// {print $1"|"$2"|"$3"|"$4"|"$5"|"$6}'); do
			dev="$(echo "$line" | cut -d'|' -f1)"
			tot="$(echo "$line" | cut -d'|' -f2)"
			usd="$(echo "$line" | cut -d'|' -f3)"
			avl="$(echo "$line" | cut -d'|' -f4)"
			pct="$(echo "$line" | cut -d'|' -f5 | tr -d '%')"
			mp="$(echo "$line" | cut -d'|' -f6)"
			binfo="$(grep -F "$dev:" /tmp/s3_blk_cache 2>/dev/null || true)"
			if [ -z "$binfo" ]; then
				block info > /tmp/s3_blk_cache 2>/dev/null || true
				binfo="$(grep -F "$dev:" /tmp/s3_blk_cache 2>/dev/null || true)"
			fi
			fstype="$(echo "$binfo" | sed -n 's/.*TYPE="\([^"]*\)".*/\1/p')"
			label="$(echo "$binfo" | sed -n 's/.*LABEL="\([^"]*\)".*/\1/p')"
			ro_flag="0"
			opts="$(awk -v m="$mp" '$2==m{print $4; exit}' /proc/mounts 2>/dev/null)"
			case ",$opts," in *,ro,*) ro_flag="1" ;; esac
			sname=""
			sidx=0
			while uci -q get "samba4.@sambashare[$sidx]" >/dev/null 2>&1; do
				sp="$(uci -q get "samba4.@sambashare[$sidx].path" || echo '')"
				if [ "$sp" = "$mp" ]; then
					sname="$(uci -q get "samba4.@sambashare[$sidx].name" || echo '')"
					break
				fi
				sidx=$((sidx + 1))
			done
			[ -n "$sname" ] || sname="$(awk -F'|' -v m="$mp" '$2==m{print $5; exit}' /tmp/s3_usb_shares 2>/dev/null || echo '')"
			[ -n "$sname" ] || sname="$(basename "$mp")"
			json_add_object ""
			json_add_string "device" "${dev:-unknown}"
			json_add_string "mount" "$mp"
			json_add_string "fstype" "${fstype:-usb}"
			json_add_string "label" "${label:-$(basename "$mp")}"
			json_add_int "readonly" "$ro_flag"
			json_add_string "samba_share" "$sname"
			json_add_string "samba_url" "\\\\${lan_ip}\\${sname}"
			json_add_string "smb_url" "smb://${lan_ip}/${sname}"
			if [ -n "$ts_ip" ]; then
				json_add_string "tailscale_url" "\\\\${ts_ip}\\${sname}"
				json_add_string "tailscale_smb_url" "smb://${ts_ip}/${sname}"
			fi
			json_add_int "total_kb" "${tot:-0}"
			json_add_int "used_kb" "${usd:-0}"
			json_add_int "avail_kb" "${avl:-0}"
			json_add_int "pct" "${pct:-0}"
			json_close_object
		done
		json_close_array

		json_add_object "services"
		ts_run="$(is_running tailscaled)"
		ts_ip="$(ip -4 -o addr show dev tailscale0 2>/dev/null | awk '{print $4}' | cut -d/ -f1 | head -n1)"
		json_add_object "tailscale"
		json_add_int "running" "$ts_run"
		json_add_string "ip" "${ts_ip:-Not logged in}"
		json_close_object
		json_add_int "samba4" "$(is_running smbd)"

		pw2_en="$(uci -q get passwall2.@global[0].enabled || echo 0)"
		pw2_node="$(uci -q get passwall2.@global[0].node || echo nil)"
		pw2_node_name=""
		[ "$pw2_node" != "nil" ] && [ -n "$pw2_node" ] && pw2_node_name="$(uci -q get passwall2.$pw2_node.remarks || echo "$pw2_node")"
		json_add_object "passwall2"
		json_add_int "enabled" "${pw2_en:-0}"
		json_add_string "node" "${pw2_node_name:-None}"
		json_close_object

		xray_run="$(is_running xray)"
		[ -s /tmp/s3_xray_ver ] || xray version 2>/dev/null | head -n1 | awk '{print $2}' > /tmp/s3_xray_ver
		xray_ver="$(cat /tmp/s3_xray_ver 2>/dev/null)"
		json_add_object "xray"
		json_add_int "running" "$xray_run"
		json_add_string "version" "${xray_ver:-26.11.9}"
		json_close_object

		json_add_int "adblock" "$(uci -q get adblock-fast.config.enabled || echo 0)"
		json_add_int "sqm" "$(uci -q get sqm.@queue[0].enabled || echo 0)"
		json_add_int "aria2" "$(is_running aria2c)"
		json_add_int "usteer" "$(is_running usteerd)"
		json_add_int "ttyd" "$(is_running ttyd)"
		json_add_int "nlbwmon" "$(is_running nlbwmon)"
		json_add_int "upnp" "$(is_running miniupnpd)"

		port_cnt="$(awk 'FNR>1 && ($4=="0A" || FILENAME ~ /udp/)' /proc/net/tcp /proc/net/tcp6 /proc/net/udp /proc/net/udp6 2>/dev/null | wc -l || echo 0)"
		json_add_int "open_ports" "${port_cnt:-0}"

		zram_tot="$(awk '/zram0/{print $3}' /proc/swaps 2>/dev/null)"
		zram_usd="$(awk '/zram0/{print $4}' /proc/swaps 2>/dev/null)"
		json_add_object "zram"
		json_add_int "total_kb" "${zram_tot:-0}"
		json_add_int "used_kb" "${zram_usd:-0}"
		json_close_object

		tproxy_ok="0"; lsmod | grep -q nft_tproxy && tproxy_ok="1"
		sock_ok="0"; lsmod | grep -q nft_socket && sock_ok="1"
		json_add_int "nft_tproxy" "$tproxy_ok"
		json_add_int "nft_socket" "$sock_ok"
		json_add_string "pw2_log" "$(tail -n 15 /tmp/log/passwall2.log 2>/dev/null || echo 'PassWall2 log empty (not started yet).')"
		json_close_object

		ov_line="$(df -k /overlay 2>/dev/null | tail -n 1)"
		json_add_object "overlay"
		json_add_int "total_kb" "$(echo "$ov_line" | awk '{print $2}')"
		json_add_int "used_kb" "$(echo "$ov_line" | awk '{print $3}')"
		json_add_int "avail_kb" "$(echo "$ov_line" | awk '{print $4}')"
		json_add_int "pct" "$(echo "$ov_line" | awk '{print $5}' | tr -d '%')"
		json_close_object

		# Live CPU (%) from /proc/stat delta + loadavg + /proc/meminfo
		read -r _ u n s id iw irq sirq st _ < /proc/stat
		cpu_idle=$(( ${id:-0} + ${iw:-0} ))
		cpu_tot=$(( ${u:-0} + ${n:-0} + ${s:-0} + cpu_idle + ${irq:-0} + ${sirq:-0} + ${st:-0} ))
		if [ ! -f /tmp/s3_cpu_prev ]; then
			printf '%s %s\n' "$cpu_tot" "$cpu_idle" > /tmp/s3_cpu_prev
			sleep 1 2>/dev/null || true
			read -r _ u n s id iw irq sirq st _ < /proc/stat
			cpu_idle=$(( ${id:-0} + ${iw:-0} ))
			cpu_tot=$(( ${u:-0} + ${n:-0} + ${s:-0} + cpu_idle + ${irq:-0} + ${sirq:-0} + ${st:-0} ))
		fi
		read -r prev_tot prev_idle < /tmp/s3_cpu_prev 2>/dev/null || { prev_tot=0; prev_idle=0; }
		printf '%s %s\n' "$cpu_tot" "$cpu_idle" > /tmp/s3_cpu_prev
		dtot=$(( cpu_tot - prev_tot ))
		didle=$(( cpu_idle - prev_idle ))
		if [ "$dtot" -gt 0 ]; then
			cpu_pct=$(( ( (dtot - didle) * 100 ) / dtot ))
			[ "$cpu_pct" -lt 0 ] && cpu_pct=0
			[ "$cpu_pct" -gt 100 ] && cpu_pct=100
		else
			cpu_pct=0
		fi
		load1="$(awk '{print $1}' /proc/loadavg 2>/dev/null || echo '0.00')"
		mem_tot="$(awk '/^MemTotal:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)"
		mem_avl="$(awk '/^MemAvailable:/{print $2}' /proc/meminfo 2>/dev/null || echo 0)"
		mem_usd=$(( ${mem_tot:-0} - ${mem_avl:-0} ))
		[ "$mem_usd" -lt 0 ] && mem_usd=0
		mem_pct=0
		[ "${mem_tot:-0}" -gt 0 ] && mem_pct=$(( (mem_usd * 100) / mem_tot ))
		temp_c=""
		for tf in /sys/class/thermal/thermal_zone*/temp /sys/class/hwmon/hwmon*/temp1_input; do
			[ -r "$tf" ] || continue
			tv="$(cat "$tf" 2>/dev/null || echo '')"
			if [ -n "$tv" ] && [ "$tv" -gt 1000 ] 2>/dev/null; then
				temp_c=$(( tv / 1000 ))
				temp_src="$(cat "$(dirname "$tf")/name" "$(dirname "$tf")/type" 2>/dev/null | head -n1)"
				break
			fi
		done
		json_add_object "sys"
		json_add_int "cpu_pct" "${cpu_pct:-0}"
		json_add_string "load1" "${load1:-0.00}"
		json_add_int "mem_total_kb" "${mem_tot:-0}"
		json_add_int "mem_used_kb" "${mem_usd:-0}"
		json_add_int "mem_pct" "${mem_pct:-0}"
		json_add_int "temp_c" "${temp_c:-0}"
		json_add_string "temp_src" "${temp_src:-none}"
		json_close_object

		json_dump
		json_cleanup
		;;
	esac
	;;
esac
EOF_RPCD
chmod 755 /usr/libexec/rpcd/luci.s3hub

cat << 'EOF_ACL' > /usr/share/rpcd/acl.d/luci-app-s3hub.json
{
	"luci-app-s3hub": {
		"description": "Sercomm S3 Hub, NAS/Media links, Network/Port Analysis, PassWall2 and NAS user management",
		"read": {
			"ubus": {
				"luci.s3hub": [ "getStatus", "getPorts", "netDiag", "scanWifi", "startScan", "getScan", "getSambaUsers" ]
			},
			"uci": [ "passwall2", "samba4", "adblock-fast", "sqm", "wireless", "network" ]
		},
		"write": {
			"ubus": {
				"luci.s3hub": [ "controlPasswall", "connectRepeater", "disconnectRepeater", "setSambaUser", "delSambaUser", "syncUsb" ]
			},
			"uci": [ "passwall2", "samba4", "wireless" ]
		}
	}
}

EOF_ACL

cat << 'EOF_MENU' > /usr/share/luci/menu.d/luci-app-s3hub.json
{
	"admin/status/netports": {
		"title": "Network & Ports",
		"order": 84,
		"action": {
			"type": "view",
			"path": "status/netports"
		},
		"depends": {
			"acl": [ "luci-app-s3hub" ]
		}
	},
	"admin/status/passwall2": {
		"title": "PassWall2",
		"order": 85,
		"action": {
			"type": "view",
			"path": "status/passwall"
		},
		"depends": {
			"acl": [ "luci-app-s3hub" ]
		}
	},
	"admin/network/apmode": {
		"title": "Wired AP Mode",
		"order": 25,
		"action": {
			"type": "view",
			"path": "network/apmode"
		},
		"depends": {
			"acl": [ "luci-app-s3hub" ]
		}
	},
	"admin/services/naspassword": {
		"title": "NAS Password",
		"order": 86,
		"action": {
			"type": "view",
			"path": "services/naspassword"
		},
		"depends": {
			"acl": [ "luci-app-s3hub" ]
		}
	},
	"admin/services/s3media": {
		"title": "NAS & Media",
		"order": 85,
		"action": {
			"type": "view",
			"path": "services/s3media"
		},
		"depends": {
			"acl": [ "luci-app-s3hub" ]
		}
	}
}

EOF_MENU

cat << 'EOF_HUB' > /www/luci-static/resources/view/status/include/05_s3_hub.js
'use strict';
'require baseclass';
'require rpc';
'require ui';
'require poll';

var callS3Hub = rpc.declare({
	object: 'luci.s3hub',
	method: 'getStatus',
	expect: {}
});

var callControlPW = rpc.declare({
	object: 'luci.s3hub',
	method: 'controlPasswall',
	params: [ 'action' ],
	expect: {}
});

var callSyncUsb = rpc.declare({
	object: 'luci.s3hub',
	method: 'syncUsb',
	expect: {}
});

function fmtKB(kb) {
	var n = Number(kb) || 0;
	if (n >= 1048576) return (n / 1048576).toFixed(2) + ' GiB';
	if (n >= 1024) return (n / 1024).toFixed(1) + ' MiB';
	return n + ' KiB';
}

function copyText(txt, btn) {
	function ok() {
		if (!btn) return;
		var old = btn.textContent;
		btn.textContent = 'Copied!';
		btn.style.borderColor = 'rgba(16,185,129,0.6)';
		btn.style.color = '#6ee7b7';
		setTimeout(function() {
			btn.textContent = old;
			btn.style.borderColor = '';
			btn.style.color = '';
		}, 1400);
	}
	if (navigator.clipboard && navigator.clipboard.writeText) {
		navigator.clipboard.writeText(txt).then(ok).catch(function() { fallback(); });
	} else {
		fallback();
	}
	function fallback() {
		var ta = document.createElement('textarea');
		ta.value = txt;
		ta.style.cssText = 'position:fixed;left:-9999px;top:-9999px;';
		document.body.appendChild(ta);
		ta.focus();
		ta.select();
		try { document.execCommand('copy'); ok(); } catch (e) {}
		document.body.removeChild(ta);
	}
}

function mkSvg(w, h, viewBox, inner, maxW) {
	var wrap = document.createElement('div');
	wrap.style.cssText = 'display:flex;align-items:center;justify-content:center;width:100%;';
	var style = maxW ? ('width:100%;max-width:' + maxW + 'px;height:auto;display:block;margin:0 auto;') : 'display:block;flex-shrink:0;';
	wrap.innerHTML = '<svg xmlns="http://www.w3.org/2000/svg" width="' + w + '" height="' + h + '" viewBox="' + viewBox + '" style="' + style + '">' + inner + '</svg>';
	return maxW ? wrap : wrap.firstChild;
}

function dot(state) {
	var c = state === 'on' ? '#10b981' : (state === 'warn' ? '#f59e0b' : (state === 'info' ? '#06b6d4' : '#64748b'));
	var glow = (state === 'off') ? '' : ('box-shadow:0 0 7px ' + c + ';');
	return E('span', {
		'style': 'display:inline-block;width:7px;height:7px;border-radius:50%;background:' + c + ';margin-right:5px;flex-shrink:0;' + glow
	});
}

function pill(text, state) {
	var bg = state === 'on' ? 'rgba(16,185,129,0.14)' : (state === 'warn' ? 'rgba(245,158,11,0.15)' : 'rgba(148,163,184,0.14)');
	var fg = state === 'on' ? '#34d399' : (state === 'warn' ? '#fbbf24' : '#94a3b8');
	return E('span', {
		'style': 'display:inline-flex;align-items:center;padding:2px 9px;border-radius:999px;font-size:11px;font-weight:600;background:' + bg + ';color:' + fg + ';white-space:nowrap;'
	}, [ dot(state), text ]);
}

function portChip(label, info, isUsb) {
	var up = isUsb ? !!info : !!(info && info.up);
	var spd = isUsb ? (up ? 'IN' : 'OFF') : (up ? (info.speed >= 1000 ? '1G' : (info.speed + 'M')) : 'OFF');
	var state = !up ? 'off' : (isUsb ? 'info' : (info.speed >= 1000 ? 'on' : 'warn'));
	var bd = !up ? 'rgba(148,163,184,0.16)' : (state === 'info' ? 'rgba(6,182,212,0.45)' : (state === 'on' ? 'rgba(16,185,129,0.45)' : 'rgba(245,158,11,0.45)'));
	return E('span', {
		'style': 'display:inline-flex;align-items:center;padding:2px 7px;border-radius:999px;font-size:10.5px;font-weight:600;border:1px solid ' + bd + ';background:rgba(15,23,42,0.45);white-space:nowrap;'
	}, [
		dot(state),
		E('span', { 'style': 'opacity:.9;' }, label),
		E('span', { 'style': 'opacity:.65;margin-left:3px;font-size:9.5px;' }, spd)
	]);
}

function miniBar(pct, grad) {
	var p = Math.max(2, Math.min(100, Number(pct) || 0));
	return E('div', {
		'style': 'width:100%;height:5px;border-radius:999px;background:rgba(148,163,184,0.18);overflow:hidden;margin-top:7px;'
	}, E('div', {
		'style': 'width:' + p + '%;height:100%;border-radius:999px;background:' + grad + ';'
	}));
}

function linkPill(label, href, accent) {
	return E('a', {
		'href': href,
		'class': accent ? 's3-btn s3-btn-accent' : 's3-btn'
	}, label);
}

function smbChip(winUrl, smbUrl) {
	var copyBtn = E('button', {
		'type': 'button',
		'class': 's3-btn s3-btn-copy',
		'title': _('Copy Windows Samba path'),
		'click': function(ev) { ev.preventDefault(); copyText(winUrl, copyBtn); }
	}, _('Copy'));
	return E('div', { 'class': 's3-smb-row' }, [
		E('a', {
			'href': smbUrl,
			'title': _('Open SMB link (macOS/Linux/mobile): ') + smbUrl,
			'class': 's3-smb-url'
		}, winUrl),
		copyBtn
	]);
}

function buildHubContent(st) {
	var ports = st.ports || {};
	var svcs = st.services || {};
	var usbs = st.usb_mounts || [];
	var shares = st.samba_shares || [];
	var lanIp = st.lan_ip || '192.168.1.1';
	var ov = st.overlay || {};
	var sys = st.sys || {};
	var zram = svcs.zram || {};
	var up = st.uplink || {};
	var pw2 = svcs.passwall2 || {};
	var xr = svcs.xray || {};
	var ts = svcs.tailscale || {};

	var cpuPct = Math.max(0, Math.min(100, Number(sys.cpu_pct) || 0));
	var cpuCol = cpuPct >= 85 ? '#ef4444' : (cpuPct >= 55 ? '#f59e0b' : '#10b981');
	var cpuState = cpuPct >= 55 ? 'warn' : 'on';
	var tempC = Number(sys.temp_c) || 0;
	var tempTxt = tempC > 0 ? (' • ' + tempC + '°C') : '';

	var wanLed = (ports.wan && ports.wan.up) ? '#38bdf8' : '#64748b';
	var wifiLed = (ports.wifi2g || ports.wifi5g) ? '#10b981' : '#64748b';

	// 1. Front Photo (centered) + Live SVG LED Overlay aligned to bottom physical LED icons
	var frontCard = E('div', { 'class': 's3-card' }, [
		E('div', { 'class': 's3-card-hd' }, [
			E('span', { 'style': 'font-size:11.5px;font-weight:700;letter-spacing:.05em;opacity:.85;' }, 'SERCOMM S3 • FRONT'),
			pill('CPU ' + cpuPct + '%' + tempTxt, cpuState)
		]),
		E('div', { 'style': 'flex:1;display:flex;align-items:center;justify-content:center;padding:4px 0;' },
			mkSvg(420, 325, '0 0 420 325',
				'<defs>' +
				'<filter id="ledGlow" x="-100%" y="-100%" width="300%" height="300%">' +
				'<feGaussianBlur stdDeviation="3.5" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>' +
				'</filter>' +
				'</defs>' +
				'<image href="/luci-static/s3/front.webp?v=10" x="0" y="0" width="420" height="325"/>' +
				'<circle cx="171" cy="297" r="4.5" fill="#10b981" filter="url(#ledGlow)"/>' +
				'<circle cx="206.5" cy="297" r="4.5" fill="' + wanLed + '" ' + (ports.wan && ports.wan.up ? 'filter="url(#ledGlow)"' : 'opacity="0.45"') + '/>' +
				'<circle cx="242" cy="297" r="4.5" fill="' + wifiLed + '" ' + ((ports.wifi2g || ports.wifi5g) ? 'filter="url(#ledGlow)"' : 'opacity="0.45"') + '/>',
				315
			)
		),
		E('div', { 'class': 's3-leds' }, [
			portChip('PWR', true, true),
			portChip('WAN', ports.wan, false),
			portChip('2.4G', ports.wifi2g, true),
			portChip('5G', ports.wifi5g, true),
			portChip('USB3', ports.usb, true)
		])
	]);

	// 2. Rear Photo (centered) + Live Glowing Port Highlights directly on physical jacks
	function portJackGlow(cx, info) {
		var up = !!(info && info.up);
		var col = !up ? '#64748b' : ((info.speed >= 1000) ? '#10b981' : '#f59e0b');
		if (!up) {
			return '<circle cx="' + cx + '" cy="283" r="2.8" fill="#475569" opacity="0.7"/>';
		}
		return '<rect x="' + (cx - 15.5) + '" y="263" width="31" height="40" rx="3.5" fill="' + col + '" fill-opacity="0.22" stroke="' + col + '" stroke-width="2.5" filter="url(#ledGlow2)"/>' +
			'<circle cx="' + cx + '" cy="270" r="3.2" fill="' + col + '" filter="url(#ledGlow2)"/>';
	}

	var rearCard = E('div', { 'class': 's3-card' }, [
		E('div', { 'class': 's3-card-hd' }, [
			E('span', { 'style': 'font-size:11.5px;font-weight:700;letter-spacing:.05em;opacity:.85;' }, 'SERCOMM S3 • REAR PORTS'),
			pill('OpenWrt 25.12.6', 'on')
		]),
		E('div', { 'style': 'flex:1;display:flex;align-items:center;justify-content:center;padding:4px 0;' },
			mkSvg(420, 328, '0 0 420 328',
				'<defs>' +
				'<filter id="ledGlow2" x="-100%" y="-100%" width="300%" height="300%">' +
				'<feGaussianBlur stdDeviation="3" result="b"/><feMerge><feMergeNode in="b"/><feMergeNode in="SourceGraphic"/></feMerge>' +
				'</filter>' +
				'</defs>' +
				'<image href="/luci-static/s3/rear.webp?v=10" x="0" y="0" width="420" height="328"/>' +
				'<rect x="130" y="102" width="160" height="92" rx="7" fill="#0f172a" stroke="rgba(148,163,184,0.35)" stroke-width="1"/>' +
				'<text x="210" y="126" text-anchor="middle" fill="#f8fafc" font-size="10.2" font-weight="700" font-family="sans-serif">SERCOMM S3 AC2100</text>' +
				'<text x="210" y="142" text-anchor="middle" fill="#94a3b8" font-size="8.4" font-family="sans-serif">OpenWrt 25.12.6 • MT7621AT</text>' +
				'<line x1="145" y1="153" x2="275" y2="153" stroke="rgba(148,163,184,0.25)" stroke-width="1"/>' +
				'<text x="210" y="168" text-anchor="middle" fill="#e2e8f0" font-size="8.8" font-weight="600" font-family="sans-serif">Wi-Fi: ETI1571D0 / _5G</text>' +
				'<text x="210" y="183" text-anchor="middle" fill="#38bdf8" font-size="8.8" font-weight="700" font-family="sans-serif">LAN: ' + lanIp + '</text>' +
				(ports.usb
					? '<rect x="162" y="263" width="19" height="40" rx="3" fill="rgba(6,182,212,0.24)" stroke="#06b6d4" stroke-width="2.5" filter="url(#ledGlow2)"/>'
					: '<circle cx="171.5" cy="283" r="2.8" fill="#475569" opacity="0.7"/>') +
				portJackGlow(217, ports.wan) +
				portJackGlow(255, ports.lan1) +
				portJackGlow(290.5, ports.lan2) +
				portJackGlow(325.5, ports.lan3) +
				portJackGlow(360, ports.lan4),
				318
			)
		),
		E('div', { 'class': 's3-leds' }, [
			portChip('USB3', ports.usb, true),
			portChip('WAN', ports.wan, false),
			portChip('LAN1', ports.lan1, false),
			portChip('LAN2', ports.lan2, false),
			portChip('LAN3', ports.lan3, false),
			portChip('LAN4', ports.lan4, false)
		])
	]);

	var panelsRow = E('div', { 'class': 's3-panels' }, [ frontCard, rearCard ]);

	// Storage Row with sleek metallic USB Pen SVG + live auto-shared Samba URL links
	var usbPenSvg =
		'<defs><linearGradient id="usbGrad" x1="0" y1="0" x2="1" y2="1"><stop offset="0%" stop-color="#0284c7"/><stop offset="100%" stop-color="#1e40af"/></linearGradient></defs>' +
		'<rect x="8" y="2" width="12" height="8" rx="1.5" fill="#cbd5e1"/>' +
		'<rect x="10.5" y="4.5" width="2.5" height="3" rx="0.5" fill="#475569"/>' +
		'<rect x="15" y="4.5" width="2.5" height="3" rx="0.5" fill="#475569"/>' +
		'<rect x="5" y="9" width="18" height="17" rx="3.5" fill="url(#usbGrad)" stroke="#38bdf8" stroke-width="0.8"/>' +
		'<circle cx="14" cy="18" r="2.2" fill="#e0f2fe"/>';

	var syncUsbBtn = function() {
		var b = E('button', {
			'type': 'button',
			'class': 's3-btn s3-btn-accent',
			'click': function() {
				b.disabled = true;
				b.textContent = _('Syncing...');
				callSyncUsb().then(function() {
					ui.addNotification(null, E('p', _('USB drives re-scanned and Samba shares updated.')), 'info');
					b.disabled = false;
					b.textContent = _('Refresh USB');
				}).catch(function() {
					b.disabled = false;
					b.textContent = _('Refresh USB');
				});
			}
		}, _('Refresh USB'));
		return b;
	};

	var storageCards = [];
	if (usbs.length === 0) {
		storageCards.push(E('div', { 'class': 's3-card', 'style': 'justify-content:center;gap:8px;' }, [
			E('div', { 'style': 'display:flex;align-items:center;gap:10px;' }, [
				mkSvg(28, 28, '0 0 28 28', usbPenSvg, false),
				E('div', { 'style': 'min-width:0;' }, [
					E('div', { 'style': 'font-weight:700;font-size:13px;' }, _('No USB Drive Mounted')),
					E('div', { 'style': 'font-size:11px;opacity:.72;' }, _('Auto-mounts exFAT, NTFS, FAT32, ext2/3/4, HFS+, ISO9660 → \\\\') + lanIp + '\\USB')
				])
			]),
			E('div', { 'style': 'display:flex;gap:6px;' }, [ syncUsbBtn() ])
		]));
	} else {
		usbs.forEach(function(u) {
			var modeTxt = u.readonly ? 'RO' : 'RW';
			var modeState = u.readonly ? 'warn' : 'on';
			var winUrl = u.samba_url || ('\\\\' + lanIp + '\\' + (u.samba_share || 'USB'));
			var smbUrl = u.smb_url || ('smb://' + lanIp + '/' + (u.samba_share || 'USB'));
			storageCards.push(E('div', { 'class': 's3-card' }, [
				E('div', { 'class': 's3-card-hd' }, [
					E('div', { 'style': 'display:flex;align-items:center;gap:7px;font-weight:700;font-size:13px;min-width:0;' }, [
						mkSvg(22, 22, '0 0 28 28', usbPenSvg, false),
						E('span', { 'style': 'overflow:hidden;text-overflow:ellipsis;white-space:nowrap;' }, u.label)
					]),
					pill((u.fstype || 'usb').toUpperCase() + ' • ' + modeTxt, modeState)
				]),
				E('div', { 'style': 'font-size:11px;opacity:.75;' },
					fmtKB(u.used_kb) + ' / ' + fmtKB(u.total_kb) + ' (' + fmtKB(u.avail_kb) + ' free) • ' + u.mount),
				miniBar(u.pct, 'linear-gradient(90deg,#06b6d4,#3b82f6)'),
				smbChip(winUrl, smbUrl)
			]));
		});
	}

	storageCards.push(E('div', { 'class': 's3-card' }, [
		E('div', { 'class': 's3-card-hd' }, [
			E('span', { 'style': 'font-weight:700;font-size:13px;' }, _('Internal Flash & ZRAM')),
			pill(fmtKB(ov.avail_kb) + ' free', 'on')
		]),
		E('div', { 'style': 'font-size:11.5px;opacity:.75;margin-top:4px;' },
			fmtKB(ov.used_kb) + ' / ' + fmtKB(ov.total_kb) + '  •  ZRAM: ' + fmtKB(zram.total_kb)),
		miniBar(ov.pct, 'linear-gradient(90deg,#6366f1,#8b5cf6)')
	]));

	var circ = 138.23;
	var dash = ((cpuPct / 100) * circ).toFixed(1);
	var cpuGaugeSvg =
		'<circle cx="28" cy="28" r="22" fill="none" stroke="rgba(148,163,184,0.18)" stroke-width="5"/>' +
		'<circle cx="28" cy="28" r="22" fill="none" stroke="' + cpuCol + '" stroke-width="5" stroke-linecap="round" ' +
		'stroke-dasharray="' + dash + ' ' + circ + '" transform="rotate(-90 28 28)"/>' +
		'<text x="28" y="31.5" text-anchor="middle" fill="' + cpuCol + '" font-size="11.5" font-weight="700" font-family="sans-serif">' + cpuPct + '%</text>';

	var memPct = Number(sys.mem_pct) || 0;
	var tempPill = tempC > 0 ? (tempC + '°C (' + (sys.temp_src || 'sensor') + ')') : ('Load ' + (sys.load1 || '0.00'));
	var tempState = (tempC >= 78 || cpuPct >= 55) ? 'warn' : 'on';
	storageCards.push(E('div', { 'class': 's3-card' }, [
		E('div', { 'class': 's3-card-hd' }, [
			E('span', { 'style': 'font-weight:700;font-size:13px;' }, _('CPU, Temp & RAM')),
			pill(tempPill, tempState)
		]),
		E('div', { 'style': 'display:flex;align-items:center;gap:12px;margin-top:4px;' }, [
			mkSvg(56, 56, '0 0 56 56', cpuGaugeSvg, false),
			E('div', { 'style': 'flex:1;min-width:0;' }, [
				E('div', { 'style': 'font-size:11.5px;font-weight:600;' }, 'MT7621AT 880MHz • Load ' + (sys.load1 || '0.00')),
				E('div', { 'style': 'font-size:11px;opacity:.75;margin-top:3px;' },
					'RAM: ' + fmtKB(sys.mem_used_kb) + ' / ' + fmtKB(sys.mem_total_kb) + ' (' + memPct + '%)'),
				miniBar(memPct, 'linear-gradient(90deg,' + cpuCol + ',#38bdf8)')
			])
		])
	]));

	var storageRow = E('div', { 'class': 's3-storage' }, storageCards);

	var wanText = (ports.wan && ports.wan.up)
		? ('Wired WAN' + (up.wan_ip ? (' • ' + up.wan_ip) : ''))
		: (up.wwan_ssid ? ('Extender: ' + up.wwan_ssid + (up.wwan_ip ? (' • ' + up.wwan_ip) : '')) : _('Ready for WAN or Wi-Fi Uplink'));
	if (up.usbwan_ip) wanText += ' • USB: ' + up.usbwan_ip;

	var pwRunning = !!xr.running;
	var pwBtn = E('button', {
		'class': pwRunning ? 's3-btn s3-btn-stop' : 's3-btn s3-btn-start',
		'click': function() {
			pwBtn.disabled = true;
			pwBtn.textContent = pwRunning ? _('Stopping...') : _('Starting...');
			callControlPW(pwRunning ? 'stop' : 'start').then(function() {
				ui.addNotification(null, E('p', pwRunning ? _('PassWall2 & Xray stopped.') : _('PassWall2 & Xray starting...')), 'info');
			});
		}
	}, pwRunning ? _('Stop PassWall2') : _('Start PassWall2'));

	var nasAuthTxt = (st.nas_guest_ok === 'yes') ? 'Guest Open' : (st.nas_users || 'user');
	var nasBody = [
		E('div', { 'style': 'font-size:11px;opacity:.75;margin:3px 0 6px;' },
			'SMB login: ' + nasAuthTxt + ' • VLC supported over SMB')
	];
	if (shares.length > 0) {
		shares.forEach(function(sh) {
			nasBody.push(smbChip(sh.url, sh.smb_url));
		});
	} else {
		nasBody.push(E('div', { 'style': 'font-size:10.5px;opacity:.65;margin-bottom:6px;' },
			_('Plug in a USB drive → auto-shared')));
	}

	var grid = E('div', { 'class': 's3-grid' }, [
		E('div', { 'class': 's3-card' }, [
			E('div', {}, [
				E('div', { 'class': 's3-card-hd' }, [
					E('strong', { 'style': 'font-size:12.5px;' }, _('AP & Wi-Fi')),
					pill((ports.wan && ports.wan.up) || up.wwan_ip || up.usbwan_ip ? 'Online' : 'Standby', (ports.wan && ports.wan.up) || up.wwan_ip || up.usbwan_ip ? 'on' : 'warn')
				]),
				E('div', { 'style': 'font-size:11px;opacity:.75;margin:4px 0 10px;' }, wanText)
			]),
			E('div', { 'style': 'display:flex;gap:5px;flex-wrap:wrap;' }, [
				linkPill(_('Scan / AP'), L.url('admin/network/apmode'), true),
				linkPill(_('Wireless'), L.url('admin/network/wireless'), false)
			])
		]),
		E('div', { 'class': 's3-card' }, [
			E('div', {}, [
				E('div', { 'class': 's3-card-hd' }, [
					E('strong', { 'style': 'font-size:12.5px;' }, _('PassWall2')),
					pill(pwRunning ? 'Running' : 'Stopped', pwRunning ? 'on' : 'off')
				]),
				E('div', { 'style': 'font-size:11px;opacity:.75;margin:4px 0 10px;' },
					'Node: ' + (pw2.node || 'None') + ' • Xray ' + (xr.version || ''))
			]),
			E('div', { 'style': 'display:flex;gap:5px;flex-wrap:wrap;' }, [
				pwBtn,
				linkPill(_('Settings'), L.url('admin/services/passwall2'), false),
				linkPill(_('Logs'), L.url('admin/status/passwall2'), false)
			])
		]),
		E('div', { 'class': 's3-card' }, [
			E('div', {}, [
				E('div', { 'class': 's3-card-hd' }, [
					E('strong', { 'style': 'font-size:12.5px;' }, _('Tailscale VPN')),
					pill((ts.ip && ts.ip.indexOf('100.') === 0) ? ts.ip : 'Need Login', (ts.ip && ts.ip.indexOf('100.') === 0) ? 'on' : 'warn')
				]),
				E('div', { 'style': 'font-size:11px;opacity:.75;margin:4px 0 10px;' }, _('Remote access to Router, NAS & Home LAN'))
			]),
			E('div', { 'style': 'display:flex;gap:5px;flex-wrap:wrap;' }, [
				linkPill(_('Open Tailscale'), L.url('admin/services/tailscale'), true)
			])
		]),
		E('div', { 'class': 's3-card' }, [
			E('div', {}, [
				E('div', { 'class': 's3-card-hd' }, [
					E('strong', { 'style': 'font-size:12.5px;' }, _('NAS & Media')),
					pill(shares.length ? (shares.length + ' Share' + (shares.length > 1 ? 's' : '')) : ((svcs.samba4) ? 'Ready' : 'Check'), svcs.samba4 ? 'on' : 'warn')
				])
			].concat(nasBody)),
			E('div', { 'style': 'display:flex;gap:5px;flex-wrap:wrap;margin-top:6px;' }, [
				linkPill(_('Password'), L.url('admin/services/naspassword'), true),
				linkPill(_('NAS & Media'), L.url('admin/services/s3media'), true),
				linkPill(_('Files'), L.url('admin/system/filemanager'), false)
			])
		]),
		E('div', { 'class': 's3-card' }, [
			E('div', {}, [
				E('div', { 'class': 's3-card-hd' }, [
					E('strong', { 'style': 'font-size:12.5px;' }, _('Net & Ports')),
					pill((svcs.open_ports || 0) + ' Open', 'on')
				]),
				E('div', { 'style': 'font-size:11px;opacity:.75;margin:4px 0 10px;' }, _('Inspect TCP/UDP ports, daemons & connections'))
			]),
			E('div', { 'style': 'display:flex;gap:5px;flex-wrap:wrap;' }, [
				linkPill(_('Inspector'), L.url('admin/status/netports'), true),
				linkPill(_('Traffic'), L.url('admin/services/nlbwmon'), false)
			])
		]),
		E('div', { 'class': 's3-card' }, [
			E('div', {}, [
				E('div', { 'class': 's3-card-hd' }, [
					E('strong', { 'style': 'font-size:12.5px;' }, _('Tools')),
					pill('Ready', 'on')
				]),
				E('div', { 'style': 'font-size:11px;opacity:.75;margin:4px 0 10px;' }, _('AdBlock, SQM QoS, Aria2 & Terminal'))
			]),
			E('div', { 'style': 'display:flex;gap:5px;flex-wrap:wrap;' }, [
				linkPill(_('AdBlock'), L.url('admin/services/adblock-fast'), false),
				linkPill(_('SQM'), L.url('admin/network/sqm'), false),
				linkPill(_('Aria2'), L.url('admin/services/aria2'), false),
				linkPill(_('Terminal'), L.url('admin/services/ttyd'), false)
			])
		])
	]);

	return [panelsRow, storageRow, grid];
}

return baseclass.extend({
	title: _('Sercomm S3 Control Center'),

	load: function() {
		return L.resolveDefault(callS3Hub(), {});
	},

	render: function(st) {
		var css = E('style', {},
			'.s3-wrap,.s3-wrap *{box-sizing:border-box;}' +
			'.s3-wrap{width:100%;max-width:100%;overflow:hidden;display:flex;flex-direction:column;gap:12px;}' +
			'.s3-panels{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,300px),1fr));gap:12px;width:100%;}' +
			'.s3-storage{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,215px),1fr));gap:9px;width:100%;}' +
			'.s3-grid{display:grid;grid-template-columns:repeat(6,minmax(0,1fr));gap:8px;width:100%;}' +
			'@media(max-width:1020px){.s3-grid{grid-template-columns:repeat(3,minmax(0,1fr));}}' +
			'@media(max-width:640px){.s3-grid{grid-template-columns:1fr;}}' +
			'.s3-card{min-width:0;max-width:100%;overflow:hidden;border-radius:14px;border:1px solid rgba(148,163,184,0.18);background:rgba(148,163,184,0.04);padding:10px 10px;display:flex;flex-direction:column;justify-content:space-between;}' +
			'.s3-card-hd{display:flex;justify-content:space-between;align-items:center;flex-wrap:wrap;gap:4px;margin-bottom:5px;}' +
			'.s3-btn{display:inline-flex;align-items:center;justify-content:center;height:24px;padding:0 8px;border-radius:7px;font-size:10.5px;font-weight:600;line-height:1;text-decoration:none;cursor:pointer;background:rgba(148,163,184,0.12);color:inherit;border:1px solid rgba(148,163,184,0.22);box-sizing:border-box;margin:0;white-space:nowrap;}' +
			'.s3-btn-accent{background:rgba(99,102,241,0.22);color:#a5b4fc;border-color:rgba(99,102,241,0.45);}' +
			'.s3-btn-stop{background:rgba(239,68,68,0.16);color:#fca5a5;border-color:rgba(239,68,68,0.45);}' +
			'.s3-btn-start{background:rgba(16,185,129,0.16);color:#6ee7b7;border-color:rgba(16,185,129,0.45);}' +
			'.s3-btn-copy{height:20px;padding:0 6px;font-size:9.5px;border-radius:5px;}' +
			'.s3-smb-row{display:flex;align-items:center;justify-content:space-between;gap:5px;margin-top:6px;padding:3px 6px;border-radius:7px;background:rgba(15,23,42,0.5);border:1px solid rgba(56,189,248,0.28);min-width:0;}' +
			'.s3-smb-url{font-family:monospace;font-size:10.5px;color:#38bdf8;text-decoration:none;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;min-width:0;}' +
			'.s3-smb-url:hover{text-decoration:underline;}' +
			'.s3-leds{display:flex;justify-content:center;gap:5px;flex-wrap:wrap;margin-top:8px;max-width:100%;}'
		);

		var body = E('div', { 'class': 's3-wrap' }, [css].concat(buildHubContent(st)));

		poll.add(function() {
			return L.resolveDefault(callS3Hub(), {}).then(function(nextSt) {
				if (!nextSt || !nextSt.ports) return;
				var nodes = buildHubContent(nextSt);
				while (body.children.length > 1) body.removeChild(body.lastChild);
				nodes.forEach(function(n) { body.appendChild(n); });
			});
		}, 5);

		return body;
	}
});
EOF_HUB

cat << 'EOF_NP' > /www/luci-static/resources/view/status/netports.js
'use strict';
'require view';
'require rpc';
'require ui';

var callGetPorts = rpc.declare({
	object: 'luci.s3hub',
	method: 'getPorts',
	expect: {}
});

var callNetDiag = rpc.declare({
	object: 'luci.s3hub',
	method: 'netDiag',
	expect: {}
});

function fmtBytes(b) {
	var n = Number(b) || 0;
	if (n >= 1073741824) return (n / 1073741824).toFixed(2) + ' GiB';
	if (n >= 1048576) return (n / 1048576).toFixed(1) + ' MiB';
	if (n >= 1024) return (n / 1024).toFixed(1) + ' KiB';
	return n + ' B';
}

function portExplain(port, proc) {
	var map = {
		'22': 'Dropbear SSH server (remote CLI & SCP file transfer)',
		'53': 'dnsmasq-full DNS resolver & PassWall2/AdBlock DNS filtering',
		'67': 'dnsmasq IPv4 DHCP server (assigns 192.168.1.x to LAN/Wi-Fi)',
		'80': 'uHTTPd web server hosting Argon LuCI UI (http://192.168.1.1)',
		'137': 'Samba4 NetBIOS Name Service (advertises SercommS3 on LAN)',
		'138': 'Samba4 NetBIOS Datagram Service (LAN workgroup browse)',
		'139': 'Samba4 legacy SMB over NetBIOS',
		'445': 'Samba4 SMB3 NAS file sharing (\\\\192.168.1.1\\USB & Tailscale)',
		'547': 'odhcpd DHCPv6 / IPv6 router advertisement server',
		'1070': 'PassWall2 / Xray local SOCKS5 proxy port',
		'3702': 'wsdd2 WS-Discovery (makes NAS appear in Windows 10/11 Network)',
		'5353': 'Avahi mDNS / Bonjour discovery (macOS & iPhone)',
		'5355': 'wsdd2 LLMNR local host name resolution',
		'6800': 'Aria2 JSON-RPC download manager API',
		'7681': 'ttyd Web Browser Terminal (Services -> Terminal)',
		'16720': 'uSteer 802.11k/v Wi-Fi roaming & band-steering daemon',
		'41641': 'Tailscale WireGuard peer-to-peer VPN tunnel'
	};
	if (map[port]) return map[port];
	if (proc && proc.indexOf('xray') !== -1) return 'Xray Core proxy / TPROXY listener';
	return 'Active local service socket (' + (proc || 'kernel') + ')';
}

return view.extend({
	load: function() {
		return L.resolveDefault(callGetPorts(), {});
	},

	render: function(data) {
		var list = data.listeners || [];
		var diagOut = E('span', { 'style': 'margin-left:10px;font-size:12px;' }, '');

		var diagBtn = E('button', {
			'class': 'cbi-button cbi-button-action',
			'click': function() {
				diagOut.textContent = _('Testing WAN & DNS...');
				callNetDiag().then(function(r) {
					diagOut.textContent = 'Internet (1.1.1.1): ' + (r.internet ? 'OK' : 'Offline') + '  |  DNS (google.com): ' + (r.dns ? 'OK' : 'Failed');
				});
			}
		}, _('Run Live Internet & DNS Check'));

		var tbl = E('table', { 'class': 'table' }, [
			E('tr', { 'class': 'tr table-titles' }, [
				E('th', { 'class': 'th' }, _('Port')),
				E('th', { 'class': 'th' }, _('Proto')),
				E('th', { 'class': 'th' }, _('Bind IP')),
				E('th', { 'class': 'th' }, _('Process')),
				E('th', { 'class': 'th' }, _('What It Does'))
			])
		]);

		list.forEach(function(item) {
			tbl.appendChild(E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, E('strong', {}, item.port)),
				E('td', { 'class': 'td' }, item.proto.toUpperCase()),
				E('td', { 'class': 'td' }, E('code', {}, item.addr)),
				E('td', { 'class': 'td' }, item.proc || '-'),
				E('td', { 'class': 'td' }, portExplain(item.port, item.proc))
			]));
		});

		var card = 'padding:12px 14px;border-radius:10px;border:1px solid rgba(148,163,184,0.22);background:rgba(148,163,184,0.05);';

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Network Analysis & Port Inspector')),
			E('div', { 'class': 'cbi-map-descr' }, _('Live summary of interfaces, traffic counters, Wi-Fi clients, and every open TCP/UDP port on your Sercomm S3.')),
			E('div', { 'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:10px;margin:12px 0;' }, [
				E('div', { 'style': card }, [
					E('div', { 'style': 'font-size:11px;opacity:.7;' }, _('LAN & Gateway')),
					E('strong', {}, data.lan_ip || '192.168.1.1'),
					E('div', { 'style': 'font-size:11.5px;opacity:.75;margin-top:3px;' }, 'WAN IP: ' + (data.wan_ip || 'Disconnected') + ' | GW: ' + (data.gateway || 'None'))
				]),
				E('div', { 'style': card }, [
					E('div', { 'style': 'font-size:11px;opacity:.7;' }, _('Traffic Counters')),
					E('strong', {}, 'WAN RX: ' + fmtBytes(data.wan_rx) + ' / TX: ' + fmtBytes(data.wan_tx)),
					E('div', { 'style': 'font-size:11.5px;opacity:.75;margin-top:3px;' }, 'LAN RX: ' + fmtBytes(data.lan_rx) + ' / TX: ' + fmtBytes(data.lan_tx))
				]),
				E('div', { 'style': card }, [
					E('div', { 'style': 'font-size:11px;opacity:.7;' }, _('Active Connections & Wi-Fi')),
					E('strong', {}, (data.conntrack || 0) + ' NAT Sessions'),
					E('div', { 'style': 'font-size:11.5px;opacity:.75;margin-top:3px;' }, '2.4G Clients: ' + (data.wifi2g_clients || 0) + ' | 5G Clients: ' + (data.wifi5g_clients || 0))
				]),
				E('div', { 'style': card }, [
					E('div', { 'style': 'font-size:11px;opacity:.7;' }, _('Tailscale VPN IP')),
					E('strong', {}, data.ts_ip || 'Not connected'),
					E('div', { 'style': 'font-size:11.5px;opacity:.75;margin-top:3px;' }, list.length + ' Listening Sockets')
				])
			]),
			E('div', { 'style': 'margin:10px 0 14px;' }, [ diagBtn, diagOut ]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('All Listening TCP & UDP Ports')),
				tbl
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});

EOF_NP

cat << 'EOF_AP' > /www/luci-static/resources/view/network/apmode.js
'use strict';
'require view';
'require rpc';
'require ui';

var callS3Hub = rpc.declare({
	object: 'luci.s3hub',
	method: 'getStatus',
	expect: {}
});

var callStartScan = rpc.declare({
	object: 'luci.s3hub',
	method: 'startScan',
	params: [ 'band' ],
	expect: {}
});

var callGetScan = rpc.declare({
	object: 'luci.s3hub',
	method: 'getScan',
	expect: {}
});

var callConnectRep = rpc.declare({
	object: 'luci.s3hub',
	method: 'connectRepeater',
	params: [ 'device', 'ssid', 'channel', 'encryption', 'key' ],
	expect: {}
});

var callDisconnectRep = rpc.declare({
	object: 'luci.s3hub',
	method: 'disconnectRepeater',
	expect: {}
});

return view.extend({
	load: function() {
		return L.resolveDefault(callS3Hub(), {});
	},

	render: function(st) {
		var ports = st.ports || {};
		var up = st.uplink || {};
		var wanUp = !!(ports.wan && ports.wan.up);

		if (!up.extender_available) {
			return E('div', { 'class': 'cbi-map' }, [
				E('h2', {}, _('Wired AP Mode')),
				E('div', { 'class': 'cbi-map-descr' }, _('Wired access point mode remains available through the WAN port.')),
				E('div', { 'class': 'cbi-section', 'style': 'padding:14px;border-radius:10px;' }, [
					E('strong', {}, wanUp ? _('WAN cable connected') : _('No WAN cable detected')),
					E('p', { 'style': 'margin:8px 0 0;' }, _('Wireless repeater scanning and connection are disabled because Travelmate was removed to free storage.'))
				])
			]);
		}

		var listBox = E('div', { 'style': 'margin-top:12px;' },
			E('em', { 'style': 'opacity:0.75;' }, _('Tip: Scan 5 GHz first if your PC/phone is connected on 2.4 GHz (ETI1571D0) so your Wi-Fi stays connected while scanning.'))
		);

		function openConnectModal(net) {
			var keyIn = E('input', { 'type': 'password', 'class': 'cbi-input-text', 'placeholder': _('Enter Wi-Fi password'), 'style': 'width:100%;margin-top:6px;' });
			var body = [
				E('div', { 'style': 'margin-bottom:8px;' }, [
					E('strong', {}, net.ssid),
					E('div', { 'style': 'font-size:12px;opacity:0.8;' }, net.band + ' • Ch ' + net.channel + ' • ' + net.signal + ' dBm • ' + net.encryption)
				])
			];
			if (net.encryption !== 'none') {
				body.push(E('label', {}, _('Wi-Fi Password:')));
				body.push(keyIn);
			}
			body.push(E('div', { 'class': 'right', 'style': 'margin-top:14px;display:flex;gap:8px;justify-content:flex-end;' }, [
				E('button', { 'class': 'cbi-button', 'click': ui.hideModal }, _('Cancel')),
				E('button', {
					'class': 'cbi-button cbi-button-apply',
					'click': function() {
						ui.hideModal();
						ui.showModal(_('Connecting...'), [ E('p', { 'class': 'spinning' }, _('Connecting to ') + net.ssid + _(' and keeping ETI1571D0 AP active...')) ]);
						callConnectRep(net.radio, net.ssid, net.channel || 'auto', net.encryption, keyIn.value || '').then(function(res) {
							ui.hideModal();
							if (res && res.ok) {
								ui.addNotification(null, E('p', _('Connecting repeater to ') + net.ssid + _('. Refreshing status...')), 'info');
								setTimeout(function() { window.location.reload(); }, 5000);
							} else {
								ui.addNotification(null, E('p', (res && res.error) || _('Connection failed')), 'error');
							}
						}).catch(function(err) {
							ui.hideModal();
							ui.addNotification(null, E('p', _('Request sent; router is applying Wi-Fi settings. Refresh in a few seconds.')), 'info');
						});
					}
				}, _('Connect & Extend'))
			]));
			ui.showModal(_('Connect to Wi-Fi Network'), body);
		}

		function renderNetworks(nets) {
			nets.sort(function(a, b) { return b.signal - a.signal; });
			listBox.innerHTML = '';
			if (!nets.length) {
				listBox.appendChild(E('p', {}, _('No Wi-Fi networks found. Try scanning again.')));
				return;
			}
			var tbl = E('table', { 'class': 'table', 'style': 'min-width:480px;' }, [
				E('tr', { 'class': 'tr table-titles' }, [
					E('th', { 'class': 'th' }, _('Wi-Fi Name (SSID)')),
					E('th', { 'class': 'th' }, _('Band / Ch')),
					E('th', { 'class': 'th' }, _('Signal')),
					E('th', { 'class': 'th' }, _('Security')),
					E('th', { 'class': 'th right' }, _('Action'))
				])
			]);
			nets.forEach(function(n) {
				tbl.appendChild(E('tr', { 'class': 'tr' }, [
					E('td', { 'class': 'td' }, E('strong', {}, n.ssid)),
					E('td', { 'class': 'td' }, n.band + ' (Ch ' + n.channel + ')'),
					E('td', { 'class': 'td' }, n.signal + ' dBm'),
					E('td', { 'class': 'td' }, n.encryption),
					E('td', { 'class': 'td right' }, E('button', {
						'class': 'cbi-button cbi-button-apply',
						'click': function() { openConnectModal(n); }
					}, _('Connect')))
				]));
			});
			listBox.appendChild(E('div', { 'style': 'overflow-x:auto;max-width:100%;' }, tbl));
		}

		function pollScanResult(attempt) {
			if (attempt > 14) {
				listBox.innerHTML = '';
				listBox.appendChild(E('p', { 'style': 'color:#f59e0b;' }, _('Scan timed out. Please try scanning again.')));
				return;
			}
			L.resolveDefault(callGetScan(), null).then(function(res) {
				if (res && res.done === 1) {
					renderNetworks(res.networks || []);
				} else {
					setTimeout(function() { pollScanResult(attempt + 1); }, 1000);
				}
			}).catch(function() {
				setTimeout(function() { pollScanResult(attempt + 1); }, 1200);
			});
		}

		function doScan(band) {
			listBox.innerHTML = '';
			listBox.appendChild(E('p', { 'class': 'spinning' }, _('Scanning Wi-Fi (' + band.toUpperCase() + ')... please wait 3-5 seconds')));
			callStartScan(band).then(function() {
				setTimeout(function() { pollScanResult(1); }, 1800);
			}).catch(function(err) {
				listBox.innerHTML = '';
				listBox.appendChild(E('p', { 'style': 'color:#ef4444;' }, _('Could not start Wi-Fi scan: ') + (err && err.message ? err.message : 'RPC error')));
			});
		}

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('AP & Wireless Repeater Mode')),
			E('div', { 'class': 'cbi-map-descr' }, _('Plug an Ethernet cable into the WAN port for automatic Wired AP + PassWall2 mode, OR scan and connect to a nearby Wi-Fi below to use Sercomm S3 as a Wireless Extender + PassWall2.')),
			E('div', { 'class': 'cbi-section', 'style': 'padding:14px;border-radius:10px;' }, [
				E('h3', {}, _('Current Connection Mode')),
				E('div', { 'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(240px,1fr));gap:10px;' }, [
					E('div', { 'style': 'padding:10px;border-radius:8px;border:1px solid rgba(59,130,246,0.35);background:rgba(59,130,246,0.06);' }, [
						E('strong', {}, _('1. Wired WAN Port')),
						E('div', { 'style': 'font-size:12px;margin-top:4px;' }, wanUp ? (_('Cable Connected') + (up.wan_ip ? (' • IP: ' + up.wan_ip) : ' • Getting DHCP...')) : _('No cable plugged into WAN port'))
					]),
					E('div', { 'style': 'padding:10px;border-radius:8px;border:1px solid rgba(16,185,129,0.35);background:rgba(16,185,129,0.06);' }, [
						E('strong', {}, _('2. Wireless Extender (WWAN)')),
						E('div', { 'style': 'font-size:12px;margin-top:4px;' }, up.wwan_ssid ? (_('Target: ') + up.wwan_ssid + (up.wwan_ip ? (' • IP: ' + up.wwan_ip) : ' • Connecting...')) : _('Not connected to an upstream Wi-Fi'))
					])
				])
			]),
			E('div', { 'class': 'cbi-section', 'style': 'padding:14px;border-radius:10px;' }, [
				E('h3', {}, _('Scan & Connect Upstream Wi-Fi (Extender Mode)')),
				E('div', { 'style': 'display:flex;gap:8px;flex-wrap:wrap;' }, [
					E('button', { 'class': 'cbi-button cbi-button-action', 'click': function() { doScan('5g'); } }, _('Scan 5 GHz Wi-Fi')),
					E('button', { 'class': 'cbi-button cbi-button-action', 'click': function() { doScan('2g'); } }, _('Scan 2.4 GHz Wi-Fi')),
					E('button', { 'class': 'cbi-button', 'click': function() { doScan('all'); } }, _('Scan Both Bands')),
					E('button', {
						'class': 'cbi-button cbi-button-remove',
						'click': function() {
							callDisconnectRep().then(function() {
								ui.addNotification(null, E('p', _('Wi-Fi Repeater disconnected.')), 'info');
								setTimeout(function() { window.location.reload(); }, 1500);
							});
						}
					}, _('Disconnect Repeater'))
				]),
				listBox
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});

EOF_AP

cat << 'EOF_PW' > /www/luci-static/resources/view/status/passwall.js
'use strict';
'require view';
'require rpc';
'require ui';

var callS3Hub = rpc.declare({
	object: 'luci.s3hub',
	method: 'getStatus',
	expect: {}
});

var callControlPW = rpc.declare({
	object: 'luci.s3hub',
	method: 'controlPasswall',
	params: [ 'action' ],
	expect: {}
});

function pill(txt, ok) {
	return E('span', {
		'style': 'padding:3px 10px;border-radius:999px;font-size:11.5px;font-weight:700;background:' +
			(ok ? 'rgba(16,185,129,0.16);color:#059669;' : 'rgba(239,68,68,0.16);color:#dc2626;')
	}, txt);
}

return view.extend({
	load: function() {
		return L.resolveDefault(callS3Hub(), {});
	},

	render: function(st) {
		var svcs = st.services || {};
		var pw2 = svcs.passwall2 || {};
		var xr = svcs.xray || {};

		var stopBtn = E('button', {
			'class': 'cbi-button cbi-button-remove',
			'style': 'margin-right:8px;',
			'click': function() {
				callControlPW('stop').then(function() {
					ui.addNotification(null, E('p', _('PassWall2 and Xray Core have been stopped.')), 'info');
					setTimeout(function() { window.location.reload(); }, 800);
				});
			}
		}, _('Stop PassWall2 & Xray Core'));

		var startBtn = E('button', {
			'class': 'cbi-button cbi-button-apply',
			'style': 'margin-right:8px;',
			'click': function() {
				callControlPW('start').then(function() {
					ui.addNotification(null, E('p', _('PassWall2 starting...')), 'info');
					setTimeout(function() { window.location.reload(); }, 1500);
				});
			}
		}, _('Start PassWall2'));

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('PassWall2 & Xray Control')),
			E('div', { 'class': 'cbi-map-descr' }, _('Start or force-stop PassWall2 + Xray Core, and view live status and logs.')),
			E('div', { 'style': 'margin:12px 0;' }, [
				startBtn,
				stopBtn,
				E('a', { 'class': 'cbi-button cbi-button-action', 'href': L.url('admin/services/passwall2') }, _('Open PassWall2 Settings'))
			]),
			E('div', { 'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(280px,1fr));gap:12px;margin:14px 0;' }, [
				E('div', { 'class': 'cbi-section', 'style': 'padding:14px;border-radius:10px;margin:0;' }, [
					E('div', { 'style': 'display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;' }, [
						E('strong', { 'style': 'font-size:14px;' }, 'PassWall2'),
						pill(pw2.enabled ? _('Running') : _('Stopped'), !!pw2.enabled)
					]),
					E('div', { 'style': 'font-size:12px;' }, [
						E('div', {}, _('Active Node: ') + (pw2.node || 'None')),
						E('div', {}, _('GeoIP / Geosite / Geoview: Ready'))
					])
				]),
				E('div', { 'class': 'cbi-section', 'style': 'padding:14px;border-radius:10px;margin:0;' }, [
					E('div', { 'style': 'display:flex;justify-content:space-between;align-items:center;margin-bottom:8px;' }, [
						E('strong', { 'style': 'font-size:14px;' }, 'Xray Core & Kernel'),
						pill(xr.running ? _('Xray Running') : _('Stopped'), !!xr.running)
					]),
					E('div', { 'style': 'font-size:12px;' }, [
						E('div', {}, 'Xray Version: ' + (xr.version || '26.11.9')),
						E('div', {}, 'kmod-nft-tproxy: ' + (svcs.nft_tproxy ? 'Loaded' : 'On-Demand') + ' | kmod-nft-socket: ' + (svcs.nft_socket ? 'Loaded' : 'On-Demand'))
					])
				])
			]),
			E('div', { 'class': 'cbi-section' }, [
				E('h3', {}, _('PassWall2 Recent Log')),
				E('pre', { 'style': 'max-height:220px;overflow:auto;padding:10px;border-radius:8px;background:rgba(15,23,42,0.06);font-size:11.5px;' }, svcs.pw2_log || '')
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});

EOF_PW

cat << 'EOF_NAS' > /www/luci-static/resources/view/services/naspassword.js
'use strict';
'require view';
'require rpc';
'require ui';

var callGetUsers = rpc.declare({
	object: 'luci.s3hub',
	method: 'getSambaUsers',
	expect: {}
});

var callSetUser = rpc.declare({
	object: 'luci.s3hub',
	method: 'setSambaUser',
	params: [ 'username', 'password', 'require_auth' ],
	expect: {}
});

var callDelUser = rpc.declare({
	object: 'luci.s3hub',
	method: 'delSambaUser',
	params: [ 'username' ],
	expect: {}
});

return view.extend({
	load: function() {
		return L.resolveDefault(callGetUsers(), {});
	},

	render: function(info) {
		var users = info.users || [];
		var guestOk = (info.guest_ok || 'yes') === 'yes';

		var userInput = E('input', { 'type': 'text', 'class': 'cbi-input-text', 'placeholder': 'e.g. user', 'value': 'user' });
		var passInput = E('input', { 'type': 'password', 'class': 'cbi-input-text', 'placeholder': 'Enter strong NAS password' });
		var authCheck = E('input', { 'type': 'checkbox', 'checked': true });
		var msgBox = E('div', { 'style': 'margin-top:10px;' });

		var saveBtn = E('button', {
			'class': 'cbi-button cbi-button-apply',
			'click': function() {
				var u = userInput.value.trim();
				var p = passInput.value;
				var req = authCheck.checked ? 1 : 0;
				if (!u || !p) {
					ui.addNotification(null, E('p', _('Please enter both username and password.')), 'warning');
					return;
				}
				callSetUser(u, p, req).then(function(res) {
					if (res && res.ok) {
						ui.addNotification(null, E('p', _('NAS password saved for ') + u + _(' and Samba restarted.')), 'info');
						window.location.reload();
					} else {
						ui.addNotification(null, E('p', (res && res.error) || _('Failed to set NAS password.')), 'error');
					}
				});
			}
		}, _('Save NAS User & Password'));

		var userRows = users.length ? users.map(function(u) {
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, E('strong', {}, u)),
				E('td', { 'class': 'td' }, _('Configured in Samba')),
				E('td', { 'class': 'td right' }, [
					E('button', {
						'class': 'cbi-button cbi-button-remove',
						'click': function() {
							callDelUser(u).then(function() { window.location.reload(); });
						}
					}, _('Remove'))
				])
			]);
		}) : [ E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', 'colspan': 3 }, _('No NAS password users yet (Guest access is currently open).')) ]) ];

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Samba NAS Password Manager')),
			E('div', { 'class': 'cbi-map-descr' }, _('Create a username and password for the USB Samba share (initial login may be user / user). VLC can play media directly from the Samba share.')),
			E('div', { 'class': 'cbi-section', 'style': 'padding:16px;border-radius:10px;' }, [
				E('h3', {}, _('Add or Update NAS User')),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('NAS Username')),
					E('div', { 'class': 'cbi-value-field' }, userInput)
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('NAS Password')),
					E('div', { 'class': 'cbi-value-field' }, passInput)
				]),
				E('div', { 'class': 'cbi-value' }, [
					E('label', { 'class': 'cbi-value-title' }, _('Require Password (Disable Guest)')),
					E('div', { 'class': 'cbi-value-field' }, [ authCheck, ' ', _('Recommended for Windows 11 & Tailscale security') ])
				]),
				E('div', { 'style': 'margin-top:12px;' }, saveBtn),
				msgBox
			]),
			E('div', { 'class': 'cbi-section', 'style': 'padding:16px;border-radius:10px;' }, [
				E('h3', {}, _('Current NAS Users') + ' (' + (guestOk ? _('Guest Open') : _('Password Required')) + ')'),
				E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Username')),
						E('th', { 'class': 'th' }, _('Status')),
						E('th', { 'class': 'th right' }, _('Action'))
					])
				].concat(userRows))
			])
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});

EOF_NAS

cat << 'EOF_MEDIA' > /www/luci-static/resources/view/services/s3media.js
'use strict';
'require view';
'require rpc';
'require ui';

var callS3Status = rpc.declare({
	object: 'luci.s3hub',
	method: 'getStatus',
	expect: {}
});

var callSyncUsb = rpc.declare({
	object: 'luci.s3hub',
	method: 'syncUsb',
	expect: {}
});

return view.extend({
	load: function() {
		return callS3Status();
	},

	render: function(st) {
		if (!st || !Array.isArray(st.usb_mounts) || !Array.isArray(st.samba_shares))
			return E('div', { 'class': 'alert-message error' }, _('Could not load NAS status from the router.'));

		var mounts = st.usb_mounts || [];
		var shares = st.samba_shares || [];
		var tailIp = st.tailscale_ip || '';
		var serverIp = st.lan_ip || '192.168.1.1';
		var fileManager = E('a', {
			'class': 'cbi-button cbi-button-action',
			'href': L.url('admin/system/filemanager')
		}, _('Browse files'));
		var primaryShare = null;
		for (var i = 0; i < shares.length; i++) {
			if (shares[i].name === 'USB') {
				primaryShare = shares[i];
				break;
			}
		}
		if (!primaryShare && shares.length)
			primaryShare = shares[0];
		var vlcLink = primaryShare && primaryShare.smb_url ? E('a', {
			'class': 'cbi-button',
			'href': primaryShare.smb_url,
			'target': '_blank',
			'rel': 'noopener'
		}, _('Open SMB in VLC')) : null;
		var refresh = E('button', {
			'class': 'cbi-button',
			'click': function() {
				callSyncUsb().then(function(res) {
					if (!res || !res.ok) {
						ui.addNotification(null, E('p', (res && res.error) || _('USB share refresh failed.')), 'error');
						return;
					}
					window.location.reload();
				}).catch(function(err) {
					ui.addNotification(null, E('p', _('USB refresh failed: ') + (err && err.message || 'RPC error')), 'error');
				});
			}
		}, _('Refresh USB shares'));
		var actionButtons = [ fileManager ];
		if (vlcLink)
			actionButtons.push(vlcLink);
		actionButtons.push(refresh);

		var shareRows = shares.length ? shares.map(function(share) {
			var remotePath = tailIp ? ('\\\\' + tailIp + '\\' + share.name) : share.url;
			var localPath = share.url || ('\\\\' + serverIp + '\\' + share.name);
			var content = [
				E('strong', {}, share.name),
				E('div', { 'style': 'font:12px monospace;overflow-wrap:anywhere;margin-top:6px;' }, _('LAN: ') + localPath),
			];
			if (tailIp)
				content.push(E('div', { 'style': 'font:12px monospace;overflow-wrap:anywhere;margin-top:4px;' }, _('Tailscale: ') + remotePath));
			content.push(E('div', { 'style': 'font-size:12px;opacity:.72;margin-top:4px;' }, _('Mounted at ') + share.path));
			return E('div', { 'class': 'cbi-section', 'style': 'padding:12px;border-radius:10px;' }, content);
		}) : [ E('p', {}, _('No Samba shares are currently configured. Plug in a supported USB storage device, then refresh.')) ];

		var driveRows = mounts.length ? mounts.map(function(drive) {
			var path = tailIp ? ('\\\\' + tailIp + '\\' + drive.samba_share) : drive.samba_url;
			var size = Math.round((Number(drive.total_kb) || 0) / 1048576 * 10) / 10;
			return E('tr', { 'class': 'tr' }, [
				E('td', { 'class': 'td' }, E('strong', {}, drive.label || drive.device)),
				E('td', { 'class': 'td' }, drive.fstype || _('Unknown')),
				E('td', { 'class': 'td' }, size + ' GiB'),
				E('td', { 'class': 'td' }, Number(drive.readonly) ? _('Read only') : _('Read / write')),
				E('td', { 'class': 'td', 'style': 'font:12px monospace;overflow-wrap:anywhere;' }, path)
			]);
		}) : [ E('tr', { 'class': 'tr' }, [ E('td', { 'class': 'td', 'colspan': 5 }, _('No USB storage is mounted.')) ]) ];

		return E('div', { 'class': 'cbi-map' }, [
			E('h2', {}, _('Sercomm S3 NAS & Media')),
			E('div', { 'class': 'cbi-map-descr' }, _('Browse USB storage through Samba or stream it to DLNA-compatible players. USB volumes are auto-mounted and shared when supported.')),
			E('div', { 'class': 'cbi-section', 'style': 'display:flex;gap:8px;flex-wrap:wrap;padding:12px;border-radius:10px;' }, actionButtons),
			E('div', { 'class': 'cbi-section', 'style': 'padding:12px;border-radius:10px;' }, [
				E('h3', {}, _('Mounted USB storage')),
				E('div', { 'style': 'overflow-x:auto;' }, E('table', { 'class': 'table' }, [
					E('tr', { 'class': 'tr table-titles' }, [
						E('th', { 'class': 'th' }, _('Drive')),
						E('th', { 'class': 'th' }, _('Filesystem')),
						E('th', { 'class': 'th' }, _('Capacity')),
						E('th', { 'class': 'th' }, _('Access')),
						E('th', { 'class': 'th' }, _('SMB path'))
					])
				].concat(driveRows)))
			]),
			E('div', { 'class': 'cbi-section', 'style': 'padding:12px;border-radius:10px;' }, [
				E('h3', {}, _('Samba shares')),
				E('div', { 'style': 'display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,260px),1fr));gap:8px;' }, shareRows)
			]),
			E('p', { 'style': 'font-size:12px;opacity:.75;' }, tailIp
				? _('Remote SMB uses the Tailscale address shown above. Open VLC and use Media → Open Network Stream with the smb:// address if the button is not handled by your browser.')
				: _('Tailscale is not connected. Log in to Tailscale to show remote SMB links here.')),
			E('p', { 'style': 'font-size:12px;opacity:.75;' }, _('MiniDLNA shares indexed USB media with DLNA-compatible TVs and apps. VLC can also open the Samba share directly; the router does not transcode media.'))
		]);
	},

	handleSaveApply: null,
	handleSave: null,
	handleReset: null
});
EOF_MEDIA

rm -f /www/luci-static/resources/view/services/s3player.js
sed -i '\|^/www/luci-static/resources/view/services/s3player.js$|d' /etc/sysupgrade.conf 2>/dev/null || true

rm -f /etc/hotplug.d/iface/95-s3-wan-ap
sed -i '\|^/etc/hotplug.d/iface/95-s3-wan-ap$|d' /etc/sysupgrade.conf 2>/dev/null || true

for keep_path in \
	/usr/libexec/rpcd/luci.s3hub \
	/usr/share/rpcd/acl.d/luci-app-s3hub.json \
	/usr/share/luci/menu.d/luci-app-s3hub.json \
	/www/luci-static/resources/view/status/include/05_s3_hub.js \
	/www/luci-static/resources/view/status/netports.js \
	/www/luci-static/resources/view/network/apmode.js \
	/www/luci-static/resources/view/status/passwall.js \
	/www/luci-static/resources/view/services/naspassword.js \
	/www/luci-static/resources/view/services/s3media.js \
	/www/luci-static/s3 \
	/etc/hotplug.d/block/20-s3-usb \
	/etc/hotplug.d/net/20-s3-usbnet \
	/usr/sbin/s3-usb-sync \
	/usr/sbin/s3-usb-swap \
	/usr/sbin/s3-cpu-boost \
	/etc/sysctl.d/99-s3-boost.conf; do
	grep -qxF "$keep_path" /etc/sysupgrade.conf || printf '%s\n' "$keep_path" >> /etc/sysupgrade.conf
done

rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache/*
/usr/sbin/s3-cpu-boost
/usr/sbin/s3-usb-sync
/usr/sbin/s3-usb-swap start
/etc/init.d/rpcd restart
/etc/init.d/uhttpd restart
if [ "$PRESERVE_SETTINGS" = "1" ] && [ "$WIFI_CONFIG_CHANGED" = "0" ]; then
	echo "Existing Wi-Fi and proxy configuration preserved."
else
	wifi reload
fi
echo "DONE! Open http://192.168.1.1 (root / blank initially). NAS share: \\\\192.168.1.1\\USB (user / user)"
