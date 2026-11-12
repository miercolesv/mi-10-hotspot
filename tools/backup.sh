#!/usr/bin/env bash
# Back up every partition of a Xiaomi Mi 10 (umi) running LineageOS, except
# userdata and super (super can be reinstalled from the LineageOS zip).
#
#   tools/backup.sh <outdir>
#
# Needs "Rooted debugging" enabled in Developer options. Turn on airplane
# mode first so the modem isn't writing to its partitions. Run it from a
# Linux/macOS shell (PowerShell corrupts binary output).
#
# The result contains the phone's IMEI and calibration data. Keep two
# copies off the phone and never upload it anywhere (this repo included).
set -euo pipefail

OUT=${1:?usage: $0 <outdir>}
CRITICAL="mdm1m9kefs1 mdm1m9kefs2 mdm1m9kefs3 mdm1m9kefsc modemst1 modemst2 fsg fsc persist persistbak"
BYNAME=/dev/block/bootdevice/by-name

command -v adb >/dev/null || { echo "adb not found" >&2; exit 1; }
adb root >/dev/null
adb wait-for-device
[ "$(adb shell id -u | tr -d '\r')" = 0 ] || { echo "adb is not root: enable Rooted debugging" >&2; exit 1; }

mkdir -p "$OUT"
cd "$OUT"
for p in $(adb shell ls "$BYNAME/" | tr -d '\r'); do
	case "$p" in userdata|super) continue ;; esac
	printf '%-20s' "$p"
	adb exec-out "dd if=$BYNAME/$p 2>/dev/null" > "$p.img"
	echo "$(stat -c %s "$p.img" 2>/dev/null || stat -f %z "$p.img") bytes"
done

echo
echo "Verifying the irreplaceable partitions against the phone:"
bad=0
for p in $CRITICAL; do
	[ -f "$p.img" ] || continue
	phone=$(adb shell sha256sum "$BYNAME/$p" | cut -d' ' -f1)
	local_sum=$( (sha256sum "$p.img" 2>/dev/null || shasum -a 256 "$p.img") | cut -d' ' -f1)
	if [ "$phone" = "$local_sum" ]; then echo "  ok   $p"; else echo "  DIFF $p"; bad=1; fi
done
(sha256sum ./*.img 2>/dev/null || shasum -a 256 ./*.img) > SHA256SUMS
echo "checksums written to $OUT/SHA256SUMS"
[ $bad = 0 ] || { echo "some partitions differ: run again with airplane mode on" >&2; exit 1; }
