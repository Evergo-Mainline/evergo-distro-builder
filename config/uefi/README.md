# UEFI boot packaging templates

`scripts/pack-uefi-boot.py` packs the `evergo-uefi-port` firmware into the
128 MiB `boot_b` Android boot v2 image layout used by the hardware-validated
UEFI images.  The repository carries only the small stock-boot fragments needed
to reproduce that layout; it does not carry the full stock `boot_a` image.

Files extracted from the evergo stock `boot_a` (`evergo_images_V14.0.4.0.TGBCNXM_13.0`,
128 MiB):

| file | size | contents |
|:---|---:|:---|
| `boot_header.bin` | 2048 B | stock Android boot v2 header (load addresses, tags address, cmdline) |
| `vendor_dtb.bin` | 170672 B | vendor FDT appended after the gzip(kernel) stream in the stock kernel field |
| `dt_table.bin` | 169925 B | stock vendor dtb table (`dtb` section) |
| `avb_vbmeta.bin` | 1600 B | stock `AVB0` vbmeta block at offset `0x324a000` |
| `avb_footer.bin` | 64 B | stock `AVBf` footer at the end of the 128 MiB partition |

The packer replaces the header sizes and kernel/ramdisk/dtb content with the
BootShim + 2 MiB FD and the evergo DTB, writes the build stamp into the padding,
keeps the stock `AVB0`/`AVBf` metadata, and zero-fills the unused padding (the
original stock host packer copied the remainder of the stock boot image there;
those stale bytes are outside the header-declared regions and are ignored by LK).

These templates are vendor binaries and are not covered by this repository's
GPL-2.0-or-later license; they are redistributed only so that a matching UEFI
`boot_b` image can be rebuilt.  The UEFI source itself is fetched from
[`Evergo-Mainline/evergo-uefi-port`](https://github.com/Evergo-Mainline/evergo-uefi-port.git)
at the commit pinned in `build.sh`.
