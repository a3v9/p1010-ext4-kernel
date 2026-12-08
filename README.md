# GT-P1010 stock kernel with ext4 + FUSE (+ CWM)

Samsung's own P1010 kernel (2.6.35.7, P1010XXKPO config) rebuilt with **ext4**, **FUSE** and an LZMA initramfs
decompressor. It still loads the stock closed-source FSR/RFS modules, so the tablet keeps working on RFS while
partitions are converted to ext4.

Two builds come out of `build.sh`:

| Output | Ramdisk | Use |
|---|---|---|
| `P1010-ext4-kernel.*` | stock P1010XXKPO ramdisk + ext4 mount lines | plain stock GB with ext4 support, no root, no CWM |
| `P1010-ext4-kernel-cwm.*` | MadTeam CWM (CF-Root style) ramdisk + KPO modules + ext4 mount lines | same kernel with ClockworkMod recovery built in |

Each comes as `.img`, an Odin `.tar.md5` (PDA slot, contains `normalboot.img`) and a recovery-flashable `-flashable.zip`.

## Files

| File | Purpose |
|---|---|
| `build.sh` | Fetches the pinned source, applies the patch, builds, checks module compatibility, packages both builds |
| `p1010_ext4_defconfig` | Stock P1010XXKPO config (extracted from your kernel) + ext4 + FUSE + `RD_LZMA` |
| `0001-p1010-ext4-build-fixes.patch` | All source changes (listed below) |
| `patch_ramdisk.py` | Adds an `ext4` mount attempt before each RFS mount (system, data, dbdata, cache). `/efs` stays RFS |
| `bootimg.py` | Boot image pack/unpack with the stock P1010 header. Verified: rebuilds stock `normalboot.img` byte-for-byte |
| `zip-template/` | CWM zip: identifies the tablet by partition layout (no build-property checks), backs up, writes, verifies |
| `flash-test/` | **Stock kernel** + ext4-aware ramdisk, to test the CWM-zip flashing path first |

Source: `github.com/zacqed/samsung-kernel-latona` commit `8808954da8b1b3704564f257d3f3dea49bc3ba5e`
(branch `android-samsung-2.6.35.7`, Samsung's OMAP3 release with `board-p1wifi*` and `android_p1wifi_*` defconfigs).

### What the patch changes

1. `Makefile`: `EXTRAVERSION = .7-CL1161315` so vermagic matches the stock modules; neutral `CROSS_COMPILE` default.
2. `kernel/timeconst.pl`: `defined(@array)` fix for Perl ≥ 5.22.
3. `arch/arm/mach-omap2/samsung.mk`: board mux header path prefixed with `$(srctree)` so out-of-tree builds work.
4. `security/smc/omap3/bridge_pub2sec.S`: `.arch_extension sec`, required by newer assemblers for `smc`.
5. `drivers/switch/switch_sio.c`: `cable_state` was undeclared when no micro-USB switch IC is configured (the P1010
   case). It now reports "not configured" there.
6. `scripts/mkcompile_h`: the tree hard-coded someone else's name/host into `/proc/version`. Now uses
   `KBUILD_BUILD_USER`/`KBUILD_BUILD_HOST` (default `p1010@ext4-kernel`).

## Why it stays compatible with the stock modules

- Release string `2.6.35.7-CL1161315` → vermagic `2.6.35.7-CL1161315 preempt mod_unload ARMv7`, identical to the
  stock `.ko` files.
- ext4 is built **without** POSIX ACLs/security labels, and quota and SMP stay off. Those options would change
  `struct inode` and break the binary RFS/FSR modules.
- `build.sh` checks every symbol imported by the 18 stock modules (339 kernel symbols: FSR, RFS, j4fs, param,
  battery, sensors, BT…) against the built kernel's `System.map`, and refuses to package if anything is missing.

## Building

Toolchain that's tested with this tree: **AOSP `arm-eabi-4.8`** (64-bit Linux host):

```bash
mkdir -p ~/toolchains/arm-eabi-4.8 && cd ~/toolchains/arm-eabi-4.8 && curl -fsSL "https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/arm/arm-eabi-4.8/+archive/refs/tags/android-6.0.1_r81.tar.gz" | tar xz
```

GCC 4.4–4.9 is the right range for a 2.6.35 kernel; GCC 10+ won't build it. Host also needs `make`, `perl`, `bc`,
`python3`, `curl`, `cpio`, `gzip`, `xz`, `patch`, `unzip`.

```bash
CROSS_COMPILE=~/toolchains/arm-eabi-4.8/bin/arm-eabi- ./build.sh \
    /path/to/stock/normalboot.img \
    ~/Downloads/cm-11-20141008-UNOFFICIAL-galaxysl.zip \
    /path/to/madteam-cwm/normalboot.img          # optional: adds the CWM build
```

- `normalboot.img` (stock) comes out of `P1010KPO_P1010XEUKPO_HOME.tar.md5`.
- The MadTeam one comes out of `madteam-cwm-p1010-kpi.tar`.
- The CM11 zip only supplies its static `busybox` and `update-binary`.

Results land in `out/`.

### Size budget

NORMALBOOT is 30 × 256 KiB = 7,864,320 bytes (from your PIT). The ext4 zImage is ~3.3 MB, so:

- the stock ramdisk (gzip, 2.5 MB) fits easily;
- MadTeam's CWM ramdisk is 4.6 MB as gzip and **wouldn't fit**. `build.sh` stores it as LZMA (≈3.4 MB) with a 4 MiB
  dictionary, so the early-boot unpack buffer stays small. That's why `CONFIG_RD_LZMA=y` is in the config.

## Flashing

**Step 1: test the flashing path with `flash-test/` first.** It's the *unchanged stock kernel* plus the ext4-aware
ramdisk. The stock kernel can't mount ext4, so those lines just fail and RFS mounts as usual. The tablet should boot
exactly as before. That proves your recovery can run the zip, without risking a new kernel.

**Step 2: flash a built kernel.** Any of these:

```bash
heimdall flash --NORMALBOOT out/P1010-ext4-kernel-cwm.img
```

- Odin: `out/P1010-ext4-kernel-cwm.tar.md5` in PDA, *Re-Partition unticked*.
- CWM: `out/P1010-ext4-kernel-cwm-flashable.zip`.

The CWM zip writes **only** NORMALBOOT (`bml7`), using Samsung's own `redbend_ua` from the stock ramdisk. It refuses
to write unless `bml7`/`bml8` are 7680 KiB and `mmcblk0p2` exists. It saves the old kernel to
`/sdcard/p1010-normalboot-backup.img` first and reads the partition back afterwards to verify.

**Recovery if anything goes wrong:** the bootloaders (SBL/SBL2) are never touched, so download mode
(Vol-Down + Power) always works. Flash the stock `normalboot.img`, MadTeam's tar, or the backup with Odin/Heimdall.

## About the CWM build

- It's "CF-Root for P1010 tablet by Skin1980" (CWM 5.0.2.7), as packaged by MadTeam. On first boot its
  `boot-patch.sh` installs `su`, Superuser.apk, CWM Manager, sqlite3 and zipalign into `/system`, swaps
  `samsungani` for its own bootanimation binary (`bootanimation.zip` support), removes InfoAlarm, moves busybox to
  `/system/xbin`, and marks `/system/cfroot/release-1-P1010-GB`. On every boot it runs `/system/etc/init.d` scripts.
  That's their behaviour, kept as-is.
- Its `recovery.fstab` already lists **ext4 first, RFS as fallback**, and the recovery binary has `make_ext4fs`
  built in. On MadTeam's own kernel that ext4 support was dead (no ext4 in the kernel). On this kernel it works:
  **formatting or wiping `/system`, `/data`, `/cache` or `/datadata` in this CWM creates ext4**, which makes it the
  RFS→ext4 converter. Back up first (nandroid / Titanium).
- After converting, a kernel without ext4 (stock or MadTeam's) won't mount those partitions. Flash an RFS
  package (stock firmware via Odin) if you ever go back.

## Checking it works

```bash
adb shell cat /proc/version            # 2.6.35.7-CL1161315 (p1010@ext4-kernel) ...
adb shell grep -E 'ext4|fuse' /proc/filesystems
adb shell lsmod                        # fsr, fsr_stl, rfs_glue, rfs_fat loaded
adb shell mount | grep -E 'system|data|cache'   # shows rfs or ext4 per partition
```

## What this kernel does not do

It does **not** make CM11 bootable. CM11's userspace needs the 3.0 kernel's PowerVR DDK 1.8 driver, ION and SELinux.
This kernel has DDK 1.7.17 and none of those. (Running CM11 on RFS isn't an option either: RFS is a closed
2.6.35-only module with no xattrs for KitKat's SELinux labels.) See `../PORTING_PLAN.md` for the 3.0 route.
