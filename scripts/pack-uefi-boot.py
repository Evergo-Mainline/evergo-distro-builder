#!/usr/bin/env python3
# SPDX-License-Identifier: GPL-3.0-or-later
"""Package the evergo UEFI FD + BootShim into the validated boot_b image layout.

The stock evergo boot_a image is a 128 MiB Android boot v2 image:
  header (2 KiB) + gzip(kernel) + appended vendor FDT + ramdisk + dt table
  + AVB0 vbmeta (page aligned) + zero padding + AVBf footer (last 64 bytes)

The UEFI image replaces header/kernel/ramdisk/dtb-content and keeps the stock
header load addresses, appended vendor FDT, vendor dt table, AVB0 metadata and
AVBf footer.  This mirrors the hardware-validated boot-uefi-v76 layout, but
needs only the compact templates in config/uefi/ instead of the full 128 MiB
stock boot image.  The unused padding outside the header-declared regions is
zero-filled instead of copying stale stock kernel bytes from the template.

Usage:
  scripts/pack-uefi-boot.py --fd SILICIUM_UEFI.fd --shim BootShim.bin \
      --dtb evergo.dtb --out boot-uefi.img \
      [--build-label uefi-<sha>] [--stamp-date YYYY-MM-DD] \
      [--template-dir config/uefi] [--partition-size 134217728]
"""
import argparse
import datetime
import gzip
import hashlib
import os
import struct
from pathlib import Path

H = 2048
PARTITION_SIZE = 134217728
FD_SIZE = 0x200000
STAMP_TAG = "EVERGO366"
STAMP_NOTE = "uefi-baseline shim+fd"
DEFAULT_TEMPLATE_DIR = Path(__file__).resolve().parent.parent / "config" / "uefi"


def die(msg):
    raise SystemExit(f"pack-uefi-boot: {msg}")


def align(x, page=H):
    return (x + page - 1) // page * page


def pad_page(blob):
    return blob + b"\0" * (align(len(blob)) - len(blob))


def read_file(path, what):
    p = Path(path)
    if not p.is_file():
        die(f"missing {what}: {p}")
    return p.read_bytes()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--fd", required=True, help="2 MiB SILICIUM_UEFI.fd")
    ap.add_argument("--shim", required=True, help="BootShim.bin")
    ap.add_argument("--dtb", required=True, help="evergo.dtb (FDT blob)")
    ap.add_argument("--out", required=True, help="output boot-uefi.img")
    ap.add_argument("--template-dir", default=str(DEFAULT_TEMPLATE_DIR))
    ap.add_argument("--partition-size", type=int, default=PARTITION_SIZE)
    ap.add_argument("--build-label",
                    default=os.environ.get("UEFI_BUILD_LABEL", "uefi"))
    ap.add_argument("--stamp-date",
                    default=os.environ.get(
                        "UEFI_BUILD_DATE",
                        datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")))
    args = ap.parse_args()

    td = Path(args.template_dir)
    header_t = read_file(td / "boot_header.bin", "boot header template")
    vendor_fdt = read_file(td / "vendor_dtb.bin", "appended vendor FDT template")
    table = read_file(td / "dt_table.bin", "vendor dt table template")
    vbmeta = read_file(td / "avb_vbmeta.bin", "AVB vbmeta template")
    footer = read_file(td / "avb_footer.bin", "AVB footer template")
    fd = read_file(args.fd, "UEFI FD")
    shim = read_file(args.shim, "BootShim")
    dtb = read_file(args.dtb, "evergo DTB")

    # --- validate inputs/templates -----------------------------------------
    if len(header_t) < H or header_t[:8] != b"ANDROID!":
        die("boot header template is not an Android boot image header")
    if struct.unpack_from("<I", header_t, 36)[0] != H:
        die("boot header template page size is not 2048")
    if struct.unpack_from("<I", header_t, 40)[0] != 2:
        die("boot header template is not Android boot v2")
    if vendor_fdt[:4] != b"\xd0\x0d\xfe\xed":
        die("vendor_dtb template is not a flattened device tree")
    if vbmeta[:4] != b"AVB0":
        die("avb_vbmeta template does not start with AVB0")
    if len(footer) != 64 or footer[:4] != b"AVBf":
        die("avb_footer template is not 64-byte AVBf footer")
    _, _, _, original_size, vbmeta_off, vbmeta_size = struct.unpack_from(">4sIIQQQ", footer)
    if vbmeta_size != len(vbmeta):
        die(f"AVB footer vbmeta_size {vbmeta_size} != template size {len(vbmeta)}")
    if vbmeta_off + vbmeta_size > args.partition_size - 64:
        die("AVB metadata does not fit before the footer")
    if original_size > vbmeta_off:
        die("AVB footer original_image_size overlaps vbmeta")
    if len(fd) != FD_SIZE:
        die(f"FD is {len(fd):#x} bytes, expected {FD_SIZE:#x}")
    if len(shim) < 0x40 or shim[0x38:0x3c] != b"ARM\x64":
        die("BootShim has no ARM64 Image header (built with --no-kernel-header?)")
    if not dtb or dtb[:4] != b"\xd0\x0d\xfe\xed":
        die("--dtb is not a flattened device tree (FDT)")
    if len(dtb) > 64 * 1024 * 1024:
        die("ramdisk DTB exceeds LK's 64 MiB ramdisk window")

    # BootShim's image_size (offset 0x10) is patched to shim + FD, as in the
    # validated host packer.  BootShim.S reserves it as zero at assembly time.
    shim_img = bytearray(shim)
    old_size = struct.unpack_from("<Q", shim_img, 0x10)[0]
    if old_size != 0:
        die(f"BootShim image_size is already {old_size:#x}, expected 0")
    image_size = len(shim_img) + len(fd)
    struct.pack_into("<Q", shim_img, 0x10, image_size)
    shim_img = bytes(shim_img)

    kernel_gz = gzip.compress(shim_img + fd, compresslevel=9, mtime=0)
    kernel = kernel_gz + vendor_fdt
    ramdisk = dtb

    # --- build the Android boot v2 header ----------------------------------
    hdr = bytearray(header_t[:H])
    struct.pack_into("<I", hdr, 8, len(kernel))
    struct.pack_into("<I", hdr, 16, len(ramdisk))
    struct.pack_into("<I", hdr, 24, 0)          # second_size
    struct.pack_into("<I", hdr, 1632, 0)        # recovery_dtbo_size
    struct.pack_into("<Q", hdr, 1636, 0)        # recovery_dtbo_offset
    struct.pack_into("<I", hdr, 1644, 1660)     # header_size
    struct.pack_into("<I", hdr, 1648, len(table))
    tags = struct.unpack_from("<I", header_t, 32)[0]
    struct.pack_into("<Q", hdr, 1652, tags)

    prefix = bytes(hdr) + kernel
    prefix = pad_page(prefix)
    ramdisk_off = len(prefix)
    prefix += ramdisk
    prefix = pad_page(prefix)
    dtb_off = len(prefix)
    prefix += table
    end = len(prefix)
    if end > original_size:
        die(f"content ends at {end:#x}, beyond stock original_image_size {original_size:#x}")

    image = bytearray(args.partition_size)
    image[:end] = prefix
    image[vbmeta_off:vbmeta_off + vbmeta_size] = vbmeta
    image[-64:] = footer

    stamp_off = align(end)
    content_sha = hashlib.sha256(bytes(image[:end])).hexdigest()
    stamp = (
        f"<<< evergo-build stamp={STAMP_TAG} build={args.build_label} "
        f"date={args.stamp_date} kernel={len(kernel)} ramdisk={len(ramdisk)} "
        f"dtb={len(table)} content_sha256={content_sha[:16]} "
        f"offset=0x{stamp_off:x} {STAMP_NOTE} >>>\n"
    ).encode()
    if stamp_off < end or stamp_off + len(stamp) > original_size:
        die("build stamp does not fit in the padding before AVB metadata")
    image[stamp_off:stamp_off + len(stamp)] = stamp

    out = bytes(image)
    # --- self-check: unpack what we are about to write ---------------------
    if out[:8] != b"ANDROID!" or out[-64:] != footer:
        die("self-check: header/footer mismatch")
    if out[vbmeta_off:vbmeta_off + vbmeta_size] != vbmeta:
        die("self-check: vbmeta mismatch")
    klen = struct.unpack_from("<I", out, 8)[0]
    rlen = struct.unpack_from("<I", out, 16)[0]
    dlen = struct.unpack_from("<I", out, 1648)[0]
    if klen != len(kernel) or rlen != len(ramdisk) or dlen != len(table):
        die("self-check: boot header sizes mismatch")
    if out[H:H + klen - len(vendor_fdt)] != kernel_gz:
        die("self-check: gzip kernel mismatch")
    if out[H + klen - len(vendor_fdt):H + klen] != vendor_fdt:
        die("self-check: appended vendor FDT mismatch")
    restored = gzip.decompress(out[H:H + klen - len(vendor_fdt)])
    if restored != shim_img + fd:
        die("self-check: gzip(shim + FD) did not round-trip")
    if out[ramdisk_off:ramdisk_off + len(ramdisk)] != dtb:
        die("self-check: ramdisk DTB mismatch")
    if out[dtb_off:dtb_off + len(table)] != table:
        die("self-check: dt table mismatch")
    if stamp not in out:
        die("self-check: build stamp missing")

    dst = Path(args.out)
    dst.parent.mkdir(parents=True, exist_ok=True)
    dst.write_bytes(out)
    print(f"image      {dst} ({len(out)} bytes)")
    print(f"build      {args.build_label} ({args.stamp_date})")
    print(f"kernel     {len(kernel)} bytes (gzip shim {len(shim_img)} + fd {len(fd)} "
          f"+ vendor FDT {len(vendor_fdt)})")
    print(f"ramdisk    {len(ramdisk)} bytes (evergo DTB)")
    print(f"dtb table  {len(table)} bytes")
    print(f"layout     header@{H} kernel@{H} ramdisk@{ramdisk_off:#x} dtb@{dtb_off:#x} "
          f"END={end:#x} stamp@{stamp_off:#x} vbmeta@{vbmeta_off:#x}")
    print(f"sha256     {hashlib.sha256(out).hexdigest()}")


if __name__ == "__main__":
    main()
