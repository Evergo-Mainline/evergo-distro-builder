#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Build the evergo FAT32 ESP filesystem image.

The handset's UFS uses 4 KiB logical sectors, so the GPT esp partition is a
1 GiB FAT32 volume with BytsPerSec=4096 (see docs/DUAL-BOOT.md).  This tool
creates a filesystem image to write to /dev/disk/by-partlabel/esp (or
/dev/sdc61), NOT a whole-disk image.  It needs no root, mkfs.fat or mtools and
is deterministic for a given set of inputs.

Contents:
  /EFI/UniXNU/unixnu.toml  UniXNU menu entry (optional menu; the default UEFI
                           Boot#### option loads /linux/Image directly)
  /linux/Image             arm64 EFI-stub kernel + embedded initramfs
  /linux/evergo.dtb        external mainline device tree

FAT32 geometry: 4096-byte logical sectors, 1 sector (4 KiB) clusters,
32 reserved sectors, 2 FATs, FSINFO sector, backup boot sector.  The 1 GiB
image has ~261,600 data clusters, comfortably above the 65,525-cluster FAT32
minimum required by EDK2 EnhancedFatDxe and Linux vfat.

Usage:
  scripts/make-esp-image.py --image out/Image --dtb out/evergo.dtb \
      --config config/esp/unixnu.toml --out out/esp.img
  scripts/make-esp-image.py --check out/esp.img --image out/Image \
      --dtb out/evergo.dtb --config config/esp/unixnu.toml
"""
import argparse
import hashlib
import os
import struct
import sys
from pathlib import Path

SECTOR_SIZE = 4096
SECTORS_PER_CLUSTER = 1
RESERVED_SECTORS = 32
NUM_FATS = 2
ROOT_ENTRIES = 0
FSINFO_SECTOR = 1
BACKUP_BOOT_SECTOR = 6
DEFAULT_SIZE_MIB = 1024
DEFAULT_LABEL = "ESP"
VOLUME_ID = 0x45564752  # "EVGR"
DOS_TIME = 0x6000       # 12:00:00
DOS_DATE = ((2026 - 1980) << 9) | (1 << 5) | 1  # 2026-01-01, deterministic

DEFAULT_CONFIG = Path(__file__).resolve().parent.parent / "config" / "esp" / "unixnu.toml"

FAT32_MIN_CLUSTERS = 0xFFF5
FAT32_MAX_CLUSTERS = 0x0FFFFFF5
FAT32_END_OF_CHAIN = 0x0FFFFFFF
FAT32_BAD_CLUSTER = 0x0FFFFFF7
FAT32_END_MIN = 0x0FFFFFF8


def die(msg):
    raise SystemExit(f"make-esp-image: {msg}")


def u16(buf, off):
    return struct.unpack_from("<H", buf, off)[0]


def u32(buf, off):
    return struct.unpack_from("<I", buf, off)[0]


def put16(buf, off, value):
    struct.pack_into("<H", buf, off, value)


def put32(buf, off, value):
    struct.pack_into("<I", buf, off, value)


def read_file(path, what):
    p = Path(path)
    if not p.is_file():
        die(f"missing {what}: {p}")
    data = p.read_bytes()
    if not data:
        die(f"{what} is empty: {p}")
    return data


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1024 * 1024)
            if not chunk:
                break
            h.update(chunk)
    return h.hexdigest()


def lfn_checksum(short11):
    if len(short11) != 11:
        die("short name must be exactly 11 bytes")
    s = 0
    for b in short11:
        s = (((s & 1) << 7) + (s >> 1) + b) & 0xFF
    return s


def lfn_entries(name, short11):
    """Return VFAT long-file-name directory entries for *name*."""
    if len(short11) != 11:
        die("short name must be exactly 11 bytes")
    for ch in name:
        if ord(ch) > 0xFFFF:
            die(f"file name is not representable in VFAT: {name!r}")
    units = [ord(ch) for ch in name] + [0]
    count = (len(units) + 12) // 13
    units += [0xFFFF] * (count * 13 - len(units))
    csum = lfn_checksum(short11)
    out = bytearray()
    for seq in range(count, 0, -1):
        chunk = units[(seq - 1) * 13: seq * 13]
        e = bytearray(32)
        e[0] = seq | (0x40 if seq == count else 0)
        for i in range(5):
            struct.pack_into("<H", e, 1 + 2 * i, chunk[i])
        e[11] = 0x0F
        e[12] = 0
        e[13] = csum
        for i in range(6):
            struct.pack_into("<H", e, 14 + 2 * i, chunk[5 + i])
        struct.pack_into("<H", e, 26, 0)
        for i in range(2):
            struct.pack_into("<H", e, 28 + 2 * i, chunk[11 + i])
        out += e
    return bytes(out)


def dir_entry(short11, attr, cluster, size):
    """Return a 32-byte FAT directory entry (FAT32 cluster fields included)."""
    if len(short11) != 11:
        die("short name must be exactly 11 bytes")
    if cluster < 0 or cluster > 0xFFFFFFFF:
        die(f"invalid cluster number {cluster}")
    e = bytearray(32)
    e[0:11] = short11
    e[11] = attr
    e[12] = 0
    e[13] = 0
    put16(e, 14, DOS_TIME)
    put16(e, 16, DOS_DATE)
    put16(e, 18, DOS_DATE)
    put16(e, 20, (cluster >> 16) & 0xFFFF)
    put16(e, 22, DOS_TIME)
    put16(e, 24, DOS_DATE)
    put16(e, 26, cluster & 0xFFFF)
    put32(e, 28, size)
    return bytes(e)


def long_entry(name, short11, attr, cluster, size):
    return lfn_entries(name, short11) + dir_entry(short11, attr, cluster, size)


def short_name_83(name):
    """Map one of our simple names to an 8.3 short name (11 bytes).

    Names such as unixnu.toml have a four-character extension and get a
    standard ~1 alias; the VFAT LFN entry carries the real spelling.
    """
    if name.count(".") > 1 or "/" in name or "\\" in name:
        die(f"unsupported file name: {name!r}")
    if "." in name:
        base, ext = name.rsplit(".", 1)
    else:
        base, ext = name, ""
    base = base.upper()
    ext = ext.upper()
    allowed = set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-~!#$%&'()@^")
    if not base or any(ch not in allowed for ch in base + ext):
        die(f"name has characters requiring an unsupported short-name mapping: {name!r}")
    if len(base) > 8 or len(ext) > 3:
        base = base[:6] + "~1"
        ext = ext[:3]
    return (base.ljust(8) + ext.ljust(3)).encode("ascii")


def validate_label(label):
    label = label.strip().upper()
    if not 1 <= len(label) <= 11:
        die(f"volume label must be 1..11 characters (got {label!r})")
    allowed = set("ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-")
    if any(ch not in allowed for ch in label):
        die(f"volume label contains invalid characters: {label!r}")
    return label, label.encode("ascii").ljust(11, b" ")


def sector_count(size_mib):
    if size_mib <= 0:
        die("--size-mib must be positive")
    image_size = size_mib * 1024 * 1024
    if image_size % SECTOR_SIZE:
        die(f"image size {image_size} is not a multiple of {SECTOR_SIZE}")
    return image_size, image_size // SECTOR_SIZE


def fat32_geometry(total_sectors):
    """Return (fat_sectors, data_clusters, first_data_sector)."""
    if total_sectors <= RESERVED_SECTORS + NUM_FATS:
        die("image is too small for FAT32")
    fatsz = 1
    for _ in range(32):
        data_sectors = total_sectors - RESERVED_SECTORS - NUM_FATS * fatsz
        if data_sectors <= 0:
            die("image is too small for FAT32")
        clusters = data_sectors // SECTORS_PER_CLUSTER
        need = max(1, ((clusters + 2) * 4 + SECTOR_SIZE - 1) // SECTOR_SIZE)
        if need == fatsz:
            first_data = RESERVED_SECTORS + NUM_FATS * fatsz
            clusters = (total_sectors - first_data) // SECTORS_PER_CLUSTER
            return fatsz, clusters, first_data
        fatsz = need
    die("FAT32 geometry did not converge")


def build_image(out_path, kernel, dtb, config, size_mib, label_raw):
    if kernel[:2] != b"MZ":
        die("kernel Image does not start with MZ (missing EFI stub?)")
    if len(dtb) < 40 or dtb[:4] != b"\xd0\x0d\xfe\xed":
        die("DTB is not a flattened device tree (FDT magic d00dfeed missing)")
    if not config.strip():
        die("unixnu.toml is empty")

    label, label11 = validate_label(label_raw)
    image_size, total_sectors = sector_count(size_mib)
    fatsz, clusters, first_data_sector = fat32_geometry(total_sectors)
    if clusters < FAT32_MIN_CLUSTERS:
        die(f"only {clusters} clusters; FAT32 needs at least {FAT32_MIN_CLUSTERS} "
            f"(use at least ~256 MiB with 4 KiB sectors)")
    if clusters >= FAT32_MAX_CLUSTERS:
        die(f"too many clusters for FAT32: {clusters}")
    cluster_size = SECTOR_SIZE * SECTORS_PER_CLUSTER

    fat = [0] * (clusters + 2)
    fat[0] = 0x0FFFFFF8
    fat[1] = FAT32_END_OF_CHAIN
    next_cluster = 2
    used = 0

    def alloc_chain(n):
        nonlocal next_cluster, used
        if n < 1:
            die("cannot allocate zero clusters")
        start = next_cluster
        end = start + n - 1
        if end > clusters + 1:
            die(f"ESP payload does not fit in {size_mib} MiB: need through cluster "
                f"{end}, volume ends at {clusters + 1}")
        for c in range(start, end + 1):
            fat[c] = (c + 1) if c < end else FAT32_END_OF_CHAIN
        next_cluster = end + 1
        used += n
        return start

    root_cluster = alloc_chain(1)
    efi_cluster = alloc_chain(1)
    unixnu_cluster = alloc_chain(1)
    linux_cluster = alloc_chain(1)

    def alloc_file(data):
        n = (len(data) + cluster_size - 1) // cluster_size
        return alloc_chain(n)

    cfg_cluster = alloc_file(config)
    dtb_cluster = alloc_file(dtb)
    img_cluster = alloc_file(kernel)

    root_dir = (
        dir_entry(label11, 0x08, 0, 0)  # volume label
        + long_entry("EFI", short_name_83("EFI"), 0x10, efi_cluster, 0)
        + long_entry("linux", short_name_83("linux"), 0x10, linux_cluster, 0)
    )
    efi_dir = (
        dir_entry(b".          ", 0x10, efi_cluster, 0)
        + dir_entry(b"..         ", 0x10, 0, 0)
        + long_entry("UniXNU", short_name_83("UniXNU"), 0x10, unixnu_cluster, 0)
    )
    unixnu_dir = (
        dir_entry(b".          ", 0x10, unixnu_cluster, 0)
        + dir_entry(b"..         ", 0x10, efi_cluster, 0)
        + long_entry("unixnu.toml", short_name_83("unixnu.toml"), 0x20,
                     cfg_cluster, len(config))
    )
    linux_dir = (
        dir_entry(b".          ", 0x10, linux_cluster, 0)
        + dir_entry(b"..         ", 0x10, 0, 0)
        + long_entry("evergo.dtb", short_name_83("evergo.dtb"), 0x20,
                     dtb_cluster, len(dtb))
        + long_entry("Image", short_name_83("Image"), 0x20,
                     img_cluster, len(kernel))
    )
    dirs = {
        root_cluster: root_dir,
        efi_cluster: efi_dir,
        unixnu_cluster: unixnu_dir,
        linux_cluster: linux_dir,
    }
    for c, data in dirs.items():
        if len(data) > cluster_size:
            die(f"directory at cluster {c} exceeds one cluster")

    fat_bytes = bytearray(fatsz * SECTOR_SIZE)
    if len(fat) * 4 > len(fat_bytes):
        die("FAT is too small for the cluster count")
    for i, value in enumerate(fat):
        put32(fat_bytes, i * 4, value)

    free_count = clusters - used
    if 2 + used <= clusters + 1:
        next_free = 2 + used
    else:
        next_free = 0xFFFFFFFF

    boot = bytearray(SECTOR_SIZE)
    boot[0:3] = b"\xeb\x58\x90"
    boot[3:11] = b"MSWIN4.1"
    put16(boot, 11, SECTOR_SIZE)
    boot[13] = SECTORS_PER_CLUSTER
    put16(boot, 14, RESERVED_SECTORS)
    boot[16] = NUM_FATS
    put16(boot, 17, ROOT_ENTRIES)
    put16(boot, 19, 0)                       # TotSec16 = 0 -> use TotSec32
    boot[21] = 0xF8
    put16(boot, 22, 0)                       # FATSz16 = 0 -> FAT32
    put16(boot, 24, 63)
    put16(boot, 26, 255)
    put32(boot, 28, 0)                       # HiddenSectors
    put32(boot, 32, total_sectors)
    put32(boot, 36, fatsz)                   # FATSz32
    put16(boot, 40, 0)                       # ExtFlags: mirror enabled
    put16(boot, 42, 0)                       # FSVer
    put32(boot, 44, root_cluster)
    put16(boot, 48, FSINFO_SECTOR)
    put16(boot, 50, BACKUP_BOOT_SECTOR)
    boot[64] = 0x80                          # DrvNum
    boot[66] = 0x29                          # BootSig
    put32(boot, 67, VOLUME_ID)
    boot[71:82] = label11
    boot[82:90] = b"FAT32   "
    boot[510:512] = b"\x55\xaa"              # classic FAT boot signature

    fsinfo = bytearray(SECTOR_SIZE)
    put32(fsinfo, 0, 0x41615252)             # LeadSig
    put32(fsinfo, 484, 0x61417272)           # StrucSig
    put32(fsinfo, 488, free_count)
    put32(fsinfo, 492, next_free)
    put32(fsinfo, 508, 0xAA550000)           # InfoEndSignature

    first_data_off = first_data_sector * SECTOR_SIZE

    def cluster_off(c):
        return first_data_off + (c - 2) * cluster_size

    out = Path(out_path)
    out.parent.mkdir(parents=True, exist_ok=True)
    tmp = out.with_name(out.name + ".tmp")
    try:
        with open(tmp, "wb") as f:
            f.truncate(image_size)
            f.seek(0)
            f.write(boot)
            f.seek(FSINFO_SECTOR * SECTOR_SIZE)
            f.write(fsinfo)
            f.seek(BACKUP_BOOT_SECTOR * SECTOR_SIZE)
            f.write(boot)
            f.seek((BACKUP_BOOT_SECTOR + 1) * SECTOR_SIZE)
            f.write(fsinfo)
            fat1_off = RESERVED_SECTORS * SECTOR_SIZE
            fat2_off = (RESERVED_SECTORS + fatsz) * SECTOR_SIZE
            f.seek(fat1_off)
            f.write(fat_bytes)
            f.seek(fat2_off)
            f.write(fat_bytes)

            for c, data in dirs.items():
                f.seek(cluster_off(c))
                f.write(data)

            for c, data in ((cfg_cluster, config),
                            (dtb_cluster, dtb),
                            (img_cluster, kernel)):
                # Chains are contiguous; write cluster by cluster to keep the
                # write helper honest if that ever changes.
                pos = 0
                cur = c
                while pos < len(data):
                    f.seek(cluster_off(cur))
                    f.write(data[pos:pos + cluster_size])
                    pos += cluster_size
                    if pos < len(data):
                        cur = fat[cur]
                        if not 2 <= cur <= clusters + 1:
                            die("internal error: broken cluster chain")
        os.replace(tmp, out)
    finally:
        try:
            if tmp.exists():
                tmp.unlink()
        except OSError:
            pass

    print(f"image      {out} ({image_size} bytes)")
    print(f"filesystem FAT32, {SECTOR_SIZE}-byte sectors, {cluster_size}-byte clusters, "
          f"label {label}")
    print(f"geometry   reserved={RESERVED_SECTORS} fats={NUM_FATS} fat_sectors={fatsz} "
          f"data_clusters={clusters} free={free_count}")
    print(f"files      /linux/Image={len(kernel)}  /linux/evergo.dtb={len(dtb)}  "
          f"/EFI/UniXNU/unixnu.toml={len(config)}")
    verify_image(out, kernel, dtb, config, label)


def decode_short_name(name11):
    base = name11[:8].decode("ascii", "replace").rstrip()
    ext = name11[8:11].decode("ascii", "replace").rstrip()
    return base + ("." + ext if ext else "")


def verify_image(path, expected_kernel=None, expected_dtb=None,
                 expected_config=None, expected_label=None):
    p = Path(path)
    if not p.is_file():
        die(f"missing ESP image: {p}")
    file_size = p.stat().st_size
    if file_size < SECTOR_SIZE:
        die(f"ESP image is too small: {file_size} bytes")

    with open(p, "rb") as f:
        head = f.read(SECTOR_SIZE)
        if len(head) < SECTOR_SIZE:
            die("cannot read FAT boot sector")
        bps = u16(head, 11)
        if bps != SECTOR_SIZE:
            die(f"logical sector size is {bps}, expected {SECTOR_SIZE} for UFS ESP")
        spc = head[13]
        if spc == 0 or (spc & (spc - 1)) != 0:
            die(f"invalid sectors per cluster: {spc}")
        reserved = u16(head, 14)
        num_fats = head[16]
        root_entries = u16(head, 17)
        tot16 = u16(head, 19)
        media = head[21]
        fatsz16 = u16(head, 22)
        tot32 = u32(head, 32)
        fatsz = u32(head, 36)
        ext_flags = u16(head, 40)
        fsver = u16(head, 42)
        root_cluster = u32(head, 44)
        fsinfo_sec = u16(head, 48)
        backup_sec = u16(head, 50)
        boot_label = head[71:82].decode("ascii", "replace").rstrip()
        fs_type = head[82:90]

        if reserved != RESERVED_SECTORS or num_fats != NUM_FATS:
            die(f"unexpected geometry: reserved={reserved} fats={num_fats}")
        if root_entries != 0 or tot16 != 0 or fatsz16 != 0:
            die("BPB is not a FAT32 volume (RootEntCnt/TotSec16/FATSz16 must be 0)")
        if media != 0xF8:
            die(f"unexpected media byte {media:#x}")
        if ext_flags & 0x80:
            die("FAT mirroring is disabled in BPB ExtendedFlags")
        if fsver != 0:
            die(f"unsupported FAT32 FSVer {fsver}")
        if fs_type != b"FAT32   ":
            die(f"BPB file system type is {fs_type!r}, expected b'FAT32   '")
        if head[510:512] != b"\x55\xaa":
            die("FAT boot signature 55 AA missing at offset 510")
        if backup_sec != BACKUP_BOOT_SECTOR:
            die(f"backup boot sector is {backup_sec}, expected {BACKUP_BOOT_SECTOR}")
        if root_cluster != 2:
            die(f"root directory cluster is {root_cluster}, expected 2")
        if fsinfo_sec != FSINFO_SECTOR:
            die(f"FSInfo sector is {fsinfo_sec}, expected {FSINFO_SECTOR}")
        total_sectors = tot32
        if total_sectors == 0 or file_size != total_sectors * bps:
            die(f"image size {file_size} does not match BPB total sectors "
                f"{total_sectors} x {bps}")

        exp_fatsz, clusters, first_data_sector = fat32_geometry(total_sectors)
        if fatsz != exp_fatsz:
            die(f"FAT size {fatsz} does not match geometry {exp_fatsz}")
        if clusters < FAT32_MIN_CLUSTERS or clusters >= FAT32_MAX_CLUSTERS:
            die(f"cluster count {clusters} is not valid FAT32")
        first_data = (reserved + num_fats * fatsz)
        if first_data != first_data_sector:
            die("internal first data sector mismatch")
        cluster_size = bps * spc
        if cluster_size != SECTOR_SIZE * SECTORS_PER_CLUSTER:
            die(f"unexpected cluster size {cluster_size}")

        if expected_label is not None:
            _, exp_label11 = validate_label(expected_label)
            if boot_label != exp_label11.decode("ascii").rstrip():
                die(f"volume label {boot_label!r} does not match expected "
                    f"{expected_label!r}")

        # Backup boot sector and FSInfo copies.
        f.seek(BACKUP_BOOT_SECTOR * bps)
        backup_boot = f.read(bps)
        if backup_boot != head:
            die("backup boot sector does not match the primary boot sector")
        f.seek(FSINFO_SECTOR * bps)
        fsinfo = f.read(bps)
        if len(fsinfo) != bps:
            die("cannot read FSInfo sector")
        if (u32(fsinfo, 0) != 0x41615252 or
                u32(fsinfo, 484) != 0x61417272 or
                u32(fsinfo, 508) != 0xAA550000):
            die("FSInfo signatures are invalid")
        free_count = u32(fsinfo, 488)
        next_free = u32(fsinfo, 492)
        f.seek((BACKUP_BOOT_SECTOR + 1) * bps)
        backup_fsinfo = f.read(bps)
        if backup_fsinfo != fsinfo:
            die("backup FSInfo sector does not match the primary FSInfo")

        # FAT copies and entries.
        f.seek(reserved * bps)
        fat1 = f.read(fatsz * bps)
        f.seek((reserved + fatsz) * bps)
        fat2 = f.read(fatsz * bps)
        if fat1 != fat2:
            die("FAT copies differ")
        if len(fat1) != fatsz * bps:
            die("short read on FAT copy")
        if (clusters + 2) * 4 > len(fat1):
            die("FAT too small for computed cluster count")
        fat = list(struct.unpack_from(f"<{clusters + 2}I", fat1, 0))
        if (fat[0] & 0xFF) != media:
            die("FAT[0] media byte does not match BPB media")
        if (fat[1] & 0x0FFFFFFF) != FAT32_END_OF_CHAIN:
            die("FAT[1] is not an end-of-chain reserved entry")

        actual_free = sum(1 for value in fat[2:clusters + 2]
                          if (value & 0x0FFFFFFF) == 0)
        if free_count != actual_free:
            die(f"FSInfo free count {free_count} != FAT free entries {actual_free}")
        if next_free != 0xFFFFFFFF:
            if not (2 <= next_free <= clusters + 1):
                die(f"FSInfo next free cluster {next_free} is out of range")
            if (fat[next_free] & 0x0FFFFFFF) != 0:
                die(f"FSInfo next free cluster {next_free} is allocated")

        def cluster_off(c):
            if not (2 <= c <= clusters + 1):
                die(f"cluster {c} is out of range 2..{clusters + 1}")
            return (first_data + (c - 2) * spc) * bps

        def chain(c):
            if c == 0:
                return []
            seen = set()
            result = []
            while True:
                if not (2 <= c <= clusters + 1):
                    die(f"cluster chain references invalid cluster {c}")
                if c in seen:
                    die(f"cluster chain loop at cluster {c}")
                seen.add(c)
                result.append(c)
                value = fat[c] & 0x0FFFFFFF
                if value == 0:
                    die(f"cluster {c} is marked free in its chain")
                if value >= FAT32_END_MIN:
                    break
                if value == FAT32_BAD_CLUSTER:
                    die(f"cluster chain hits bad cluster {c}")
                if value > clusters + 1:
                    die(f"cluster chain points past end: {value}")
                c = value
            return result

        def read_chain(c):
            chunks = []
            for cluster in chain(c):
                f.seek(cluster_off(cluster))
                chunk = f.read(cluster_size)
                if len(chunk) != cluster_size:
                    die(f"short read at cluster {cluster}")
                chunks.append(chunk)
            return b"".join(chunks)

        def read_dir(start):
            raw = read_chain(start)
            entries = {}
            labels = []
            lfn_units = {}
            lfn_sum = None
            for off in range(0, len(raw), 32):
                e = raw[off:off + 32]
                first = e[0]
                if first == 0x00:
                    break
                if first == 0xE5:
                    lfn_units = {}
                    lfn_sum = None
                    continue
                attr = e[11]
                if attr == 0x0F:
                    seq = first & 0x1F
                    if seq == 0:
                        die("invalid LFN sequence 0")
                    if first & 0x40:
                        lfn_units = {}
                        lfn_sum = e[13]
                    if lfn_sum is None:
                        die("LFN entry without start marker")
                    units = []
                    for uoff in (1, 3, 5, 7, 9, 14, 16, 18, 20, 22, 24, 28, 30):
                        units.append(u16(e, uoff))
                    lfn_units[seq] = units
                    continue
                name11 = e[0:11]
                if attr & 0x08:
                    labels.append(name11.decode("ascii", "replace").rstrip())
                    lfn_units = {}
                    lfn_sum = None
                    continue
                cluster = (u16(e, 20) << 16) | u16(e, 26)
                size = u32(e, 28)
                short = decode_short_name(name11)
                name = short
                if lfn_units:
                    maxseq = max(lfn_units)
                    if set(lfn_units) != set(range(1, maxseq + 1)):
                        die("incomplete LFN sequence")
                    if lfn_sum != lfn_checksum(name11):
                        die(f"LFN checksum mismatch for {short!r}")
                    chars = []
                    for seq in range(1, maxseq + 1):
                        chars.extend(lfn_units[seq])
                    lfn = []
                    for unit in chars:
                        if unit == 0:
                            break
                        if unit != 0xFFFF:
                            lfn.append(chr(unit))
                    name = "".join(lfn)
                    lfn_units = {}
                    lfn_sum = None
                if name in (".", ".."):
                    continue
                kind = "dir" if attr & 0x10 else ("file" if attr & 0x20 else "other")
                entries[name.upper()] = (kind, cluster, size)
            return entries, labels

        root_entries_map, root_labels = read_dir(root_cluster)
        if boot_label not in root_labels:
            die(f"root directory volume label {root_labels!r} does not match BPB "
                f"label {boot_label!r}")

        def find_dir(entries, name, where):
            item = entries.get(name.upper())
            if item is None or item[0] != "dir":
                die(f"missing directory {where}/{name}")
            return item[1]

        def find_file(entries, name, where):
            item = entries.get(name.upper())
            if item is None or item[0] != "file":
                die(f"missing file {where}/{name}")
            return item

        efi_cluster = find_dir(root_entries_map, "EFI", "/")
        efi_entries, _ = read_dir(efi_cluster)
        unixnu_cluster = find_dir(efi_entries, "UniXNU", "/EFI")
        unixnu_entries, _ = read_dir(unixnu_cluster)
        cfg_entry = find_file(unixnu_entries, "unixnu.toml", "/EFI/UniXNU")
        linux_cluster = find_dir(root_entries_map, "linux", "/")
        linux_entries, _ = read_dir(linux_cluster)
        dtb_entry = find_file(linux_entries, "evergo.dtb", "/linux")
        img_entry = find_file(linux_entries, "Image", "/linux")

        def read_file_entry(entry, name):
            _, start_cluster, size = entry
            if size == 0:
                if start_cluster != 0:
                    die(f"{name}: empty file has non-zero cluster")
                return b""
            if start_cluster == 0:
                die(f"{name}: non-empty file has zero start cluster")
            clusters_list = chain(start_cluster)
            need = (size + cluster_size - 1) // cluster_size
            if len(clusters_list) != need:
                die(f"{name}: size {size} needs {need} clusters, chain has "
                    f"{len(clusters_list)}")
            data = read_chain(start_cluster)
            return data[:size]

        img = read_file_entry(img_entry, "/linux/Image")
        dtb = read_file_entry(dtb_entry, "/linux/evergo.dtb")
        cfg = read_file_entry(cfg_entry, "/EFI/UniXNU/unixnu.toml")

        if img[:2] != b"MZ":
            die("/linux/Image does not start with MZ (not an EFI-stub kernel)")
        if len(dtb) < 40 or dtb[:4] != b"\xd0\x0d\xfe\xed":
            die("/linux/evergo.dtb is not a flattened device tree")
        if not cfg.strip():
            die("/EFI/UniXNU/unixnu.toml is empty")
        if b'type = "linux"' not in cfg or b'path = "/linux/Image"' not in cfg:
            die("/EFI/UniXNU/unixnu.toml has no Linux entry for /linux/Image")

        if expected_kernel is not None and img != expected_kernel:
            die("/linux/Image contents do not match the input kernel")
        if expected_dtb is not None and dtb != expected_dtb:
            die("/linux/evergo.dtb contents do not match the input DTB")
        if expected_config is not None and cfg != expected_config:
            die("/EFI/UniXNU/unixnu.toml contents do not match the input config")

    print(f"verified   {p} ({file_size} bytes)")
    print(f"format     FAT32, {bps}-byte sectors, {cluster_size}-byte clusters, "
          f"label {boot_label}, clusters {clusters}, free {actual_free}")
    print(f"entries    /linux/Image={len(img)}  /linux/evergo.dtb={len(dtb)}  "
          f"/EFI/UniXNU/unixnu.toml={len(cfg)}")
    print(f"sha256     {sha256_file(p)}")


def main():
    ap = argparse.ArgumentParser(
        description="Build/check the evergo FAT32 ESP filesystem image")
    ap.add_argument("--image",
                    help="kernel Image input (or expected Image with --check)")
    ap.add_argument("--dtb",
                    help="evergo.dtb input (or expected DTB with --check)")
    ap.add_argument("--config", default=None,
                    help=f"unixnu.toml (default: {DEFAULT_CONFIG})")
    ap.add_argument("--out", help="output filesystem image (e.g. out/esp.img)")
    ap.add_argument("--size-mib", type=int, default=DEFAULT_SIZE_MIB,
                    help=f"image size in MiB (default: {DEFAULT_SIZE_MIB})")
    ap.add_argument("--label", default=DEFAULT_LABEL,
                    help=f"FAT volume label (default: {DEFAULT_LABEL})")
    ap.add_argument("--check", metavar="IMAGE",
                    help="verify an existing ESP image instead of building one")
    args = ap.parse_args()

    if args.check:
        kernel = read_file(args.image, "kernel Image") if args.image else None
        dtb = read_file(args.dtb, "evergo DTB") if args.dtb else None
        config = read_file(args.config, "unixnu.toml") if args.config else None
        verify_image(args.check, kernel, dtb, config, args.label)
        return

    if not args.image or not args.dtb or not args.out:
        ap.error("--image, --dtb and --out are required unless --check is used")
    config_path = Path(args.config) if args.config else DEFAULT_CONFIG
    kernel = read_file(args.image, "kernel Image")
    dtb = read_file(args.dtb, "evergo DTB")
    config = read_file(config_path, "unixnu.toml")
    build_image(args.out, kernel, dtb, config, args.size_mib, args.label)


if __name__ == "__main__":
    try:
        main()
    except BrokenPipeError:
        sys.exit(1)
