#!/usr/bin/env bash
# Build our C tools for the PC and run their tests. Nothing here needs the
# phone, root, or the OpenWrt build.
#
#   tests/run-unit.sh [out-dir]
#
# - mi10-mdm: Sahara image loader, EFS sync and the esoc request engine,
#   against a simulated modem and a stand-in for the esoc driver
# - mi10-qmi: QMI over QRTR (info, network, online, the data session),
#   against a simulated name service and modem
# - mi10-screen: renders tests/screen-sample.sh to a PPM image
#   (out-dir/screen-preview.ppm) instead of the phone's display
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
CC=${CC:-gcc}
T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
OUT=${1:-$T}
mkdir -p "$OUT"

echo "== mi10-mdm"
$CC -O2 -Wall -pthread -o "$T/mi10-mdm" "$ROOT/src/mi10-mdm/mi10-mdm.c"
$CC -O2 -Wall -shared -fPIC -o "$T/esoc-shim.so" "$ROOT/src/mi10-mdm/test-esoc-shim.c" -ldl -pthread
python3 -I "$ROOT/src/mi10-mdm/test.py" "$T/mi10-mdm" "$T/esoc-shim.so"

echo "== mi10-qmi"
$CC -O2 -Wall -o "$T/mi10-qmi" "$ROOT/src/mi10-qmi/mi10-qmi.c"
$CC -O2 -Wall -shared -fPIC -o "$T/qrtr-shim.so" "$ROOT/src/mi10-qmi/test-qrtr-shim.c" -ldl
python3 -I "$ROOT/src/mi10-qmi/test.py" "$T/mi10-qmi" "$T/qrtr-shim.so"

echo "== mi10-screen"
$CC -O2 -Wall -o "$T/mi10-screen" "$ROOT/src/mi10-screen/mi10-screen.c"
"$T/mi10-screen" -o "$OUT/screen-preview.ppm" -W 1080 -H 2340 "sh $ROOT/tests/screen-sample.sh"
[ "$(head -c 2 "$OUT/screen-preview.ppm")" = P6 ] || { echo "mi10-screen: no PPM written"; exit 1; }
echo "screen: ok ($OUT/screen-preview.ppm)"

echo "all unit tests passed"
