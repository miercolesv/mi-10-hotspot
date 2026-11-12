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
IB_NAME=openwrt-imagebuilder-$OWRT_VER-armsr-armv8.Linux-x86_64
IB_URL=https://downloads.openwrt.org/releases/$OWRT_VER/targets/armsr/armv8/$IB_NAME.tar.zst
IB_SHA256=3d0128148395314c510fe7adfc5996cecec51f3011ea2acc560a9c21772301cf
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
for t in make gawk rsync unzip zstd tar gzip bzip2 perl python3 file wget diff find; do
	command -v "$t" >/dev/null || missing+=("$t")
done
if [ ${#missing[@]} -gt 0 ]; then
	echo "missing: ${missing[*]}"
	echo "  Ubuntu: sudo apt install build-essential gawk rsync unzip zstd python3 file wget perl"
	echo "  Arch:   sudo pacman -S --needed base-devel gawk rsync unzip zstd python file wget perl"
	exit 1
fi

step "Checking the stock boot image"
mkdir -p "$WORK"
python3 -I "$ROOT/tools/bootimg.py" info "$STOCK" > "$WORK/stock-boot.info"
grep -q '^header_version  2$' "$WORK/stock-boot.info" || die "expected a header v2 boot image (umi); got: $(head -n1 "$WORK/stock-boot.info")"
grep -q '^dtb_size .* d00dfeed$' "$WORK/stock-boot.info" || die "stock image has no DTB section"
echo "ok: $(grep -E '^(kernel_size|dtb_size)' "$WORK/stock-boot.info" | awk '{print $1"="$2}' | tr '\n' ' ')"

step "Getting the OpenWrt $OWRT_VER ImageBuilder"
mkdir -p "$WORK/dl"
IB_TAR=$WORK/dl/$IB_NAME.tar.zst
if [ ! -f "$IB_TAR" ] || ! echo "$IB_SHA256  $IB_TAR" | sha256sum -c --quiet 2>/dev/null; then
	wget -q --show-progress -O "$IB_TAR.part" "$IB_URL"
	mv "$IB_TAR.part" "$IB_TAR"
fi
echo "$IB_SHA256  $IB_TAR" | sha256sum -c --quiet || die "ImageBuilder checksum mismatch"
IB=$WORK/$IB_NAME
if [ ! -d "$IB" ]; then
	tar --zstd -xf "$IB_TAR" -C "$WORK"
fi

step "Staging the overlay"
FILES=$WORK/files
rm -rf "$FILES"
cp -a "$ROOT/openwrt/files" "$FILES"
chmod 0755 "$FILES"/init "$FILES"/etc/init.d/* "$FILES"/usr/sbin/*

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
	DISABLED_SERVICES="mi10-wifi wpad" \
	EXTRA_IMAGE_NAME=mi10 \
	BIN_DIR="$BIN"
ROOTFS=$(find "$BIN" -maxdepth 1 -name '*-generic-rootfs.tar.gz' | head -n1)
[ -n "$ROOTFS" ] || die "ImageBuilder produced no rootfs tarball in $BIN"

step "Packing the initramfs and boot image"
OUT=$WORK/out
mkdir -p "$OUT"
python3 -I "$ROOT/tools/mkinitramfs.py" "$ROOTFS" "$OUT/initramfs.cpio.gz"
python3 -I "$ROOT/tools/bootimg.py" repack "$STOCK" "$OUT/mi10-openwrt-boot.img" \
	--ramdisk "$OUT/initramfs.cpio.gz"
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
