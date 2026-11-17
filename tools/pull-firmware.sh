#!/usr/bin/env bash
# Copy the phone's modem and Wi-Fi firmware to this PC, for local use (for
# example a mainline port). The files are Qualcomm/Xiaomi proprietary: they
# stay in firmware/blobs/, which git ignores. Never commit or publish them.
#
#   tools/pull-firmware.sh [host]     (default root@192.168.77.1)
#
# Run it while the phone runs the hotspot image (USB connected). It reads the
# "modem" partition, which the hotspot mounts read-only at
# /vendor/firmware_mnt; nothing on the phone is changed. The modem's NV
# partitions (mdm1m9kefs*, IMEI and calibration) are NOT copied.
#
# Result: firmware/blobs/image/{sdx55m,qca6390,modem_pr}/... plus
# SHA256SUMS. modem_pr/ holds the carrier configs the modem fetches over
# TFTP, e.g. modem_pr/so/549_0_0.mbn and
# modem_pr/mcfg/configs/mcfg_hw/mbn_hw.dig.
set -euo pipefail

HOST=${1:-root@192.168.77.1}
ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT=$ROOT/firmware/blobs
mkdir -p "$OUT"

ssh "$HOST" 'grep -q " /vendor/firmware_mnt " /proc/mounts || { . /lib/mi10/functions.sh && mount_firmware; }
	cd /vendor/firmware_mnt && tar -cf - image/sdx55m image/qca6390 image/modem_pr' |
	tar -C "$OUT" -xf -

(cd "$OUT" && find image -type f -print0 | sort -z | xargs -0 sha256sum > SHA256SUMS)
echo "copied $(wc -l < "$OUT/SHA256SUMS") files to $OUT ($(du -sh "$OUT" | cut -f1))"
git -C "$ROOT" check-ignore -q "$OUT/SHA256SUMS" && echo "(ignored by git, as it should be)"
