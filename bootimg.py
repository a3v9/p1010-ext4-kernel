#!/usr/bin/env python3
"""Android boot image (v0) unpack/pack, defaulting to GT-P1010 stock layout.

  bootimg.py unpack <boot.img> <outdir>
  bootimg.py pack   --kernel zImage --ramdisk ramdisk.gz -o boot.img [--max-size N]

Stock P1010 NORMALBOOT header (P1010XXKPO): base 0x81800000, kernel +0x8000,
ramdisk +0x1000000, second +0xf00000, tags +0x100, page 4096, empty cmdline.
NORMALBOOT is 30 x 256 KiB OneNAND units = 7,864,320 bytes (from the PIT).
"""
import argparse
import hashlib
import os
import struct
import sys

P1010_NORMALBOOT_SIZE = 30 * 256 * 1024
HDR = struct.Struct('<8s10I16s512s32s')


def pad(n, page):
    return (page - n % page) % page


def unpack(img, out):
    d = open(img, 'rb').read()
    (magic, ks, ka, rs, ra, ss, sa, ta, ps, _, _, name, cmd, _id) = HDR.unpack_from(d)
    assert magic == b'ANDROID!', 'not an Android boot image'
    os.makedirs(out, exist_ok=True)
    o = ps
    open(os.path.join(out, 'kernel'), 'wb').write(d[o:o + ks]); o += ks + pad(ks, ps)
    open(os.path.join(out, 'ramdisk.gz'), 'wb').write(d[o:o + rs]); o += rs + pad(rs, ps)
    if ss:
        open(os.path.join(out, 'second'), 'wb').write(d[o:o + ss])
    print(f'kernel_addr={ka:#x} ramdisk_addr={ra:#x} second_addr={sa:#x} tags_addr={ta:#x} '
          f'pagesize={ps} cmdline={cmd.rstrip(b"\0").decode()!r}')


def pack(a):
    k = open(a.kernel, 'rb').read()
    r = open(a.ramdisk, 'rb').read()
    s = b''
    ps = a.pagesize
    sha = hashlib.sha1()
    for blob in (k, r, s):
        sha.update(blob)
        sha.update(struct.pack('<I', len(blob)))
    hdr = HDR.pack(b'ANDROID!', len(k), a.base + a.kernel_offset, len(r), a.base + a.ramdisk_offset,
                   len(s), a.base + a.second_offset, a.base + a.tags_offset, ps, 0, 0,
                   a.board.encode(), a.cmdline.encode(), sha.digest())
    out = bytearray(hdr) + b'\0' * pad(len(hdr), ps)
    for blob in (k, r):
        out += blob + b'\0' * pad(len(blob), ps)
    if len(out) > a.max_size:
        sys.exit(f'ERROR: boot image is {len(out)} bytes, partition holds {a.max_size}')
    open(a.output, 'wb').write(out)
    print(f'{a.output}: {len(out)} bytes ({a.max_size - len(out)} bytes free in NORMALBOOT)')


p = argparse.ArgumentParser()
sub = p.add_subparsers(dest='cmd', required=True)
u = sub.add_parser('unpack'); u.add_argument('img'); u.add_argument('out')
k = sub.add_parser('pack')
k.add_argument('--kernel', required=True); k.add_argument('--ramdisk', required=True)
k.add_argument('-o', '--output', required=True)
k.add_argument('--base', type=lambda x: int(x, 0), default=0x81800000)
k.add_argument('--kernel-offset', type=lambda x: int(x, 0), default=0x00008000)
k.add_argument('--ramdisk-offset', type=lambda x: int(x, 0), default=0x01000000)
k.add_argument('--second-offset', type=lambda x: int(x, 0), default=0x00f00000)
k.add_argument('--tags-offset', type=lambda x: int(x, 0), default=0x00000100)
k.add_argument('--pagesize', type=int, default=4096)
k.add_argument('--board', default=''); k.add_argument('--cmdline', default='')
k.add_argument('--max-size', type=int, default=P1010_NORMALBOOT_SIZE)
a = p.parse_args()
unpack(a.img, a.out) if a.cmd == 'unpack' else pack(a)
