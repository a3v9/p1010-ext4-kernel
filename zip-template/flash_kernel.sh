#!/tmp/p1010k/busybox sh
# Flash an ext4-capable kernel to the GT-P1010 NORMALBOOT partition (bml7).
# No build-property checks: the device is identified by its partition geometry from the PIT
# (NORMALBOOT and RECOVERY = 30 x 256 KiB = 7680 KiB each).
# Nothing is written unless every check passes.

D=/tmp/p1010k
BB=$D/busybox
IMG=$D/normalboot.img
KDEV=/dev/block/bml7
WANT_KB=7680

OUTFD=$($BB tr '\0' '\n' < /proc/$PPID/cmdline | $BB sed -n 3p)
ui_print() {
  if [ -n "$OUTFD" ] && [ "$OUTFD" -eq "$OUTFD" ] 2>/dev/null; then
    echo "ui_print $1" >&$OUTFD
    echo "ui_print" >&$OUTFD
  fi
  echo "$1"
}
fail() { ui_print "ABORTED: $1"; ui_print "Nothing was written. Use Odin/Heimdall instead."; exit 1; }

# --- 1. identify the device by partition layout -------------------------------
part_kb() { $BB awk -v n="$1" '$4==n {print $3}' /proc/partitions; }
[ "$(part_kb bml7)" = "$WANT_KB" ] || fail "bml7 is '$(part_kb bml7)' KiB, expected $WANT_KB (not a P1010?)"
[ "$(part_kb bml8)" = "$WANT_KB" ] || fail "bml8 is '$(part_kb bml8)' KiB, expected $WANT_KB (not a P1010?)"
[ -n "$(part_kb mmcblk0p2)" ]       || fail "no mmcblk0p2 (internal data partition) found"
[ -b "$KDEV" ]                      || fail "$KDEV device node missing"
if $BB grep -qi 'P1WIFI' /proc/cpuinfo; then
  ui_print "Board: P1WIFI (GT-P1010) detected"
else
  ui_print "Board name not reported by this recovery; layout matches P1010"
fi

IMG_SIZE=$($BB stat -c %s "$IMG")
[ "$IMG_SIZE" -le $((WANT_KB * 1024)) ] || fail "kernel image too big ($IMG_SIZE bytes)"
[ "$($BB dd if="$IMG" bs=8 count=1 2>/dev/null)" = "ANDROID!" ] || fail "normalboot.img is not a boot image"

# --- 2. make sure Samsung's redbend_ua can run (needs stock /system libs) ------
if ! $BB grep -q ' /system ' /proc/mounts; then
  $BB mkdir -p /system
  $BB mount -t rfs  -o ro,check=no /dev/block/stl9 /system 2>/dev/null ||
  $BB mount -t ext4 -o ro          /dev/block/stl9 /system 2>/dev/null ||
  fail "cannot mount /system (needed for the flashing tool)"
  MOUNTED_SYSTEM=1
fi
export LD_LIBRARY_PATH=/system/lib
$D/redbend_ua 2>&1 | $BB grep -q 'restore' || fail "redbend_ua cannot run in this recovery"

# --- 3. back up the current kernel --------------------------------------------
BK_DIR=/sdcard
$BB grep -q ' /sdcard ' /proc/mounts || BK_DIR=/tmp
BK=$BK_DIR/p1010-normalboot-backup.img
$BB dd if=$KDEV of=$BK bs=4096 2>/dev/null || fail "could not back up $KDEV"
ui_print "Backup of current kernel: $BK"

# --- 4. write and verify --------------------------------------------------------
ui_print "Writing kernel to NORMALBOOT ($KDEV)..."
$D/redbend_ua restore "$IMG" "$KDEV" || {
  ui_print "WRITE FAILED. If the tablet does not boot, flash the backup"
  ui_print "($BK) or the stock normalboot.img with Odin/Heimdall."
  exit 2
}
$BB sync
$BB dd if=$KDEV of=$D/readback.img bs=4096 count=$(( (IMG_SIZE + 4095) / 4096 )) 2>/dev/null
$BB dd if=$D/readback.img of=$D/readback.cut bs=1 count=$IMG_SIZE 2>/dev/null
if $BB cmp -s "$IMG" $D/readback.cut; then
  ui_print "Verified: NORMALBOOT matches the new kernel."
else
  ui_print "WARNING: read-back differs. Reflash with Odin/Heimdall"
  ui_print "if the tablet does not boot (backup: $BK)."
  exit 3
fi

[ -n "$MOUNTED_SYSTEM" ] && $BB umount /system 2>/dev/null
exit 0
