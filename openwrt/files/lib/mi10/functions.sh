# Shared helpers for the mi10-* scripts.

# Log to the kernel log. It lands in pstore (ramoops), so it can be read
# back from LineageOS after a failed boot, and logd copies it into syslog
# too ("kernel:" lines in logread).
kmsg() {
	echo on > /proc/sys/kernel/printk_devkmsg 2>/dev/null   # no rate limit
	[ -c /dev/kmsg ] && echo "mi10: $*" > /dev/kmsg
}

FW_MNT=/vendor/firmware_mnt

# Block device whose GPT partition name is $1 (prints e.g. "sde51").
find_part() {
	for u in /sys/class/block/*/uevent; do
		grep -qx "PARTNAME=$1" "$u" && { basename "$(dirname "$u")"; return 0; }
	done
	return 1
}

# Make /dev/<name> for partition $1 if devtmpfs didn't, and print its path.
part_dev() {
	d=$(find_part "$1") || return 1
	[ -b "/dev/$d" ] || mknod "/dev/$d" b $(tr ':' ' ' < "/sys/class/block/$d/dev")
	echo "/dev/$d"
}

# Mount the phone's "modem" partition (Android's firmware_mnt) READ-ONLY.
# It holds the Wi-Fi firmware (image/qca6390/) and the SDX55's (image/sdx55m/).
# The kernel firmware loader is pointed at image/.
_mount_firmware() {
	if ! grep -q " $FW_MNT " /proc/mounts; then
		dev=$(part_dev modem) || { kmsg "firmware: no 'modem' partition found"; return 1; }
		mkdir -p "$FW_MNT"
		mount -t vfat -o ro,shortname=lower "$dev" "$FW_MNT" ||
			{ kmsg "firmware: mounting $dev read-only failed"; return 1; }
		kmsg "firmware: modem partition $dev mounted read-only at $FW_MNT"
	fi
	echo -n "$FW_MNT/image" > /sys/module/firmware_class/parameters/path
}

# Wi-Fi and the modem start together at boot: one mounts, the other waits.
mount_firmware() {
	local i=0 rc

	mkdir -p /var/lock
	until mkdir /var/lock/mi10-firmware 2>/dev/null || [ $i -ge 20 ]; do
		sleep 1; i=$((i + 1))
	done
	_mount_firmware; rc=$?
	rmdir /var/lock/mi10-firmware 2>/dev/null
	return $rc
}
