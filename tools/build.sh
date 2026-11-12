#!/usr/bin/env bash
# Build a RAM-only OpenWrt boot image for the Xiaomi Mi 10 (umi).
#
#   tools/build.sh <stock-boot.img>
#
# <stock-boot.img> is the phone's own LineageOS boot image (the one dumped
# in Phase 0). Its kernel, DTB, load addresses and command line are reused
# unchanged; only the ramdisk is replaced with OpenWrt. Nothing here
# touches the phone. Boot the result with `fastboot boot`.
#
# Environment:
#   WORK=<dir>        build directory (default: ./build)
#   SSH_PUBKEYS=<f>   public key file(s) to authorize for root; default is
#                     every ~/.ssh/*.pub; set to "none" to skip
#   WIFI_SSID, WIFI_PSK, WIFI_COUNTRY, WIFI_BAND (2g|5g)
#                     access point settings; stored in $WORK/wifi.conf on
#                     the first build (with a random PSK) and reused after
set -euo pipefail

OWRT_VER=25.12.6
OWRT_TARGET_URL=https://downloads.openwrt.org/releases/$OWRT_VER/targets/armsr/armv8
IB_NAME=openwrt-imagebuilder-$OWRT_VER-armsr-armv8.Linux-x86_64
IB_SHA256=3d0128148395314c510fe7adfc5996cecec51f3011ea2acc560a9c21772301cf
TC_NAME=openwrt-toolchain-$OWRT_VER-armsr-armv8_gcc-14.3.0_musl.Linux-x86_64
TC_SHA256=3daaf41e6d7416183dfaa7ddb35c5c6743c5101200046e3fc26af8a89dab1148

# Linaro qrtr, last commit that still contains the userspace name service
QRTR_URL=https://github.com/linux-msm/qrtr.git
QRTR_COMMIT=6d950d26e50d9ea3607510308fdd653bccc54400
BOOT_PARTITION_BYTES=134217728   # umi boot partition is 128 MiB

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=${WORK:-$ROOT/build}
STOCK=${1:-}

die() { echo "error: $*" >&2; exit 1; }
step() { printf '\n\033[1m==> %s\033[0m\n' "$*"; }

[ -n "$STOCK" ] || die "usage: $0 <stock-boot.img>"
[ -f "$STOCK" ] || die "no such file: $STOCK"

step "Checking build tools"
missing=()
for t in make gawk rsync unzip zstd tar gzip bzip2 perl python3 file wget diff find git ssh-keygen; do
	command -v "$t" >/dev/null || missing+=("$t")
done
if [ ${#missing[@]} -gt 0 ]; then
	echo "missing: ${missing[*]}"
	echo "  Debian/Ubuntu: sudo apt install build-essential gawk rsync unzip zstd python3 file wget perl git openssh-client"
	echo "  Arch:          sudo pacman -S --needed base-devel gawk rsync unzip zstd python file wget perl git openssh"
	exit 1
fi

step "Checking the stock boot image"
mkdir -p "$WORK"
python3 -I "$ROOT/tools/bootimg.py" info "$STOCK" > "$WORK/stock-boot.info"
grep -q '^header_version  2$' "$WORK/stock-boot.info" || die "expected a header v2 boot image (umi); got: $(head -n1 "$WORK/stock-boot.info")"
grep -q '^dtb_size .* d00dfeed$' "$WORK/stock-boot.info" || die "stock image has no DTB section"
echo "ok: $(grep -E '^(kernel_size|dtb_size)' "$WORK/stock-boot.info" | awk '{print $1"="$2}' | tr '\n' ' ')"

# fetch <name> <sha256>: download an OpenWrt target file into $WORK/dl, verified
fetch() {
	local f=$WORK/dl/$1.tar.zst
	if [ ! -f "$f" ] || ! echo "$2  $f" | sha256sum -c --quiet 2>/dev/null; then
		wget -q --show-progress -O "$f.part" "$OWRT_TARGET_URL/$1.tar.zst"
		mv "$f.part" "$f"
	fi
	echo "$2  $f" | sha256sum -c --quiet || die "$1: checksum mismatch"
	[ -d "$WORK/$1" ] || tar --zstd -xf "$f" -C "$WORK"
}
mkdir -p "$WORK/dl"

step "Getting the OpenWrt $OWRT_VER ImageBuilder and toolchain"
fetch "$IB_NAME" "$IB_SHA256"
fetch "$TC_NAME" "$TC_SHA256"
IB=$WORK/$IB_NAME

step "Building helper programs (qrtr-ns, qrtr-lookup, mi10-screen)"
HELPERS=$WORK/helpers
mkdir -p "$HELPERS"
export STAGING_DIR=$WORK/$TC_NAME
CC=$(echo "$WORK/$TC_NAME"/toolchain-*/bin/aarch64-openwrt-linux-musl-gcc)
[ -x "$CC" ] || die "cross compiler not found in $WORK/$TC_NAME"
if [ ! -x "$HELPERS/qrtr-ns" ] || [ "$(cat "$HELPERS/qrtr.commit" 2>/dev/null)" != "$QRTR_COMMIT" ]; then
	src=$WORK/src/qrtr
	rm -rf "$src"; mkdir -p "$src"
	git -C "$src" init -q
	git -C "$src" fetch -q --depth 1 "$QRTR_URL" "$QRTR_COMMIT"
	git -C "$src" checkout -q FETCH_HEAD
	[ "$(git -C "$src" rev-parse HEAD)" = "$QRTR_COMMIT" ] || die "qrtr: unexpected commit"
	(cd "$src" &&
		"$CC" -Os -s -static -Wall -Iinclude -o "$HELPERS/qrtr-ns" \
			src/addr.c src/hash.c src/map.c src/ns.c src/util.c src/waiter.c \
			lib/logging.c lib/qmi.c lib/qrtr.c &&
		"$CC" -Os -s -static -Wall -Iinclude -o "$HELPERS/qrtr-lookup" \
			src/lookup.c lib/logging.c lib/qmi.c lib/qrtr.c) || die "qrtr build failed"
	echo "$QRTR_COMMIT" > "$HELPERS/qrtr.commit"
fi
# our own on-device programs (src/), rebuilt when their sources change
SCREEN_SRC=$ROOT/src/mi10-screen
stamp=$(cat "$SCREEN_SRC"/*.c "$SCREEN_SRC"/*.h | sha256sum | cut -c1-16)
if [ ! -x "$HELPERS/mi10-screen" ] || [ "$(cat "$HELPERS/mi10-screen.stamp" 2>/dev/null)" != "$stamp" ]; then
	"$CC" -Os -s -static -Wall -Wextra -I"$SCREEN_SRC" -o "$HELPERS/mi10-screen" \
		"$SCREEN_SRC/mi10-screen.c" || die "mi10-screen build failed"
	echo "$stamp" > "$HELPERS/mi10-screen.stamp"
fi
ls -l "$HELPERS"/qrtr-ns "$HELPERS"/qrtr-lookup "$HELPERS"/mi10-screen | awk '{print $5, $NF}'

step "Staging the overlay"
FILES=$WORK/files
rm -rf "$FILES"
cp -a "$ROOT/openwrt/files" "$FILES"
cp "$HELPERS"/qrtr-ns "$HELPERS"/qrtr-lookup "$HELPERS"/mi10-screen "$FILES/usr/sbin/"
chmod 0755 "$FILES"/init "$FILES"/etc/init.d/* "$FILES"/usr/sbin/*

# A fixed SSH host key per build directory, so ssh doesn't warn about a
# changed host key on every RAM boot.
HOSTKEY=$WORK/ssh_host_ed25519_key
[ -f "$HOSTKEY" ] || ssh-keygen -q -t ed25519 -N '' -C mi10 -f "$HOSTKEY"
mkdir -p "$FILES/etc/dropbear"
python3 -I "$ROOT/tools/sshkey2dropbear.py" "$HOSTKEY" "$FILES/etc/dropbear/dropbear_ed25519_host_key"
chmod 0600 "$FILES/etc/dropbear/dropbear_ed25519_host_key"
echo "SSH host key: $(ssh-keygen -lf "$HOSTKEY.pub" | awk '{print $2}')"

# Wi-Fi settings: kept in the (git-ignored) build dir so the password
# survives rebuilds; environment variables override stored values.
WIFI_CONF=$WORK/wifi.conf
if [ -f "$WIFI_CONF" ]; then . "$WIFI_CONF"; fi
SSID=${WIFI_SSID:-${SSID:-Mi10-Hotspot}}
PSK=${WIFI_PSK:-${PSK:-$(head -c 32 /dev/urandom | base64 | tr -dc 'A-Za-z0-9' | head -c 16)}}
COUNTRY=${WIFI_COUNTRY:-${COUNTRY:-XX}}
BAND=${WIFI_BAND:-${BAND:-2g}}
[ ${#PSK} -ge 8 ] || die "WIFI_PSK must be at least 8 characters"
printf "SSID='%s'\nPSK='%s'\nCOUNTRY='%s'\nBAND='%s'\n" "$SSID" "$PSK" "$COUNTRY" "$BAND" > "$WIFI_CONF"
chmod 600 "$WIFI_CONF"
mkdir -p "$FILES/etc/mi10"
cp "$WIFI_CONF" "$FILES/etc/mi10/wifi.conf"
chmod 600 "$FILES/etc/mi10/wifi.conf"
echo "Wi-Fi: SSID '$SSID', band $BAND, country $COUNTRY (password in $WIFI_CONF)"

keys=()
if [ "${SSH_PUBKEYS:-}" != none ]; then
	if [ -n "${SSH_PUBKEYS:-}" ]; then keys=($SSH_PUBKEYS); else keys=(~/.ssh/*.pub); fi
fi
if [ ${#keys[@]} -gt 0 ] && [ -f "${keys[0]}" ]; then
	mkdir -p "$FILES/etc/dropbear"
	cat "${keys[@]}" > "$FILES/etc/dropbear/authorized_keys"
	chmod 0600 "$FILES/etc/dropbear/authorized_keys"
	echo "authorized ${#keys[@]} SSH key(s) for root"
else
	echo "no SSH keys added (root login will have no password, as on a fresh OpenWrt)"
fi

step "Building the OpenWrt root filesystem"
PKGS=$(sed -e 's/#.*//' "$ROOT/openwrt/packages.txt" | tr -s ' \n' ' ')
BIN=$WORK/ib-bin
rm -rf "$BIN"
make -C "$IB" image \
	PROFILE=generic \
	PACKAGES="$PKGS" \
	FILES="$FILES" \
	DISABLED_SERVICES="mi10-wifi wpad mi10-panel-off" \
	EXTRA_IMAGE_NAME=mi10 \
	BIN_DIR="$BIN"
ROOTFS=$(find "$BIN" -maxdepth 1 -name '*-generic-rootfs.tar.gz' | head -n1)
[ -n "$ROOTFS" ] || die "ImageBuilder produced no rootfs tarball in $BIN"

step "Packing the initramfs and boot image"
OUT=$WORK/out
mkdir -p "$OUT"
python3 -I "$ROOT/tools/mkinitramfs.py" "$ROOTFS" "$OUT/initramfs.cpio.gz"
# Device tree: identical to stock except for "cnss-daemon-support" on the
# QCA6390 node. With it, the Wi-Fi firmware waits for Android's cnss-daemon
# as a second QMI client and never reports ready.
rm -rf "$WORK/stock-unpacked"
python3 -I "$ROOT/tools/bootimg.py" unpack "$STOCK" "$WORK/stock-unpacked" >/dev/null
python3 -I "$ROOT/tools/dtb-drop-prop.py" "$WORK/stock-unpacked/dtb" "$OUT/dtb" \
	qcom,cnss-qca6390 cnss-daemon-support
python3 -I "$ROOT/tools/bootimg.py" repack "$STOCK" "$OUT/mi10-openwrt-boot.img" \
	--ramdisk "$OUT/initramfs.cpio.gz" --dtb "$OUT/dtb"
size=$(stat -c %s "$OUT/mi10-openwrt-boot.img")
[ "$size" -le "$BOOT_PARTITION_BYTES" ] || die "image is $size bytes, larger than the boot partition"
cp "$BIN"/*.manifest "$OUT/packages.manifest" 2>/dev/null || true
(cd "$OUT" && sha256sum mi10-openwrt-boot.img > mi10-openwrt-boot.img.sha256)

step "Done"
cat <<EOF
Image:  $OUT/mi10-openwrt-boot.img  ($((size / 1024 / 1024)) MiB)

Boot it from RAM (nothing is flashed; a reboot returns to LineageOS):
  adb reboot bootloader
  fastboot boot $OUT/mi10-openwrt-boot.img

Then, after ~30 s, the PC gets a new USB network interface:
  ssh root@192.168.77.1
Wi-Fi (start it with /etc/init.d/mi10-wifi start): SSID '$SSID', password '$PSK'
See docs/ for what to check and how to get logs if it fails.
EOF
