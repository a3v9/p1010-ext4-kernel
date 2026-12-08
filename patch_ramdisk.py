#!/usr/bin/env python3
"""Make the stock GT-P1010 ramdisk ext4-aware.

Before every active `mount rfs <dev> <mountpoint> ...` line for system, data,
dbdata and cache, insert an equivalent `mount ext4 ...` line. Android init
carries on when a mount fails, so:
  * partition still RFS  -> the ext4 attempt fails, the RFS line mounts it
  * partition now ext4   -> ext4 mounts it, the RFS attempt fails with EBUSY
/efs is deliberately left RFS-only. Remount lines and the device-encryption
("usedm") remount block are left untouched.

usage: patch_ramdisk.py <extracted-ramdisk-dir>
"""
import re
import sys
import os

EXT4_OPTS = {
    "/system": "ro noatime nodiratime barrier=1",
    "/data":   "nosuid nodev noatime nodiratime noauto_da_alloc,barrier=1",
    "/dbdata": "nosuid nodev noatime nodiratime noauto_da_alloc,barrier=1",
    "/cache":  "nosuid nodev noatime nodiratime barrier=1",
}
LINE = re.compile(r'^(\s*)mount\s+rfs\s+(/dev/block/\S+)\s+(/\S+)(.*)$')


def patch(path):
    out, added = [], 0
    with open(path) as f:
        lines = f.read().split('\n')
    for line in lines:
        m = LINE.match(line)
        if m and not line.lstrip().startswith('#'):
            indent, dev, mnt, rest = m.groups()
            # skip remounts and Samsung's device-encryption ("usedm") path
            if mnt in EXT4_OPTS and not {'remount', 'usedm'} & set(rest.split()):
                out.append(f'{indent}mount ext4 {dev} {mnt} {EXT4_OPTS[mnt]}')
                added += 1
        out.append(line)
    with open(path, 'w') as f:
        f.write('\n'.join(out))
    return added


root = sys.argv[1]
total = 0
for rc in ('init.rc', 'lpm.rc'):
    p = os.path.join(root, rc)
    if os.path.exists(p):
        n = patch(p)
        print(f'{rc}: added {n} ext4 mount line(s)')
        total += n
if total == 0:
    sys.exit('no rfs mount lines found - is this the stock P1010 ramdisk?')
