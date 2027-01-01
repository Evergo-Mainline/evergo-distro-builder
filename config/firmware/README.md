# MediaTek CONN/WMT firmware for the evergo

Vendor firmware blobs for the MT6833's integrated CONN subsystem (MT6631,
"SOC2_1X1" chip family, AXI bus).  They are the files the stock evergo firmware
keeps in `/lib/firmware`; the copies here come from the initramfs image the WiFi
bring-up was tested with (`/root/initramfs-good/lib/firmware` on the build host).

`build.sh` installs all blobs from this directory into the rootfs `/lib/firmware/`
(the WiFi/BT blobs are loaded by userspace after boot, including the ROM-patch
headers read by `/usr/sbin/wmt-init`).  Only the two Novatek touch firmware files
(`novatek_ts_fw.bin` and `novatek_ts_ct_fw.bin`) are additionally embedded into the
kernel `Image` through `CONFIG_EXTRA_FIRMWARE` / `CONFIG_EXTRA_FIRMWARE_DIR` because
touch is needed during early boot; the devices are selected automatically from the
panel identity UEFI merges into `/chosen/evergo,lcm` in the external `evergo.dtb`.

| file | used by |
|:---|:---|
| `WIFI_RAM_CODE_soc2_2_1a_1.bin` | gen4m WLAN firmware (1a variant) |
| `WIFI_RAM_CODE_soc2_2_1_1.bin` | gen4m WLAN firmware (1 variant) |
| `soc2_2_ram_mcu_1a_1_hdr.bin` | CONN MCU RAM code (1a) |
| `soc2_2_ram_mcu_1_1_hdr.bin` | CONN MCU RAM code (1) |
| `soc2_2_ram_wifi_1_1_hdr.bin` | WLAN section header |
| `soc2_2_ram_bt_1_1_hdr.bin` | BT section header |
| `WMT_SOC.cfg` | WMT/STP UART or bus configuration |
| `wifi.cfg` | WLAN configuration |
| `txpowerctrl.cfg` | per-band TX power limits |

Keep the names as-is: the vendor driver requests them by name (no subdirectory).

These are vendor binaries and are not covered by this repository's GPL-2.0
license; they are redistributed only so that matching rootfs images and kernel
images can be rebuilt.
