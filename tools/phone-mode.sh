#!/usr/bin/env bash
# Switch the phone between the hotspot and plain LineageOS, from a PC, with
# the phone in fastboot mode (Power + Volume down). Only "boot" and
# "recovery" are written; fastboot itself is never touched, so this can
# always be undone.
#
#   tools/phone-mode.sh hotspot <hotspot.img> <lineage-boot.img>
#       boot     = hotspot (starts by default)
#       recovery = LineageOS boot.img (hold Volume down 5 s in the hotspot,
#                  or Power + Volume up from off, to start LineageOS)
#
#   tools/phone-mode.sh lineage <lineage-boot.img> <lineage-recovery.img>
#       the stock layout: LineageOS + its recovery. Use this before a
#       LineageOS update, then switch back with the new build's boot.img.
#
# LineageOS's images: tools/fetch-lineage-boot.py boot.img
#                     tools/fetch-lineage-boot.py recovery.img "" recovery.img
# They must be the same build as the LineageOS installed on the phone.
set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }
is_bootimg() { [ "$(head -c 8 "$1" 2>/dev/null)" = "ANDROID!" ]; }

[ $# -eq 3 ] || { sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
mode=$1 a=$2 b=$3
for f in "$a" "$b"; do
	[ -f "$f" ] || die "$f: no such file"
	is_bootimg "$f" || die "$f is not an Android boot image"
done
[ "$(cmp -s "$a" "$b" && echo same)" != same ] || die "the two images are identical"

command -v fastboot >/dev/null || die "fastboot not found"
fastboot devices | grep -q . || die "no phone in fastboot mode (Power + Volume down)"
product=$(fastboot getvar product 2>&1 | sed -n 's/^product: *//p')
[ "$product" = umi ] || die "this is not a Mi 10 (umi): product '$product'"

case "$mode" in
hotspot)
	echo "boot     <- $a (hotspot)"
	echo "recovery <- $b (LineageOS boot)"
	fastboot flash recovery "$b"
	fastboot flash boot "$a"
	;;
lineage)
	echo "boot     <- $a (LineageOS boot)"
	echo "recovery <- $b (LineageOS recovery)"
	fastboot flash boot "$a"
	fastboot flash recovery "$b"
	;;
*) die "mode must be 'hotspot' or 'lineage'" ;;
esac
fastboot reboot
echo "done"
