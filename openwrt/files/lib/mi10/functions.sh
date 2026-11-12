# Shared helpers for the mi10-* scripts.

# Log to the kernel log. It lands in pstore (ramoops), so it can be read
# back from LineageOS after a failed boot, and logd copies it into syslog
# too ("kernel:" lines in logread).
kmsg() {
	echo on > /proc/sys/kernel/printk_devkmsg 2>/dev/null   # no rate limit
	[ -c /dev/kmsg ] && echo "mi10: $*" > /dev/kmsg
}
