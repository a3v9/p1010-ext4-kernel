#!/usr/bin/env bash
# Build the GT-P1010 stock kernel (2.6.35.7) with ext4 + FUSE, and package it.
#
# usage:
#   CROSS_COMPILE=/path/to/arm-eabi-4.8/bin/arm-eabi- ./build.sh \
#       /path/to/stock/normalboot.img  /path/to/cm-11-...-galaxysl.zip  [/path/to/cwm/normalboot.img]
#
#   1. stock normalboot.img (P1010XXKPO): ramdisk + the stock modules the kernel must match
#   2. CM11 galaxysl zip: only its static busybox and edify update-binary are used
#   3. optional CWM normalboot.img (e.g. MadTeam CWM for P1010): its ramdisk gets our kernel,
#      the KPO modules and the ext4 mount lines -> a second "CWM" set of outputs
set -euo pipefail

HERE=$(cd "$(dirname "$0")" && pwd)
STOCK_BOOT=$(realpath "${1:?stock normalboot.img}")
CM_ZIP=$(realpath "${2:?cm-11 galaxysl zip (for busybox + update-binary)}")
CWM_BOOT=${3:+$(realpath "$3")}
: "${CROSS_COMPILE:?set CROSS_COMPILE to your ARM toolchain prefix}"
JOBS=${JOBS:-$(nproc)}

SRC_COMMIT=8808954da8b1b3704564f257d3f3dea49bc3ba5e   # zacqed/samsung-kernel-latona android-samsung-2.6.35.7
SRC_URL=https://codeload.github.com/zacqed/samsung-kernel-latona/tar.gz/$SRC_COMMIT
WORK=${WORK:-$HERE/_build}
SRC=$WORK/src
OBJ=$WORK/obj
OUT=$HERE/out
RELEASE=2.6.35.7-CL1161315
mkdir -p "$WORK" "$OUT"

say() { printf '\n=== %s\n' "$*"; }
fail() { echo "CHECK FAILED: $*"; exit 1; }

# ---------------------------------------------------------------- source
if [ ! -f "$SRC/.p1010-patched" ]; then
  say "Fetching kernel source $SRC_COMMIT"
  curl -fL -o "$WORK/src.tar.gz" "$SRC_URL"
  got=$(python3 -I -c "import tarfile,sys;print(tarfile.open(sys.argv[1]).pax_headers.get('comment',''))" "$WORK/src.tar.gz")
  [ "$got" = "$SRC_COMMIT" ] || fail "source tarball commit mismatch: $got"
  rm -rf "$SRC"; mkdir -p "$SRC"
  tar xzf "$WORK/src.tar.gz" -C "$SRC" --strip-components=1
  (cd "$SRC" && patch -p1 < "$HERE/0001-p1010-ext4-build-fixes.patch")
  touch "$SRC/.p1010-patched"
fi

# ---------------------------------------------------------------- config
say "Configuring (stock P1010XXKPO config + ext4 + FUSE + LZMA initramfs)"
mkdir -p "$OBJ"
cp "$HERE/p1010_ext4_defconfig" "$OBJ/.config"
make -C "$SRC" O="$OBJ" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" oldconfig < <(yes '') >/dev/null

GCCVER=$("${CROSS_COMPILE}gcc" -dumpversion)
case "$GCCVER" in
  4.[0-6]*) KCFLAGS="" ;;
  4.[7-9]*) KCFLAGS="-mno-unaligned-access" ;;   # GCC >= 4.7 emits unaligned accesses by default
  *) echo "WARNING: GCC $GCCVER is newer than this 2.6.35 tree was written for; 4.4-4.9 is recommended."
     KCFLAGS="-mno-unaligned-access" ;;
esac

# ---------------------------------------------------------------- build
say "Building zImage with ${CROSS_COMPILE}gcc $GCCVER"
make -C "$SRC" O="$OBJ" ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" KCFLAGS="$KCFLAGS" -j"$JOBS" zImage

# ---------------------------------------------------------------- checks
say "Checking the result"
[ "$(cat "$OBJ/include/config/kernel.release")" = "$RELEASE" ] || fail "kernel release is not $RELEASE"
for c in CONFIG_EXT4_FS=y CONFIG_FUSE_FS=y CONFIG_RD_LZMA=y CONFIG_PREEMPT=y CONFIG_AEABI=y; do
  grep -qx "$c" "$OBJ/.config" || fail "$c missing"
done
for c in CONFIG_FS_POSIX_ACL CONFIG_QUOTA CONFIG_MODVERSIONS CONFIG_SMP; do
  ! grep -q "^$c=y" "$OBJ/.config" || fail "$c is enabled (would break stock module ABI)"
done
grep -aq "$RELEASE preempt mod_unload ARMv7" "$OBJ/vmlinux" || fail "vermagic does not match stock modules"

STOCKRD=$WORK/ramdisk-stock; rm -rf "$STOCKRD"; mkdir -p "$STOCKRD"
python3 -I "$HERE/bootimg.py" unpack "$STOCK_BOOT" "$WORK/stockboot" >/dev/null
(cd "$STOCKRD" && gzip -dc "$WORK/stockboot/ramdisk.gz" | cpio -id --quiet)

# every symbol the stock modules import must be exported by this kernel
READELF="${CROSS_COMPILE}readelf"
mods() { find "$STOCKRD/lib/modules" -name '*.ko'; }
mods | while read -r m; do "$READELF" -sW "$m" | awk '$7=="UND" && $8!="" {print $8}'; done | sort -u > "$WORK/mod_imports.txt"
mods | while read -r m; do "$READELF" -sW "$m" | awk '$7!="UND" && $5=="GLOBAL" {print $8}'; done | sort -u > "$WORK/mod_exports.txt"
awk '$3 ~ /^__ksymtab_/ {sub(/^__ksymtab_(gpl_)?/,"",$3); print $3}' "$OBJ/System.map" | sort -u > "$WORK/kernel_exports.txt"
comm -23 "$WORK/mod_imports.txt" "$WORK/mod_exports.txt" | comm -23 - "$WORK/kernel_exports.txt" > "$WORK/missing.txt"
[ ! -s "$WORK/missing.txt" ] || { cat "$WORK/missing.txt"; fail "symbols the stock RFS/FSR/etc modules need are not exported"; }
echo "OK: release $RELEASE, vermagic matches, all $(wc -l < "$WORK/mod_imports.txt") module imports resolved"

# ---------------------------------------------------------------- packaging helpers
cpio_root() { (cd "$1" && find . -mindepth 1 | sed 's|^\./||' | LC_ALL=C sort | cpio -o -H newc -R 0:0 --quiet); }

package() {   # package <name> <ramdisk file>
  local name=$1 rd=$2 img="$OUT/$1.img" z="$WORK/zip-$1"
  python3 -I "$HERE/bootimg.py" pack --kernel "$OBJ/arch/arm/boot/zImage" --ramdisk "$rd" -o "$img"
  # Odin/Heimdall: the file inside must be called normalboot.img
  rm -rf "$WORK/odin"; mkdir -p "$WORK/odin"; cp "$img" "$WORK/odin/normalboot.img"
  (cd "$WORK/odin" && tar -H ustar --owner=0 --group=0 -cf "$OUT/$name.tar" normalboot.img)
  (cd "$OUT" && cp "$name.tar" "$name.tar.md5" && md5sum -t "$name.tar" >> "$name.tar.md5" && rm "$name.tar")
  rm -rf "$z"; cp -r "$HERE/zip-template" "$z"
  unzip -p "$CM_ZIP" busybox > "$z/busybox"
  unzip -p "$CM_ZIP" META-INF/com/google/android/update-binary > "$z/META-INF/com/google/android/update-binary"
  cp "$STOCKRD/sbin/redbend_ua" "$z/redbend_ua"
  cp "$img" "$z/normalboot.img"
  python3 -I - "$z" "$OUT/$name-flashable.zip" <<'PY'
import os, sys, zipfile
src, dst = sys.argv[1], sys.argv[2]
with zipfile.ZipFile(dst, 'w', zipfile.ZIP_DEFLATED, compresslevel=9) as z:
    for root, _, files in os.walk(src):
        for f in sorted(files):
            p = os.path.join(root, f)
            z.write(p, os.path.relpath(p, src))
PY
}

# ---------------------------------------------------------------- stock-ramdisk build
say "Packing P1010-ext4-kernel (stock ramdisk)"
RD=$WORK/ramdisk-ext4; rm -rf "$RD"; cp -a "$STOCKRD" "$RD"
python3 -I "$HERE/patch_ramdisk.py" "$RD"
cpio_root "$RD" | gzip -9n > "$WORK/ramdisk-ext4.gz"
package P1010-ext4-kernel "$WORK/ramdisk-ext4.gz"

# ---------------------------------------------------------------- CWM build (optional)
if [ -n "$CWM_BOOT" ]; then
  say "Packing P1010-ext4-kernel-cwm (ramdisk from $(basename "$CWM_BOOT"))"
  python3 -I "$HERE/bootimg.py" unpack "$CWM_BOOT" "$WORK/cwmboot" >/dev/null
  CRD=$WORK/ramdisk-cwm; rm -rf "$CRD"; mkdir -p "$CRD"
  (cd "$CRD" && gzip -dc "$WORK/cwmboot/ramdisk.gz" | cpio -id --quiet)
  [ -x "$CRD/sbin/recovery" ] || fail "no sbin/recovery in $(basename "$CWM_BOOT") - not a CWM boot image?"
  rm -rf "$CRD/lib/modules"; cp -a "$STOCKRD/lib/modules" "$CRD/lib/"     # modules matching this kernel
  python3 -I "$HERE/patch_ramdisk.py" "$CRD"
  # LZMA keeps kernel + CWM inside the 7.5 MiB NORMALBOOT; 4 MiB dictionary keeps the
  # early-boot unpack buffer small
  cpio_root "$CRD" | xz --format=lzma --lzma1=preset=9e,dict=4MiB > "$WORK/ramdisk-cwm.lzma"
  package P1010-ext4-kernel-cwm "$WORK/ramdisk-cwm.lzma"
fi

say "Done"
ls -l "$OUT"
