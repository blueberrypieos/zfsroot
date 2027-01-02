#!/usr/bin/python3
# SPDX-License-Identifier: BSD-2-Clause
# Copyright (c) 2027 The Blueberry Pie OS Authors
# usage: python3 tests/grow-partition.py
from pathlib import Path
import struct
import subprocess
import tempfile
import uuid
import zlib

source = Path(__file__).resolve().parents[1] / "libexec/pie-grow-partition.c"
disk_guid = uuid.UUID("9aca35a7-0f48-51bf-85e1-ce97d9283284").bytes_le
root = 163840 + 1048576
old = root + 8192
count = old + 8192


def entry(name, first, last, kind="c12a7328-f81f-11d2-ba4b-00a0c93ec93b", guid=None):
    return struct.pack("<16s16sQQQ72s", uuid.UUID(kind).bytes_le,
                       uuid.UUID(guid).bytes_le if guid else uuid.UUID(int=first).bytes_le,
                       first, last, 0, name.encode("utf-16-le"))


uboot = entry("uboot", 16384, 24575, "a60b0000-0000-4c7e-8000-015e00004db7",
              "7d0d0b55-3a81-51a3-8d9a-f5879dced4ce")
kernel = "fe3a2a5d-4f32-41a7-b725-accc3285a309"
kernels = entry("KERN-A", 32768, 98303, kernel) + entry("KERN-B", 98304, 163839, kernel)
common = entry("PIEBOOT", 163840, root - 1) + kernels
five = common + uboot + bytes(123 * 128) + entry("extra", 24576, 32767)


def header(n, entries, backup=False, guid=disk_guid):
    here, other, table = (n - 1, 1, n - 33) if backup else (1, n - 1, 2)
    h = bytearray(512)
    struct.pack_into("<8sIIIIQQQQ16sQIII", h, 0, b"EFI PART", 65536, 92, 0, 0,
                     here, other, 34, n - 34, guid, table, 128, 128, zlib.crc32(entries))
    struct.pack_into("<I", h, 16, zlib.crc32(h[:92]))
    return h


def check(name, parts, ok=True, guid=disk_guid, damage=None, backup=None, shrink=0, plain=False, back_guid=disk_guid):
    entries = parts.ljust(16384, b"\0")
    h = header(count if shrink else old, entries, guid=guid)
    if damage is not None:
        h[damage] ^= 1
        if damage == 88:
            h[16:20] = bytes(4)
            struct.pack_into("<I", h, 16, zlib.crc32(h[:92]))
    mbr = bytearray(512)
    mbr[510:] = b"\x55\xaa"
    fat = 32768 if parts == uboot else 163840
    struct.pack_into("<B3xII", mbr, 450, 12, fat, root - fat)
    struct.pack_into("<B3xII", mbr, 466, 191, root, old - 2048 - root - shrink)
    if plain:
        h, entries = bytes(512), bytes(14 * 512) + (b"eGON.BT0" if plain == "loader" else b"").ljust(18 * 512, b"\0")
    front = mbr + h + entries
    tail = bytearray(b"x" * (2048 * 512))
    if backup is not None:
        back = backup.ljust(16384, b"\0")
        tail[-33 * 512:] = back + header(count, back, True, back_guid)
    labels = b"y" * (1024 * 512)
    with disk.open("w+b") as f:
        f.write(front)
        f.seek((count - 3072) * 512)
        f.write(labels + tail)
        f.flush()
        result = subprocess.run([program, disk, "2"], capture_output=True)
        assert result.returncode == (0 if ok else 1), (name, result.stdout, result.stderr)
        if ok:
            mbr[467:470] = b"\xfe\xff\xff"
            struct.pack_into("<I", mbr, 474, count - 2048 - root)
            front = mbr + (h if plain else header(count, entries)) + entries
            labels = bytes(len(labels))
            tail = bytes((2048 - 33) * 512) + (bytes(16384) if plain else entries) + (h if plain else header(count, entries, True))
        f.seek(0)
        assert f.read(len(front)) == front, name
        f.seek((count - 3072) * 512)
        assert f.read() == labels + tail, name
    print("PASS", name)


with tempfile.TemporaryDirectory() as temp:
    base = Path(temp)
    program, disk = base / "grow", base / "disk"
    with (base / "disks2").open("wb") as f:
        f.truncate((count - 2048 - root) * 512)
    (base / "sys").mkdir()
    (base / "sys/disk.h").write_text("""
#include <stdarg.h>
#include <sys/ioctl.h>
#include <sys/stat.h>
#define O_SHLOCK 0
#define DKIOCGETBLOCKCOUNT 1
#define DKIOCGETBLOCKSIZE 2
#define DKIOCSYNCHRONIZECACHE 3
#define ioctl disk_ioctl
static int disk_ioctl(int fd, int op, ...)
{
    struct stat st;
    if (fstat(fd, &st) != 0)
        return -1;
    va_list args;
    va_start(args, op);
    if (op == DKIOCGETBLOCKCOUNT)
        *va_arg(args, uint64_t *) = st.st_size / 512;
    if (op == DKIOCGETBLOCKSIZE)
        *va_arg(args, uint32_t *) = 512;
    va_end(args);
    return 0;
}
""")
    subprocess.run(["/usr/bin/cc", "-std=gnu11", "-Wall", "-Wextra", "-Werror", "-I", base,
                    source, "-o", program], check=True)
    check("old", uboot)
    check("old with kernels", uboot + kernels)
    check("common", common)
    check("RG353V", common + uboot)
    check("five entries", five)
    check("overlap", common + entry("extra", 30000, 32768), False)
    check("inside root", common + entry("extra", root, root + 1), False)
    check("inside GPT", common + entry("extra", 33, 50), False)
    check("reversed", common + entry("extra", 100, 99), False)
    check("partition after shrunken root", common + entry("data", old - 4096, count - 2049),
          False, backup=common, shrink=2048)
    check("overlap with stale backup", common + entry("extra", 30000, 32768), False, backup=common)
    check("inside root with stale backup", common + entry("extra", root, root + 1), False, backup=common)
    check("wrong disk GUID", common, False, guid=bytes(16), backup=common)
    check("bad header CRC", common, False, damage=16)
    check("bad entries CRC", common, False, damage=88)
    check("recover from backup", five, damage=16, backup=five)
    check("recover missing signature", common, damage=0, backup=common)
    check("reject unsafe backup without primary signature", common, False, damage=0,
          backup=common + entry("extra", root, root))
    check("recover entries from backup", five, damage=88, backup=five)
    check("keep newer primary", five, backup=common)
    check("reject bad backup", common, False, damage=16, backup=common + entry("extra", root, root))
    check("no GPT", b"", plain=True)
    check("no GPT and an old foreign backup", b"", plain=True, backup=common, back_guid=bytes(16))
    check("no GPT and an old backup that does not fit", b"", plain=True, backup=common + entry("extra", root, root))
    check("loader, no GPT and an old foreign backup", b"", plain="loader", backup=common, back_guid=bytes(16))
