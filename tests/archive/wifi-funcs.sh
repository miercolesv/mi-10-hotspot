FW_MNT=/vendor/firmware_mnt
HOSTAPD_CONF=/var/run/mi10-hostapd.conf

. /lib/mi10/functions.sh

find_part() {
	# block device whose GPT partition name is $1
	for u in /sys/class/block/*/uevent; do
		grep -qx "PARTNAME=$1" "$u" && { basename "$(dirname "$u")"; return 0; }
	done
	return 1
}

mount_firmware() {
	grep -q " $FW_MNT " /proc/mounts && return 0
	dev=$(find_part modem) || { kmsg "wifi: no 'modem' partition found"; return 1; }
	[ -b "/dev/$dev" ] || mknod "/dev/$dev" b $(tr ':' ' ' < "/sys/class/block/$dev/dev")
	mkdir -p "$FW_MNT"
	mount -t vfat -o ro,shortname=lower "/dev/$dev" "$FW_MNT" ||
		{ kmsg "wifi: mounting /dev/$dev read-only failed"; return 1; }
	kmsg "wifi: modem partition /dev/$dev mounted read-only at $FW_MNT"
	# this board's driver uses the "qca6390/" prefix (qcom,converged-dt)
	kmsg "wifi: firmware present: $(cd "$FW_MNT/image" && ls qca6390 2>/dev/null | sed 's|^|qca6390/|' | tr '\n' ' ')"
}

write_mac_file() {
	f=/lib/firmware/wlan/qca_cld/wlan_mac.bin
	[ -f "$f" ] && return 0
	serial=$(sed -n 's/.*androidboot.serialno=\([^ ]*\).*/\1/p' /proc/cmdline)
	h=$(echo "wlan-${serial:-mi10}" | md5sum | cut -c1-10 | tr 'a-f' 'A-F')
	{
		# first octets 02/06/0A/0E: locally administered, unicast
		i=0
		for p in 02 06 0A 0E; do echo "Intf${i}MacAddress=${p}${h}"; i=$((i + 1)); done
		echo END
	} > "$f"
	kmsg "wifi: wrote $f (locally administered MACs)"
}

load_driver() {
	[ -d /sys/class/net/wlan0 ] && return 0
	[ -c /dev/wlan ] || { kmsg "wifi: /dev/wlan missing (qcacld not built in?)"; return 1; }
	pidof qrtr-ns >/dev/null || kmsg "wifi: WARNING qrtr-ns is not running; firmware handshake will time out"
	# Android (init.target.rc, post-fs-data) writes fs_ready=1 once the
	# firmware is reachable: the chip boots once in calibration mode, and
	# the driver load below waits for that calibration to complete.
	for f in /sys/devices/platform/soc/*.qcom,cnss-qca6390/fs_ready; do
		[ -w "$f" ] || continue
		echo 1 > "$f" && kmsg "wifi: cold boot calibration requested ($f)"
	done
	kmsg "wifi: loading driver (ON > /dev/wlan)"
	# The write blocks until the firmware reports ready, and fails with
	# EINVAL if it never does (about 40 s).
	if ! echo ON 2>/dev/null > /dev/wlan; then
		kmsg "wifi: driver load FAILED (no 'FW ready' from the firmware; see dmesg | grep cnss)"
		return 1
	fi
	i=0
	while [ ! -d /sys/class/net/wlan0 ] && [ $i -lt 40 ]; do sleep 1; i=$((i + 1)); done
	[ -d /sys/class/net/wlan0 ] || { kmsg "wifi: wlan0 did not appear after ${i}s"; return 1; }
	kmsg "wifi: wlan0 up after ${i}s"
}

write_hostapd_conf() {
	SSID=Mi10-Hotspot PSK= COUNTRY=XX BAND=2g CHANNEL=
	[ -f /etc/mi10/wifi.conf ] && . /etc/mi10/wifi.conf
	[ ${#PSK} -ge 8 ] || { kmsg "wifi: PSK in /etc/mi10/wifi.conf missing or shorter than 8"; return 1; }
	{
		# no bridge=: hostapd then reads the WPA handshake (EAPOL) from
		# wlan0 itself; netifd gives wlan0 192.168.78.1 (network "lan")
		echo "interface=wlan0"
		echo "driver=nl80211"
		echo "ctrl_interface=/var/run/hostapd"
		echo "ssid=$SSID"
		echo "country_code=$COUNTRY"
		echo "ieee80211d=1"
		echo "wmm_enabled=1"
		echo "ieee80211n=1"
		if [ "$BAND" = 5g ]; then
			echo "hw_mode=a"
			echo "channel=${CHANNEL:-36}"
			echo "ht_capab=[HT40+][SHORT-GI-20][SHORT-GI-40]"
			echo "ieee80211ac=1"
			echo "vht_oper_chwidth=1"
			echo "vht_oper_centr_freq_seg0_idx=$(( ${CHANNEL:-36} + 6 ))"
		else
			echo "hw_mode=g"
			echo "channel=${CHANNEL:-6}"
			echo "ht_capab=[SHORT-GI-20]"
		fi
		echo "auth_algs=1"
		echo "wpa=2"
		echo "wpa_key_mgmt=WPA-PSK"
		echo "rsn_pairwise=CCMP"
		echo "wpa_passphrase=$PSK"
	} > "$HOSTAPD_CONF"
	chmod 600 "$HOSTAPD_CONF"
	kmsg "wifi: hostapd config: ssid '$SSID', band $BAND, country $COUNTRY"
}

