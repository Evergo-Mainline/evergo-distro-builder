#!/usr/bin/env bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build the evergo (Redmi Note 11T 5G / MT6833) UEFI boot artifacts and
# per-distribution root filesystems.
#
# The handset boots through UEFI (evergo-uefi-port) with an external DTB:
#   ESP /linux/Image        this script's out/Image (EFI-stub kernel + initramfs)
#   ESP /linux/evergo.dtb   this script's out/evergo.dtb (UEFI merges LK data into it)
#   GPT ubuntu partition    root filesystem built here (rootfs.img/.img.gz/.simg)
#
# Produces, in out/:
#   Image                   arm64 EFI-stub kernel with the busybox initramfs embedded
#   evergo.dtb              external device tree matching Kernel 7.3 / camera tree
#   esp/linux/{Image,evergo.dtb}  copy-paste staging directory for the ESP partition
#   esp.img                 1 GiB FAT32 (4096-byte sector) ESP filesystem image
#   esp.img.gz              gzip of esp.img for TWRP/adb/SSH transfer
#   rootfs.img              <distribution> on ext4 (LABEL=evergo), size from ROOTFS_MB
#   rootfs.img.gz           gzip image for dd/TWRP/SSH transfer
#   rootfs.simg             Android sparse image (fastboot -S compatible)
#   boot-uefi.img           128 MiB Android boot v2 image for boot_b (UEFI + BootShim)
#   SILICIUM_UEFI.fd        2 MiB UEFI firmware volume (stage1 hot-jump / debugging)
#
# The UEFI firmware is compiled from the pinned Evergo-Mainline/evergo-uefi-port
# checkout (scripts/fetch-deps.sh + build.sh + build-shim.sh) and packaged by
# scripts/pack-uefi-boot.py using config/uefi/ templates.  Set UEFI_ONLY=1 to build
# only the UEFI outputs, or UEFI=1 to include them in a normal build.
#
# The ESP filesystem image is built by scripts/make-esp-image.py using the
# FAT32/4096-byte-sector layout required by the UFS ESP partition, and contains
# /linux/Image, /linux/evergo.dtb and /EFI/UniXNU/unixnu.toml.  Set ESP_ONLY=1 to
# package prebuilt Image/DTB files only, or ESP=1 to include it in a normal build.
#
# The initramfs mounts the dedicated dual-boot GPT partition (/dev/sdc60, PARTLABEL
# ubuntu) when present and falls back to the legacy single-system loop0 offset on
# /dev/sdc.  It grows the ext4 filesystem to its partition on first boot and supports
# an early `evergo.shrink=<size>` hook.
#
# USB networking uses configfs NCM (RNDIS fallback), high-speed, no serial console;
# the phone is reachable at 169.254.42.1 after boot.
#
# Everything except downloads/kernel source is reproducible offline; the kernel build
# needs the aarch64 cross toolchain and optionally ccache.
set -euo pipefail

usage() {
    cat <<EOF
evergo image builder

Usage: ./build.sh [--help]

Environment:
  DISTRO        arch | debian | ubuntu | fedora | kali  (default: arch)
  EDITION       minimal | xfce | desktop | phosh | nano | nethunter
                (default: minimal); nano/nethunter are Kali NetHunter-only,
                graphical desktop/xfce/phosh editions are Ubuntu-only
  PANEL         auto = kernel identifies the panel from /chosen  (default)
                k16a_36_02_0a_vdo,lcm (Tianma) or
                k16a_42_02_0b_vdo,lcm (CSOT) to force a fallback compatible
  ROOTFS_MB     rootfs image size in MiB
                (default: minimal 6144, xfce/nano 8192, phosh 10240,
                 desktop 12288, nethunter 16384)
  KERNEL_ONLY   1 = build Image + evergo.dtb only (skip distribution rootfs)
  ROOTFS_ONLY   1 = build rootfs images only (skip kernel + initramfs)
  UEFI_ONLY     1 = build boot-uefi.img + SILICIUM_UEFI.fd only
  UEFI          1 = also build the UEFI images in a normal build (default: 0)
  ESP_ONLY      1 = build esp.img + esp.img.gz only from prebuilt Image/DTB
  ESP           1 = also build esp.img in a normal build (default: 0)
  ESP_IMAGE     kernel Image for ESP_ONLY (default: out/Image)
  ESP_DTB       evergo.dtb for ESP_ONLY (default: out/evergo.dtb)
  ESP_CONFIG    UniXNU config to embed (default: config/esp/unixnu.toml)
  ESP_SIZE_MIB  ESP image size in MiB (default: 1024, matching the GPT esp partition)
  INITRAMFS_ROOTFS
                rootfs tree providing e2fsck/resize2fs for the initramfs;
                required with KERNEL_ONLY=1 when the build host lacks them
  KERNEL_REPO   kernel git URL        (default: Evergo-Mainline/linux_evergo)
  KERNEL_COMMIT kernel commit to pin  (default: validated camera-clean tip)
  UEFI_REPO     UEFI port git URL     (default: Evergo-Mainline/evergo-uefi-port)
  UEFI_COMMIT   UEFI commit to pin    (default: validated evergo-uefi-port tip)
  UEFI_SRC      reuse an existing evergo-uefi-port checkout if set
  UEFI_WORKDIR  prepared UEFI dependency tree (default: out/work/uefi-tree)
  UEFI_SKIP_FETCH 1 = reuse UEFI_WORKDIR without running scripts/fetch-deps.sh
  UEFI_NDK      Android NDK r26+ root dir (or set ANDROID_NDK_ROOT/ANDROID_NDK_HOME)
  UEFI_BUILD_LABEL / UEFI_BUILD_DATE  stamp metadata written into boot-uefi.img
  CAMERA_USERLAND auto | on | off     (default: auto; on for Ubuntu desktop)
                on  = build/install libcamera + PipeWire SPA + Snapshot helper
                off = kernel/config/udev only, skip camera userland build
  MIRROR_HOST   package/rootfs mirror for Alpine tools and distro scripts
  ARCH_TARBALL  reuse a downloaded Arch Linux ARM rootfs tarball

Outputs (in out/): Image, evergo.dtb, esp/linux/, esp.img, esp.img.gz,
                   rootfs.img, rootfs.img.gz, rootfs.simg, boot-uefi.img,
                   SILICIUM_UEFI.fd
Docs: docs/BUILDING.md, docs/DUAL-BOOT.md
EOF
}

case "${1:-}" in
    -h|--help) usage; exit 0 ;;
esac

KERNEL_REPO="${KERNEL_REPO:-https://github.com/Evergo-Mainline/linux_evergo.git}"
# Evergo-Mainline/linux_evergo is the mainline port repository; the default branch
# (master) only contains the commits that were validated on the hardware.
KERNEL_BRANCH="${KERNEL_BRANCH:-master}"
# Pinned commit: camera-clean with three-camera (S5KJN1/IMX355/OV16A1Q) support,
# CAMSV/V4L2 fixes and the current validated display/touch/USB/thermal tree.
# Pinning by SHA keeps builds reproducible.
KERNEL_COMMIT="${KERNEL_COMMIT:-e0ba36305cc980f15a7c31db4642a36c65102974}"
KERNEL_SRC="${KERNEL_SRC:-}"             # reuse an existing checkout if set
UEFI_REPO="${UEFI_REPO:-https://github.com/Evergo-Mainline/evergo-uefi-port.git}"
# Pinned evergo-uefi-port commit that produced the hardware-validated UEFI images
# (v76+ UFS/menu/Android-slot optimisations).  The UEFI dependency tree is pinned
# separately by the UEFI repository's deps.lock.
UEFI_COMMIT="${UEFI_COMMIT:-7043f1827bd0c1d5bcdc72202ac9470e753347d2}"
UEFI_SRC="${UEFI_SRC:-}"                 # reuse an existing UEFI checkout if set
UEFI_WORKDIR="${UEFI_WORKDIR:-}"         # default: $WORK/uefi-tree
UEFI_SKIP_FETCH="${UEFI_SKIP_FETCH:-0}"  # 1 = reuse an already prepared UEFI tree
UEFI_NDK="${UEFI_NDK:-${ANDROID_NDK_ROOT:-${ANDROID_NDK_HOME:-}}}"
UEFI_BUILD_LABEL="${UEFI_BUILD_LABEL:-}" # default: uefi-<UEFI commit short>
UEFI_BUILD_DATE="${UEFI_BUILD_DATE:-}"   # default: packer UTC date
ESP_ONLY="${ESP_ONLY:-0}"
ESP="${ESP:-0}"
ESP_IMAGE="${ESP_IMAGE:-}"              # default: out/Image (ESP_ONLY input)
ESP_DTB="${ESP_DTB:-}"                  # default: out/evergo.dtb (ESP_ONLY input)
ESP_CONFIG="${ESP_CONFIG:-}"            # default: config/esp/unixnu.toml
ESP_SIZE_MIB="${ESP_SIZE_MIB:-1024}"
PANEL="${PANEL:-auto}"                    # auto = let the kernel/UEFI identify it
EDITION="${EDITION:-minimal}"             # minimal | xfce | desktop | phosh
DISTRO="${DISTRO:-arch}"                  # arch | debian | ubuntu | fedora | kali
KERNEL_ONLY="${KERNEL_ONLY:-0}"
ROOTFS_ONLY="${ROOTFS_ONLY:-0}"
UEFI_ONLY="${UEFI_ONLY:-0}"
UEFI="${UEFI:-0}"
INITRAMFS_ROOTFS="${INITRAMFS_ROOTFS:-}"
ARCH_TARBALL="${ARCH_TARBALL:-}"          # reuse a downloaded Arch ARM rootfs tarball
CAMERA_USERLAND="${CAMERA_USERLAND:-auto}"  # auto | on | off (camera userspace build)
case "${DISTRO}" in
    arch|debian|ubuntu|fedora|kali) ;;
    *) echo "!! DISTRO must be arch|debian|ubuntu|fedora|kali (got: $DISTRO)" >&2; exit 1 ;;
esac
case "$EDITION" in
    minimal|xfce|desktop|phosh|nano|nethunter) ;;
    *) echo "!! EDITION must be minimal|xfce|desktop|phosh|nano|nethunter (got: $EDITION)" >&2; exit 1 ;;
esac
if { [ "$EDITION" = nano ] || [ "$EDITION" = nethunter ]; } && [ "$DISTRO" != kali ]; then
    echo "!! EDITION=$EDITION is only supported with DISTRO=kali" >&2
    exit 1
fi
if [ "$DISTRO" = kali ] && { [ "$EDITION" = xfce ] || [ "$EDITION" = desktop ] || [ "$EDITION" = phosh ]; }; then
    echo "!! DISTRO=kali supports EDITION=minimal|nano|nethunter (got: $EDITION)" >&2
    exit 1
fi
case "$CAMERA_USERLAND" in
    auto|on|off) ;;
    *) echo "!! CAMERA_USERLAND must be auto|on|off (got: $CAMERA_USERLAND)" >&2; exit 1 ;;
esac
if [ "$KERNEL_ONLY" = 1 ] && [ "$ROOTFS_ONLY" = 1 ]; then
    echo "!! KERNEL_ONLY=1 and ROOTFS_ONLY=1 are mutually exclusive" >&2
    exit 1
fi
if [ "$UEFI_ONLY" = 1 ] && { [ "$KERNEL_ONLY" = 1 ] || [ "$ROOTFS_ONLY" = 1 ]; }; then
    echo "!! UEFI_ONLY=1 cannot be combined with KERNEL_ONLY=1 or ROOTFS_ONLY=1" >&2
    exit 1
fi
if [ "$ESP_ONLY" = 1 ] && { [ "$KERNEL_ONLY" = 1 ] || [ "$ROOTFS_ONLY" = 1 ] || [ "$UEFI_ONLY" = 1 ] || [ "$UEFI" = 1 ]; }; then
    echo "!! ESP_ONLY=1 cannot be combined with KERNEL_ONLY=1, ROOTFS_ONLY=1, UEFI_ONLY=1 or UEFI=1" >&2
    exit 1
fi
if [ "$ESP" = 1 ] && { [ "$ROOTFS_ONLY" = 1 ] || [ "$UEFI_ONLY" = 1 ] || [ "$ESP_ONLY" = 1 ]; }; then
    echo "!! ESP=1 needs kernel outputs and cannot be combined with ROOTFS_ONLY=1, UEFI_ONLY=1 or ESP_ONLY=1" >&2
    exit 1
fi
# graphical editions need more room than the minimal image
if [ -z "${ROOTFS_MB:-}" ]; then
    case "$EDITION" in
        desktop)    ROOTFS_MB=12288 ;;
        phosh)      ROOTFS_MB=10240 ;;
        xfce)       ROOTFS_MB=8192 ;;
        nano)       ROOTFS_MB=8192 ;;
        nethunter)  ROOTFS_MB=16384 ;;
        *)          ROOTFS_MB=6144 ;;
    esac
fi
# CI builds the kernel once (job "kernel"): KERNEL_ONLY=1 skips the distribution
# rootfs and INITRAMFS_ROOTFS points at a tiny rootfs (Alpine minirootfs + e2fsprogs)
# providing the e2fsck/resize2fs binaries the initramfs needs for the first-boot grow.
# The distro matrix jobs run ROOTFS_ONLY=1 and build only the rootfs images.
# mirror used to fetch Alpine tools and distro tarballs.  GitHub runners can reach
# OCF; override with MIRROR_HOST=mirrors.tuna.tsinghua.edu.cn locally if faster.
MIRROR_HOST="${MIRROR_HOST:-mirrors.ocf.berkeley.edu}"
USERDATA_OFF=$((0x304000000))            # 12952010752 (legacy loop0 offset)

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/out"; SRC="$OUT/src"; WORK="$OUT/work"
mkdir -p "$OUT" "$SRC" "$WORK"

# An interrupted run can leave bind mounts under work/rootfs.  Unmount them before
# anything removes that tree: `rm -rf` would otherwise walk into the host's /sys and
# /dev and destroy device nodes.
if [ -d "$WORK/rootfs" ]; then
    for m in $(awk -v m="$WORK/rootfs" '$5 ~ m {print $5}' /proc/self/mountinfo 2>/dev/null | sort -r); do
        umount "$m" 2>/dev/null || umount -l "$m" 2>/dev/null || true
    done
    sleep 1
fi

export ARCH=arm64 CROSS_COMPILE=aarch64-linux-gnu-
# ccache has to be injected through PATH, not through CC.  kbuild's Makefile
# does `CC = $(CROSS_COMPILE)gcc`, an assignment that overrides an exported CC,
# so `export CC="ccache aarch64-linux-gnu-gcc"` put nothing in the cache at
# all -- CI showed "Cache size (GiB): 0.0 / 5.0 (0.00%)" after a full 22
# minute kernel build, which is why every run recompiled from scratch.
# A wrapper named exactly "${CROSS_COMPILE}gcc" catches both the kbuild
# invocation and the direct one used to build wmt-init.
if [ "$UEFI_ONLY" != 1 ] && [ "$ESP_ONLY" != 1 ] && command -v ccache >/dev/null 2>&1; then
    mkdir -p "$WORK/cctools"
    REAL_GCC="$(command -v "${CROSS_COMPILE}gcc" || true)"
    REAL_CC="$(command -v "${CROSS_COMPILE}cc" || true)"
    [ -n "$REAL_CC" ] || REAL_CC="$REAL_GCC"
    if [ -n "$REAL_GCC" ]; then
        # Resolve the real compiler BEFORE prepending work/cctools to PATH.
        # `exec ccache aarch64-linux-gnu-gcc` would otherwise resolve back to
        # this wrapper via PATH and recurse forever (observed as 99% CPU hang
        # while compiling wmt-init).
        for t in gcc cc; do
            real="$REAL_GCC"; [ "$t" = cc ] && real="$REAL_CC"
            printf '#!/bin/sh\nexec ccache %s "$@"\n' "$real" \
                > "$WORK/cctools/${CROSS_COMPILE}$t"
            chmod +x "$WORK/cctools/${CROSS_COMPILE}$t"
        done
        export PATH="$WORK/cctools:$PATH"
        echo "ccache: ${CROSS_COMPILE}{gcc,cc} -> $REAL_GCC via PATH"
    else
        echo "  !! ccache present but ${CROSS_COMPILE}gcc not found; skipping ccache wrapper"
    fi
fi

# Some steps (chroot, loopdev/losetup) need root.  Locally the build usually runs as
# root; in CI it is invoked under sudo.  If neither, re-exec through sudo so a plain
# `./build.sh` still works for an unprivileged user.  UEFI-only and ESP-only builds
# do not need root.
NEED_ROOT=1
if [ "$UEFI_ONLY" = 1 ] || [ "$ESP_ONLY" = 1 ]; then NEED_ROOT=0; fi
EVERGO_SUDO=""
if [ "$NEED_ROOT" = 1 ] && [ "$(id -u)" != "0" ]; then
    if command -v sudo >/dev/null 2>&1; then
        exec sudo -E env "PATH=$PATH" "HOME=$HOME" "$0" "$@"
    fi
    echo "this build mounts a filesystem and needs root (or sudo)" >&2
    exit 1
fi

say() { printf '\n\033[1;36m▶ %s\033[0m \033[2m%s\033[0m\n' "$*" "$(date +%H:%M:%S)"; }
BUILD_T0=${SECONDS:-0}
ok()   { printf '  \033[1;32m✔\033[0m %s\n' "$*"; }

if [ "$ESP_ONLY" = 1 ]; then MODE_LABEL=esp-only
elif [ "$UEFI_ONLY" = 1 ]; then MODE_LABEL=uefi-only
elif [ "$ROOTFS_ONLY" = 1 ]; then MODE_LABEL=rootfs-only
elif [ "$KERNEL_ONLY" = 1 ]; then MODE_LABEL=kernel-only
elif [ "$UEFI" = 1 ] && [ "$ESP" = 1 ]; then MODE_LABEL=full+uefi+esp
elif [ "$UEFI" = 1 ]; then MODE_LABEL=full+uefi
elif [ "$ESP" = 1 ]; then MODE_LABEL=full+esp
else MODE_LABEL=full; fi
say "evergo build · 🐧 ${DISTRO} · ${EDITION} · panel ${PANEL%%,*} · ${MODE_LABEL}"
warn() { printf '  \033[1;33m▲\033[0m %s\n' "$*"; }

# --------------------------------------------------------------- kernel -----
if [ "$ROOTFS_ONLY" != 1 ] && [ "$UEFI_ONLY" != 1 ] && [ "$ESP_ONLY" != 1 ]; then
say "kernel source"
if [ -n "$KERNEL_SRC" ] && [ -d "$KERNEL_SRC" ]; then
    L="$KERNEL_SRC"; echo "  reusing $L"
else
    L="$SRC/linux"
    if [ ! -d "$L/.git" ]; then
        # fetch the pinned commit first: that is the tree that was booted on hardware
        # and it carries the WiFi stack.  Cloning the branch would work today, but the
        # SHA keeps the build reproducible if upstream is rewritten again.
        mkdir -p "$L"
        git -C "$L" init -q .
        git -C "$L" remote add origin "$KERNEL_REPO"
        if git -C "$L" fetch --depth 1 origin "$KERNEL_COMMIT" 2>/dev/null; then
            git -C "$L" checkout -q FETCH_HEAD
            echo "  using pinned commit $KERNEL_COMMIT"
        elif [ "${KERNEL_ALLOW_BRANCH_FALLBACK:-0}" = 1 ]; then
            # Explicitly requested escape hatch.  This produces a kernel that was
            # never validated on hardware, so it has to be opted into.
            echo "  !! could not fetch the pinned commit $KERNEL_COMMIT"
            echo "  !! KERNEL_ALLOW_BRANCH_FALLBACK=1: building a branch head instead (NOT reproducible)"
            rm -rf "$L"
            for b in "$KERNEL_BRANCH" main master; do
                echo "  cloning branch $b"
                if git clone --depth 1 --single-branch --branch "$b" "$KERNEL_REPO" "$L" 2>/dev/null; then
                    echo "  using $b"
                    break
                fi
                rm -rf "$L"
            done
        else
            # The pinned SHA is the tree that was booted on this handset: it carries
            # the WMT/gen4m WiFi stack, the BTIF Bluetooth transport and the DTS the
            # panel/touch/audio setup was verified with.  A "random" branch head can
            # look fine and still boot without WiFi, so fail loudly instead of
            # shipping that surprise.
            echo "" >&2
            echo "  !! could not fetch the pinned kernel commit:" >&2
            echo "       repo   $KERNEL_REPO" >&2
            echo "       commit $KERNEL_COMMIT" >&2
            echo "     This build only ships the kernel tested on hardware; refusing to" >&2
            echo "     silently build a different tree.  Fix the network/commit, point" >&2
            echo "     KERNEL_SRC at a checkout of that commit, or - if you really want a" >&2
            echo "     different tree - set KERNEL_ALLOW_BRANCH_FALLBACK=1." >&2
            exit 1
        fi
        [ -d "$L/.git" ] || { echo "  !! could not get the kernel source"; exit 1; }
    else
        echo "  reusing $L"
    fi
fi

# A tree produced by an older build.sh may still carry the old vendored pre-WiFi DTS
# (the config/port copy is gone from this repository, but an out/src/linux from a
# previous build was already overwritten).  That tree builds but has no WiFi, so
# detect it instead of silently shipping an Image without WiFi.
for node in 'consys@18002000' 'wifi@18000000' 'btif@1100c000'; do
    if ! grep -q "$node" "$L/arch/arm64/boot/dts/mediatek/mt6833.dtsi" 2>/dev/null; then
        echo "  !! $L/arch/arm64/boot/dts/mediatek/mt6833.dtsi has no $node node"
        echo "     this looks like a stale pre-WiFi tree (old config/port copy):"
        echo "     rm -rf $L  and build again, or point KERNEL_SRC at a fresh checkout"
        exit 1
    fi
done
echo "  device tree has the consys/wifi/btif nodes"

# the tree may build in-tree or with O=out (a reused checkout often uses O=out).
# When it uses O=out the config must live in the output dir, otherwise kbuild reports
# "The source tree is not clean" and refuses to run.
if [ -d "$L/out/arch/arm64/boot" ]; then
    KMAKE="O=out"; KOUT="$L/out"
else
    KMAKE=""; KOUT="$L"
fi
echo "  build dir: ${KMAKE:-in-tree}"
# kbuild refuses an O=out build when the source tree still has in-tree artifacts
# ("The source tree is not clean").
if [ -n "$KMAKE" ]; then
    rm -f "$L/.config" "$L/.config.old"
    rm -rf "$L/include/config" "$L/include/generated" "$L/arch/arm64/include/generated"
fi

say "apply config"
# evergo.config is the config proven on hardware.  CONFIG_EXTRA_FIRMWARE/_DIR are
# rewritten further down, once the touch firmware has been staged.  The old
# CONFIG_MT6833_EVERGO_FORCE_DT embedded-DTB mechanism was removed from the kernel;
# UEFI now boots out/Image with out/evergo.dtb on the ESP.
cp "$HERE/config/evergo.config" "$KOUT/.config"
sed -i "s|^CONFIG_INITRAMFS_SOURCE=.*|CONFIG_INITRAMFS_SOURCE=\"$WORK/initramfs\"|" "$KOUT/.config"
grep -q '^CONFIG_INITRAMFS_COMPRESSION_GZIP' "$KOUT/.config" || \
    echo 'CONFIG_INITRAMFS_COMPRESSION_GZIP=y' >> "$KOUT/.config"

say "adapt the device tree (panel $PANEL, desktop bootargs)"
DTS="$L/arch/arm64/boot/dts/mediatek/mt6833-xiaomi-evergo.dts"
python3 - "$DTS" "$PANEL" "$EDITION" <<'PY'
import re, sys
dts, panel, edition = sys.argv[1], sys.argv[2], sys.argv[3]
s = open(dts).read()

# The current kernel DTS already carries the validated hardware setup:
#   - bootargs (loglevel=4, earlycon=efifb, watchdog_thresh=30, fbcon=nodefer,
#     cma=256M, cfg80211.ieee80211_regdom=CN, ...)
#   - maximum-speed = "high-speed" on the USB gadget
#   - gpu_opp_table with the calibrated 0.78 V / 0.85 V rails
#   - panel/touch/camera nodes, memory@40000000
# Do NOT rewrite bootargs or board nodes here; UEFI merges LK memory/reserved-memory
# and /chosen/evergo,lcm into this external DTB at boot.  The build script only
# makes the desktop cmdline flag idempotent.

# panel variant: the panel driver reads the module UEFI/LK probed for this board
# out of /chosen (evergo_lcm()) and prefers it over the compatible string, so the
# DTS value is only a fallback.  PANEL=auto leaves it alone; naming a module is
# only useful for A/B testing.
if panel not in ("auto", ""):
    s, n = re.subn(r'compatible = "k16a_[0-9a_]+[a-z]*_vdo,lcm";',
                   f'compatible = "{panel}";', s, count=1)
    if n != 1:
        raise SystemExit(f"expected 1 panel compatible node, replaced {n}")

# Desktop ships no user account: GDM must run gnome-initial-setup on first boot.
# Keep the existing bootargs string intact and only add/remove this one token.
m = re.search(r'(bootargs = ")([^"]*)(";)', s)
if not m:
    raise SystemExit("expected 1 bootargs node")
bootargs = m.group(2)
tokens = [t for t in bootargs.split() if t != "gnome.initial-setup=1"]
if edition == "desktop":
    tokens.append("gnome.initial-setup=1")
new_bootargs = " ".join(tokens)
if new_bootargs != bootargs:
    s = s[:m.start(2)] + new_bootargs + s[m.end(2):]

open(dts, "w").write(s)
print(f"  panel    -> {panel}")
print(f"  bootargs -> edition={edition}")
print(f"    {new_bootargs}")
PY

# Kernel fixups are no longer applied here.  The pinned tree already carries the
# WMT HIF-SDIO/GEN4M bring-up, the Novatek per-panel touch firmware selection
# (evergo_lcm/of_find_compatible_node) and the camera stack; the old patches under
# config/patches were removed when the pin was updated to avoid patch warnings on
# every build.

say "build dtb + kernel"
cd "$L"
make -s $KMAKE olddefconfig
say "config: snap (squashfs decompressors)"
for opt in SQUASHFS_XZ SQUASHFS_ZSTD SQUASHFS_LZ4 SQUASHFS_LZO; do
    grep -q "^CONFIG_$opt=y" "$KOUT/.config" || {
        echo "  !! CONFIG_$opt missing from evergo.config"; exit 1; }
    echo "  CONFIG_$opt=y"
done
# The WiFi driver is a bool gated on CFG80211/ARCH_MEDIATEK/OF; make olddefconfig
# silently drops it if any of those is not set, which would give an Image without
# WiFi.  Fail loudly instead of shipping that.
if ! grep -q '^CONFIG_MTK_GEN4M_WIFI=y' "$KOUT/.config"; then
    echo "  !! CONFIG_MTK_GEN4M_WIFI=y did not survive olddefconfig"
    echo "     (needs CFG80211=y, ARCH_MEDIATEK=y and OF=y)"
    exit 1
fi
if grep -qE '^CONFIG_MTK_MT6833_CONN=[ym]' "$KOUT/.config"; then
    echo "  !! CONFIG_MTK_MT6833_CONN got enabled; the old CONN driver must stay unset"
    exit 1
fi
# Bluetooth rides on the same CONNSYS block: the BTIF controller and btmtkuart have
# to be built in, otherwise the BT core stays in ROM (the toolchain used to drop
# these symbols silently).
for sym in CONFIG_BT_MTK_BTIF CONFIG_BT_MTKUART; do
    if ! grep -q "^$sym=y" "$KOUT/.config"; then
        echo "  !! $sym=y did not survive olddefconfig"
        exit 1
    fi
done
echo "  CONFIG_MTK_GEN4M_WIFI=y, BT_MTK_BTIF=y, BT_MTKUART=y (old CONFIG_MTK_MT6833_CONN unset)"
# Camera stack: three sensors through SENINF -> CAMSV3.  These symbols are
# required by the three-camera DTS; if olddefconfig drops one the image would
# silently lose a camera.  The vendor ISP6S and the experimental MTK_SENINF
# shell conflict with this path and must stay off.
say "config: camera"
for sym in \
    CONFIG_MTK_SENINF \
    CONFIG_MTK_CAMSV30 \
    CONFIG_MTK_CAMRAW \
    CONFIG_VIDEO_S5KJN1 \
    CONFIG_VIDEO_IMX355 \
    CONFIG_VIDEO_OV16A1Q \
    CONFIG_VIDEO_DW9768 \
    CONFIG_REGULATOR_WL2866D \
    CONFIG_DMABUF_HEAPS_SYSTEM \
    CONFIG_DMABUF_HEAPS_CMA; do
    if ! grep -q "^$sym=y" "$KOUT/.config"; then
        echo "  !! $sym=y did not survive olddefconfig"
        exit 1
    fi
done
if grep -qE '^CONFIG_VIDEO_MTK_SENINF=[ym]' "$KOUT/.config"; then
    echo "  !! CONFIG_VIDEO_MTK_SENINF must stay disabled (conflicts with MTK_SENINF)"
    exit 1
fi
if grep -qE '^CONFIG_MTK_CAMERA_ISP_RAW_SUPPORT=[ym]' "$KOUT/.config"; then
    echo "  !! CONFIG_MTK_CAMERA_ISP_RAW_SUPPORT must stay disabled (vendor ISP6S)"
    exit 1
fi
echo "  camera config ok: three sensors + CAMSV + WL2866D + dma-heap"
# Kali NetHunter support.  This build ships Image only (no modules), so every
# feature NetHunter needs must be built in.  olddefconfig silently drops options
# whose dependencies are not met; fail loudly if any of them regress to m/n.
say "config: kali nethunter"
for sym in \
    CONFIG_USB_F_MASS_STORAGE \
    CONFIG_USB_CONFIGFS_MASS_STORAGE \
    CONFIG_USB_CONFIGFS_F_HID \
    CONFIG_USB_F_HID \
    CONFIG_HIDRAW \
    CONFIG_UHID \
    CONFIG_IP_ADVANCED_ROUTER \
    CONFIG_IP_MULTIPLE_TABLES \
    CONFIG_IPV6_MULTIPLE_TABLES \
    CONFIG_NF_CONNTRACK \
    CONFIG_NF_NAT \
    CONFIG_NF_TABLES \
    CONFIG_NF_TABLES_INET \
    CONFIG_NFT_CT \
    CONFIG_NFT_LOG \
    CONFIG_NFT_LIMIT \
    CONFIG_NFT_NAT \
    CONFIG_NFT_MASQ \
    CONFIG_NFT_REDIR \
    CONFIG_NFT_REJECT \
    CONFIG_NFT_COMPAT \
    CONFIG_NETFILTER_XTABLES \
    CONFIG_NETFILTER_XTABLES_LEGACY \
    CONFIG_IP_NF_IPTABLES_LEGACY \
    CONFIG_IP_NF_IPTABLES \
    CONFIG_IP_NF_FILTER \
    CONFIG_IP_NF_NAT \
    CONFIG_IP_NF_MANGLE \
    CONFIG_IP_NF_TARGET_MASQUERADE \
    CONFIG_IP_NF_TARGET_REDIRECT \
    CONFIG_IP6_NF_IPTABLES_LEGACY \
    CONFIG_IP6_NF_IPTABLES \
    CONFIG_IP6_NF_FILTER \
    CONFIG_IP6_NF_NAT \
    CONFIG_IP6_NF_MANGLE \
    CONFIG_NETFILTER_XT_MARK \
    CONFIG_NETFILTER_XT_TARGET_MARK \
    CONFIG_NETFILTER_XT_TARGET_LOG \
    CONFIG_NETFILTER_XT_TARGET_MASQUERADE \
    CONFIG_NETFILTER_XT_TARGET_REDIRECT \
    CONFIG_NETFILTER_XT_TARGET_TCPMSS \
    CONFIG_NETFILTER_XT_MATCH_ADDRTYPE \
    CONFIG_NETFILTER_XT_MATCH_CONNTRACK \
    CONFIG_NETFILTER_XT_MATCH_CONNLIMIT \
    CONFIG_NETFILTER_XT_MATCH_LIMIT \
    CONFIG_NETFILTER_XT_MATCH_MARK \
    CONFIG_NETFILTER_XT_MATCH_MULTIPORT \
    CONFIG_NETFILTER_XT_MATCH_OWNER \
    CONFIG_NETFILTER_XT_MATCH_PKTTYPE \
    CONFIG_NETFILTER_XT_MATCH_STATE \
    CONFIG_NETFILTER_XT_MATCH_TCPMSS \
    CONFIG_NETFILTER_XT_SET \
    CONFIG_IP_SET \
    CONFIG_IP_SET_BITMAP_IP \
    CONFIG_IP_SET_BITMAP_IPMAC \
    CONFIG_IP_SET_BITMAP_PORT \
    CONFIG_IP_SET_HASH_IP \
    CONFIG_IP_SET_HASH_IPMARK \
    CONFIG_IP_SET_HASH_IPPORT \
    CONFIG_IP_SET_HASH_IPPORTIP \
    CONFIG_IP_SET_HASH_IPPORTNET \
    CONFIG_IP_SET_HASH_IPMAC \
    CONFIG_IP_SET_HASH_MAC \
    CONFIG_IP_SET_HASH_NETPORTNET \
    CONFIG_IP_SET_HASH_NET \
    CONFIG_IP_SET_HASH_NETNET \
    CONFIG_IP_SET_HASH_NETPORT \
    CONFIG_IP_SET_HASH_NETIFACE \
    CONFIG_IP_SET_LIST_SET \
    CONFIG_BRIDGE \
    CONFIG_BRIDGE_NETFILTER \
    CONFIG_NF_CONNTRACK_BRIDGE \
    CONFIG_VETH; do
    if ! grep -q "^$sym=y" "$KOUT/.config"; then
        echo "  !! $sym=y did not survive olddefconfig (NetHunter requires built-ins, not modules)"
        exit 1
    fi
done
echo "  NetHunter config ok: configfs HID/mass storage + nftables/iptables/bridge"
# The evergo watchdog driver was dropped from the newer kernel tree (the symbol
# only survives in the stale defconfig), so do not require it here.
make -s $KMAKE -j"$(nproc)" dtbs
DTB="$KOUT/arch/arm64/boot/dts/mediatek/mt6833-xiaomi-evergo.dtb"
[ -f "$DTB" ] || { echo "dtb build failed"; exit 1; }
ls -l "$DTB"
for node in s5kjn1 imx355 ov16a1q; do
    if ! grep -aq "$node" "$DTB"; then
        echo "  !! camera node $node missing from $DTB"
        exit 1
    fi
done
echo "  camera DTB nodes: s5kjn1/imx355/ov16a1q"

# ------------------------------------------------------------ firmware ------
# Only the two Novatek touch firmware blobs are embedded in the Image: touch is
# needed during early boot before the rootfs is mounted.  WiFi/BT stay in the
# rootfs /lib/firmware and are loaded by wmt-init/userspace after boot, matching
# the validated hardware config.  The old build also embedded the WiFi blobs and
# the DTB; the DTB is now external (ESP /linux/evergo.dtb) and must not be baked in.
say "stage touch firmware for embedding"
FW="$WORK/fw"
FW_FILES="novatek_ts_ct_fw.bin novatek_ts_fw.bin"
rm -rf "$FW"; mkdir -p "$FW"
for f in $FW_FILES; do
    [ -f "$HERE/config/firmware/$f" ] || { echo "  !! missing config/firmware/$f"; exit 1; }
    cp -f "$HERE/config/firmware/$f" "$FW/$f"
done
FW_NAMES="$FW_FILES"
sed -i "s|^CONFIG_EXTRA_FIRMWARE=.*|CONFIG_EXTRA_FIRMWARE=\"$FW_NAMES\"|" "$KOUT/.config"
grep -q '^CONFIG_EXTRA_FIRMWARE=' "$KOUT/.config" || \
    echo "CONFIG_EXTRA_FIRMWARE=\"$FW_NAMES\"" >> "$KOUT/.config"
sed -i "s|^CONFIG_EXTRA_FIRMWARE_DIR=.*|CONFIG_EXTRA_FIRMWARE_DIR=\"$FW\"|" "$KOUT/.config"
grep -q '^CONFIG_EXTRA_FIRMWARE_DIR=' "$KOUT/.config" || \
    echo "CONFIG_EXTRA_FIRMWARE_DIR=\"$FW\"" >> "$KOUT/.config"
echo "  $(ls "$FW" | wc -l) files embedded from $FW:"
ls -l "$FW" | awk 'NR>1{printf "    %-36s %s bytes\n", $9, $5}'
fi  # ROOTFS_ONLY != 1

# -------------------------------------------------------------- rootfs ------
if [ "$KERNEL_ONLY" = 1 ]; then
    [ -d "$INITRAMFS_ROOTFS" ] || {
        echo "  !! KERNEL_ONLY=1 needs INITRAMFS_ROOTFS=<dir with e2fsprogs>"; exit 1; }
    say "kernel-only build: distribution rootfs skipped"
elif [ "$UEFI_ONLY" = 1 ]; then
    say "uefi-only build: distribution rootfs skipped"
elif [ "$ESP_ONLY" = 1 ]; then
    say "esp-only build: distribution rootfs skipped"
else
say "rootfs: $DISTRO"

# The rootfs is assembled as a plain directory by a per-distro script; the image is only
# created at the very end with mke2fs -d, which needs neither mounting nor root.
R="$WORK/rootfs"
rm -rf "$R"; mkdir -p "$R"

export WORK
export MIRROR_HOST ARCH_TARBALL
if [ ! -x "$HERE/scripts/distro-$DISTRO.sh" ]; then
    echo "  !! no scripts/distro-$DISTRO.sh (pick arch, debian, ubuntu, fedora or kali)"
    exit 1
fi
EVERGO_EDITION="$EDITION" bash "$HERE/scripts/distro-$DISTRO.sh" "$R" || {
    echo "  !! rootfs build failed"; exit 1; }
echo "  $(du -sh "$R" | cut -f1) in $R"

say "rootfs: upgrade to the latest packages"
# Each distro script already upgrades its base system inside its own chroot (see
# scripts/distro-common.sh).  Nothing to do here.
echo "  handled by scripts/distro-$DISTRO.sh"

say "rootfs: apply the evergo overlay"
tar xzf "$HERE/rootfs-overlay.tar.gz" -C "$R" --numeric-owner
# The overlay tarball still documents the old loop0 layout in fstab.  Replace it with
# the filesystem label written by mke2fs below; this works for both the dual-boot
# /dev/sdc60 ubuntu partition and the legacy loop0 fallback.
cat > "$R/etc/fstab" <<'FSTAB'
# Root filesystem: ext4 labelled "evergo", on the dedicated ubuntu partition
# (dual-boot) or the legacy loop0 fallback.  The initramfs mounts it first.
LABEL=evergo  /      ext4  defaults,noatime  0 1
proc          /proc  proc  defaults          0 0
sysfs         /sys   sysfs defaults          0 0
devtmpfs      /dev   devtmpfs defaults       0 0
FSTAB
chmod 644 "$R/etc/fstab"
# snapd must be usable, not masked like in the container-friendly base image
if [ -e "$R/usr/lib/systemd/system/snapd.service" ]; then
    if [ "$(readlink -f "$R/etc/systemd/system/snapd.service" 2>/dev/null)" = "/dev/null" ]; then
        echo "  !! snapd.service is masked in the image"; exit 1
    fi
    if [ ! -e "$R/etc/systemd/system/sockets.target.wants/snapd.socket" ]; then
        echo "  !! snapd.socket is not enabled in the image"; exit 1
    fi
fi
chmod 755 "$R"/usr/local/bin/* 2>/dev/null || true
chmod 644 "$R/etc/profile.d/00-evergo-welcome.sh" "$R/etc/evergo/fastfetch.jsonc" 2>/dev/null || true

# ------------------------------------------------------------- camera -------
# Board-specific camera configuration lives in config/camera (plain text so it
# is reviewable, rather than hidden in the binary overlay tarball).  It is
# installed into every image; the heavy userland build (libcamera, PipeWire SPA
# and the Snapshot helper) is only run when CAMERA_USERLAND resolves to on.
say "rootfs: camera configuration"
if [ -d "$HERE/config/camera" ]; then
    cp -r "$HERE/config/camera/." "$R/"
    chmod 644 "$R/etc/libcamera/configuration.yaml" \
        "$R/etc/udev/rules.d/70-dma-heap-video.rules" \
        "$R/usr/local/share/dbus-1/services/org.gnome.Snapshot.service" 2>/dev/null || true
    echo "  camera config + udev rule installed"
fi

# Kali NetHunter runtime helper: attach/detach HID and mass storage configfs
# functions on the initramfs-created USB gadget without replacing its network
# function.  Kernel support is built into every evergo Image; the helper is
# installed only in the Kali rootfs where NetHunter tools expect it.
if [ "$DISTRO" = kali ]; then
    say "rootfs: NetHunter USB gadget helper"
    install -d "$R/usr/local/sbin"
    install -m 0755 "$HERE/config/gadget/nethunter-gadget.sh" \
        "$R/usr/local/sbin/evergo-nethunter-gadget"
    echo "  /usr/local/sbin/evergo-nethunter-gadget"
fi

CAMERA_MODE="$CAMERA_USERLAND"
if [ "$CAMERA_MODE" = auto ]; then
    if [ "$DISTRO" = ubuntu ] && [ "$EDITION" = desktop ]; then
        CAMERA_MODE=on
    else
        CAMERA_MODE=off
    fi
fi
case "$CAMERA_MODE" in
    1|on|yes|true)
        [ -x "$HERE/scripts/camera-userland.sh" ] || {
            echo "  !! scripts/camera-userland.sh is missing or not executable"; exit 1; }
        say "rootfs: camera userland (libcamera + PipeWire SPA + Snapshot helper)"
        SRC="$SRC" bash "$HERE/scripts/camera-userland.sh" \
            "$R" "$DISTRO" "$EDITION" || {
            echo "  !! camera userland build failed"; exit 1; }
        ;;
    0|off|no|false)
        echo "  camera userland skipped for $DISTRO/$EDITION (CAMERA_USERLAND=$CAMERA_USERLAND)"
        ;;
    *)
        echo "  !! invalid CAMERA_USERLAND=$CAMERA_USERLAND (use auto|on|off)"; exit 1 ;;
esac

# ------------------------------------------------- WiFi userspace + CONN -----
# The CONN subsystem needs the vendor's wmt_loader/wmt_launcher ioctl sequence
# before the WLAN core can be powered on; evergo-wmt.service runs it through
# /usr/sbin/wmt-init (a static aarch64 binary, so it works on every distro).  The
# ROM-patch launcher reads the soc2_2_ram_*_hdr.bin headers from /lib/firmware.
# WiFi/BT blobs are installed into the rootfs (not embedded in the Image).
say "rootfs: WiFi firmware + WMT bring-up helper"
mkdir -p "$R/lib/firmware" "$R/usr/sbin"
cp -f "$HERE/config/firmware/"* "$R/lib/firmware/"
chmod 644 "$R/lib/firmware/"* "$R/lib/firmware/README.md" 2>/dev/null || true
"${CROSS_COMPILE}gcc" -static -Os -fno-stack-protector \
    -o "$WORK/wmt-init" "$HERE/tools/wmt-init.c" || { echo "  !! wmt-init build failed"; exit 1; }
install -m 0755 "$WORK/wmt-init" "$R/usr/sbin/wmt-init"
echo "  /usr/sbin/wmt-init $(stat -c%s "$R/usr/sbin/wmt-init") bytes, $(ls "$R/lib/firmware" | wc -l) firmware files"
rm -f "$R/etc/hosts" 2>/dev/null || true
mkdir -p "$R/etc/systemd/system/multi-user.target.wants" \
         "$R/etc/systemd/system/sysinit.target.wants" \
         "$R/etc/systemd/system/getty.target.wants" \
         "$R/etc/ssh/sshd_config.d" "$R/var/log" "$R/root"

# distro-specific bits the overlay cannot express
case "$DISTRO" in
arch)
    # Arch tarball ships root with a locked password; handled in distro-arch.sh
    ;;
debian|ubuntu|kali)
    # the Debian family (including Kali) has no /etc/pacman.conf; drop the Arch leftovers from the overlay
    rm -f "$R/etc/pacman.conf" "$R/etc/pacman.d/mirrorlist" 2>/dev/null || true
    rmdir "$R/etc/pacman.d" 2>/dev/null || true
    # sudo group is "sudo" there
    echo '%sudo ALL=(ALL:ALL) ALL' > "$R/etc/sudoers.d/10-sudo" 2>/dev/null || true
    chmod 440 "$R/etc/sudoers.d/10-sudo" 2>/dev/null || true
    ;;
fedora)
    rm -f "$R/etc/pacman.conf" "$R/etc/pacman.d/mirrorlist" 2>/dev/null || true
    rmdir "$R/etc/pacman.d" 2>/dev/null || true
    echo '%wheel ALL=(ALL:ALL) ALL' > "$R/etc/sudoers.d/10-wheel" 2>/dev/null || true
    chmod 440 "$R/etc/sudoers.d/10-wheel" 2>/dev/null || true
    ;;
esac

# enable the services we ship
for u in sshd systemd-networkd systemd-resolved evergo-firstboot evergo-boot-marker NetworkManager bluetooth; do
    if [ -e "$R/usr/lib/systemd/system/$u.service" ] || [ -e "$R/lib/systemd/system/$u.service" ]; then
        ln -sf "/usr/lib/systemd/system/$u.service" \
            "$R/etc/systemd/system/multi-user.target.wants/$u.service" 2>/dev/null || \
        ln -sf "/lib/systemd/system/$u.service" \
            "$R/etc/systemd/system/multi-user.target.wants/$u.service" 2>/dev/null || true
    fi
done
ln -sf /usr/lib/systemd/system/systemd-networkd.socket "$R/etc/systemd/system/sockets.target.wants/systemd-networkd.socket" 2>/dev/null || true
ln -sf /etc/systemd/system/evergo-watchdog.service "$R/etc/systemd/system/sysinit.target.wants/evergo-watchdog.service" 2>/dev/null || true
[ -e "$R/etc/systemd/system/default.target" ] || ln -sf /usr/lib/systemd/system/multi-user.target "$R/etc/systemd/system/default.target" 2>/dev/null || true

# Some bootstraps (mmdebstrap in particular) leave /etc/hostname empty and only count on
# the overlay to fill it; do it explicitly so the image is never hostnameless.
printf 'evergo\n' > "$R/etc/hostname"
if [ -f "$R/etc/hosts" ]; then
    grep -q '^127\.0\.1\.1' "$R/etc/hosts" || echo '127.0.1.1 evergo' >> "$R/etc/hosts"
fi

say "rootfs: distro post-processing"

# Services that try to reach the internet (or the cloud) during the first boot and can
# hold up the boot for minutes on a phone whose only uplink is an RNDIS cable.  Masking
# them is cheap and they are useless here.  snapd is deliberately NOT masked: the
# distro scripts preinstall and enable it so `snap install` works on first boot.
for u in ubuntu-advantage.service ua-reboot-cmds.service ua-timer.timer \
         apport.service whoopsie.service \
         unattended-upgrades.service apt-daily.service apt-daily-upgrade.service \
         cloud-init.service cloud-init-local.service cloud-config.service cloud-final.service \
         systemd-networkd-wait-online.service; do
    if [ -e "$R/usr/lib/systemd/system/$u" ] || [ -e "$R/lib/systemd/system/$u" ] ||
       [ -e "$R/etc/systemd/system/$u" ]; then
        mkdir -p "$R/etc/systemd/system"
        ln -sf /dev/null "$R/etc/systemd/system/$u"
    fi
done

# usb0 is owned by systemd-networkd; NetworkManager runs too (for wlan0 and nmtui),
# but its config drop-in marks usb0 unmanaged, so the two do not fight over it.
if [ -e "$R/usr/lib/systemd/system/systemd-networkd.service" ] ||
   [ -e "$R/lib/systemd/system/systemd-networkd.service" ]; then
    mkdir -p "$R/etc/systemd/system/multi-user.target.wants"
    ln -sf /usr/lib/systemd/system/systemd-networkd.service \
        "$R/etc/systemd/system/multi-user.target.wants/systemd-networkd.service" 2>/dev/null || \
    ln -sf /lib/systemd/system/systemd-networkd.service \
        "$R/etc/systemd/system/multi-user.target.wants/systemd-networkd.service" 2>/dev/null || true
fi

# The watchdog has to be running before anything else can hang.
if [ -e "$R/etc/systemd/system/evergo-watchdog.service" ]; then
    mkdir -p "$R/etc/systemd/system/sysinit.target.wants"
    ln -sf /etc/systemd/system/evergo-watchdog.service \
        "$R/etc/systemd/system/sysinit.target.wants/evergo-watchdog.service" 2>/dev/null || true
fi

# Every systemd image needs /sbin/init.  The chroot build occasionally loses the
# usr-merged symlink the systemd postinst normally creates; without it the initramfs
# drops to a shell instead of switch_root (the initramfs also self-heals this, but the
# image should be correct on its own).
if [ -e "$R/usr/lib/systemd/systemd" ]; then
    if [ ! -e "$R/sbin/init" ]; then
        mkdir -p "$R/usr/sbin"
        ln -sfn ../lib/systemd/systemd "$R/usr/sbin/init" 2>/dev/null || true
    fi
    if [ ! -e "$R/usr/sbin/init" ]; then
        mkdir -p "$R/usr/sbin"
        ln -sfn ../lib/systemd/systemd "$R/usr/sbin/init" 2>/dev/null || true
    fi
fi

# xfce/phosh need a normal user and autologin; the desktop edition must NOT
# create a user (GNOME Initial Setup does that on first boot).
if [ "$DISTRO" != kali ] && [ "$EDITION" != minimal ]; then
    say "rootfs: $EDITION user/autologin handling"
    python3 - "$R" "$EDITION" <<'PYDESK'
import os, subprocess, sys, shutil

R = sys.argv[1]
edition = sys.argv[2]
pw = os.path.join(R, 'etc/passwd')
shadow = os.path.join(R, 'etc/shadow')
group = os.path.join(R, 'etc/group')
home = os.path.join(R, 'home/evergo')

# xfce/phosh keep the pre-created evergo user; desktop must start with no
# account so GDM launches gnome-initial-setup and the user configures it.
if edition != 'desktop' and 'evergo:' not in open(pw).read():
    h = subprocess.run(['openssl', 'passwd', '-6', 'evergo'],
                       capture_output=True, text=True).stdout.strip()
    open(pw, 'a').write('evergo:x:1000:1000:Evergo:/home/evergo:/bin/bash\n')
    open(shadow, 'a').write(f'evergo:{h}:19000:0:99999:7:::\n')
    if 'evergo:' not in open(group).read():
        open(group, 'a').write('evergo:x:1000:\n')
    want = ('sudo', 'audio', 'video', 'input', 'render', 'netdev', 'plugdev', 'bluetooth')
    out = []
    for line in open(group).read().splitlines():
        f = line.split(':')
        if f[0] in want and len(f) >= 4:
            members = [m for m in f[3].split(',') if m]
            if 'evergo' not in members:
                f[3] = ','.join(members + ['evergo'])
            line = ':'.join(f)
        out.append(line)
    open(group, 'w').write('\n'.join(out) + '\n')
    skel = os.path.join(R, 'etc/skel')
    if os.path.isdir(skel):
        shutil.copytree(skel, home, dirs_exist_ok=True)
    else:
        os.makedirs(home, exist_ok=True)
    os.makedirs(os.path.join(home, '.config'), exist_ok=True)
    open(os.path.join(home, '.config/gnome-initial-setup-done'), 'w').close()
    for root, dirs, files in os.walk(home):
        os.chown(root, 1000, 1000)
        for n in files:
            try:
                os.chown(os.path.join(root, n), 1000, 1000)
            except OSError:
                pass

# graphical target by default
os.makedirs(os.path.join(R, 'etc/systemd/system'), exist_ok=True)
for tgt in ('/usr/lib/systemd/system/graphical.target',
            '/lib/systemd/system/graphical.target'):
    if os.path.exists(os.path.join(R, tgt.lstrip('/'))):
        dst = os.path.join(R, 'etc/systemd/system/default.target')
        if os.path.islink(dst) or os.path.exists(dst):
            os.unlink(dst)
        os.symlink(tgt, dst)
        break
PYDESK

    mkdir -p "$R/etc/systemd/system"
    if [ "$EDITION" = desktop ]; then
        # No autologin: GDM runs gnome-initial-setup on the first boot
        # (gnome.initial-setup=1 on the kernel command line) and the user
        # creates their own account there.
        for dm in /usr/lib/systemd/system/gdm3.service \
                  /lib/systemd/system/gdm3.service \
                  /usr/lib/systemd/system/gdm.service; do
            if [ -e "$R$dm" ]; then
                rm -f "$R/etc/systemd/system/display-manager.service"
                ln -sfn "$dm" "$R/etc/systemd/system/display-manager.service"
                break
            fi
        done
    elif [ "$EDITION" = phosh ]; then
        # Phosh is a Wayland session started by gdm; the requested session has to
        # be recorded in AccountsService, otherwise gdm autologins into GNOME.
        mkdir -p "$R/etc/gdm3" "$R/var/lib/AccountsService/users"
        printf '[daemon]\nAutomaticLoginEnable=True\nAutomaticLogin=evergo\n' \
            > "$R/etc/gdm3/custom.conf"
        cat > "$R/var/lib/AccountsService/users/evergo" <<'ACCT'
[User]
Session=phosh
XSession=phosh
SystemAccount=false
ACCT
        for dm in /usr/lib/systemd/system/gdm3.service \
                  /lib/systemd/system/gdm3.service \
                  /usr/lib/systemd/system/gdm.service; do
            if [ -e "$R$dm" ]; then
                rm -f "$R/etc/systemd/system/display-manager.service"
                ln -sfn "$dm" "$R/etc/systemd/system/display-manager.service"
                break
            fi
        done
    elif [ "$EDITION" = xfce ]; then
        # XFCE: LightDM autologin into the xfce session
        mkdir -p "$R/etc/lightdm"
        cat > "$R/etc/lightdm/lightdm.conf" <<'LDM'
[Seat:*]
autologin-user=evergo
autologin-user-timeout=0
user-session=xfce
LDM
        for dm in /usr/lib/systemd/system/lightdm.service \
                  /lib/systemd/system/lightdm.service; do
            if [ -e "$R$dm" ]; then
                rm -f "$R/etc/systemd/system/display-manager.service"
                ln -sfn "$dm" "$R/etc/systemd/system/display-manager.service"
                break
            fi
        done
    fi
fi

say "rootfs: verify"
test -x "$R/sbin/init"                        && echo "  sbin/init ok"
test -x "$R/usr/lib/systemd/systemd"          && echo "  systemd ok"
test -x "$R/usr/sbin/sshd"                    && echo "  sshd ok"
test -x "$R/usr/sbin/resize2fs"               && echo "  resize2fs ok"
test -x "$R/usr/sbin/e2fsck"                  && echo "  e2fsck ok"
test -x "$R/usr/local/bin/evergo-mode"        && echo "  evergo-mode ok"
test -x "$R/usr/local/bin/evergo-first-login" && echo "  first-login ok"
if [ "$DISTRO" = kali ]; then
    if [ ! -x "$R/usr/local/sbin/evergo-nethunter-gadget" ]; then
        echo "  !! /usr/local/sbin/evergo-nethunter-gadget missing from Kali rootfs"
        exit 1
    fi
    echo "  nethunter gadget helper ok"
fi
grep -q '^PubkeyAuthentication no' "$R/etc/ssh/sshd_config.d/10-bringup.conf" && echo "  sshd: password only"
echo "  hostname: $(cat "$R/etc/hostname" 2>/dev/null)"
# Clock / storage hygiene configured by the overlay.  These are warnings only: the
# enablement symlinks are always in the overlay, but their unit targets come from
# the distro (systemd-timesyncd is a separate package on Debian/Ubuntu), so a
# missing unit must be visible in the build log without failing an otherwise fine
# image.
if [ -e "$R/etc/systemd/system/sysinit.target.wants/systemd-timesyncd.service" ] && \
   { [ -e "$R/usr/lib/systemd/system/systemd-timesyncd.service" ] || \
     [ -e "$R/lib/systemd/system/systemd-timesyncd.service" ]; }; then
    echo "  NTP: systemd-timesyncd enabled"
else
    echo "  !! NTP: systemd-timesyncd is not enabled or not installed (no network clock)"
fi
if [ -e "$R/etc/systemd/system/timers.target.wants/fstrim.timer" ] && \
   { [ -e "$R/usr/lib/systemd/system/fstrim.timer" ] || [ -e "$R/lib/systemd/system/fstrim.timer" ]; }; then
    echo "  fstrim.timer enabled"
else
    echo "  !! fstrim.timer is not enabled (no periodic trim)"
fi
if grep -q '^LABEL=evergo[[:space:]]\+/[[:space:]]\+ext4[[:space:]].*noatime' "$R/etc/fstab" 2>/dev/null; then
    echo "  / mounted with noatime (fstab: LABEL=evergo)"
else
    echo "  !! /etc/fstab root entry is not LABEL=evergo ext4 with noatime"
    exit 1
fi

sync

say "rootfs image (ext4)"
# ext4 rather than f2fs: the filesystem has to grow from the shipped size to the whole
# partition on first boot, and f2fs's offline resize (resize.f2fs) never returns on
# this handset.  mke2fs -d populates the image from the directory in one step.
ROOTIMG="$WORK/rootfs.ext4"
rm -f "$ROOTIMG"
truncate -s "${ROOTFS_MB}M" "$ROOTIMG"
mke2fs -t ext4 -F -L evergo -m 1 -q -d "$R" "$ROOTIMG"
echo "  inodes: $(dumpe2fs -h "$ROOTIMG" 2>/dev/null | awk -F: '/Inode count/{gsub(/ /,"",$2); print $2}')"
echo "  blocks: $(dumpe2fs -h "$ROOTIMG" 2>/dev/null | awk -F: '/Block count/{gsub(/ /,"",$2); print $2}')"
e2fsck -fp "$ROOTIMG" >/dev/null 2>&1 || true

say "rootfs images"
cp -f "$ROOTIMG" "$OUT/rootfs.img"
gzip -9 -c "$ROOTIMG" > "$OUT/rootfs.img.gz"
img2simg "$ROOTIMG" "$OUT/rootfs.simg" 2>/dev/null && echo "  sparse image ok"
ls -l "$OUT"/rootfs.* | awk '{printf "  %-24s %s bytes\n", $9, $5}'

fi  # KERNEL_ONLY

# ------------------------------------------------------------- initramfs ----
if [ "$ROOTFS_ONLY" != 1 ] && [ "$UEFI_ONLY" != 1 ] && [ "$ESP_ONLY" != 1 ]; then
say "initramfs (mount rootfs, switch_root)"
IR="$WORK/initramfs"
rm -rf "$IR"; mkdir -p "$IR"/{bin,dev,proc,sys,tmp,run,newroot,usr/lib}
# Arch has /lib as a symlink to usr/lib and the ELF interpreter asks for
# /lib/ld-linux-aarch64.so.1, so mirror that layout here
ln -sfn usr/lib "$IR/lib"
# aarch64 *static* busybox: the initramfs has no libc of its own, and the build
# host's busybox would be the wrong architecture (this exact mistake gave
# "Failed to execute /init (error -8)" during bring-up).
BB="$WORK/busybox"
if [ ! -x "$BB" ]; then
    AIDX="https://$MIRROR_HOST/alpine/latest-stable/main/aarch64/"
    curl -fsSL -o "$WORK/bidx.html" "$AIDX"
    BBPKG=$(grep -oE 'busybox-static-[^"]*\.apk' "$WORK/bidx.html" | head -1)
    [ -n "$BBPKG" ] || { echo "cannot find alpine busybox-static"; exit 1; }
    curl -fsSL -o "$WORK/$BBPKG" "$AIDX$BBPKG"
    rm -rf "$WORK/bb" && mkdir -p "$WORK/bb"
    tar xzf "$WORK/$BBPKG" -C "$WORK/bb"
    cp "$WORK/bb/bin/busybox.static" "$BB"
fi
chmod 755 "$BB"
cp "$BB" "$IR/bin/busybox"; chmod 755 "$IR/bin/busybox"
# the init needs more than the bare minimum: dd and blockdev write the debug log and
# report sizes, df/head/tail/grep print them, touch writes the grown marker
# awk is not optional: delay() reads /proc/uptime with it.  When it was missing the
# busy-wait never ended, the watchdog feed loop stopped pinging and the phone reset every
# 31 seconds.  usleep is the preferred delay and ps/kill are needed to stop that loop.
for a in sh mount umount cat gzip losetup switch_root sleep usleep echo ls mkdir ln sync \
         dd blockdev df head tail grep sed touch cut awk ps kill killall \
         od tr printf \
         rm rmdir find ifconfig tc sysctl; do
    ln -sf busybox "$IR/bin/$a"
done
# the kernel opens /dev/console before exec'ing init; with an initramfs present
# prepare_namespace() never runs so devtmpfs is not mounted yet
if [ "$(id -u)" = 0 ]; then
    mknod "$IR/dev/console" c 5 1 && chmod 600 "$IR/dev/console"
    mknod "$IR/dev/null"    c 1 3 && chmod 666 "$IR/dev/null"
fi
# The first boot grows the filesystem to its partition, which needs e2fsck
# and resize2fs inside the initramfs together with their library closure.
IR_SRC="${INITRAMFS_ROOTFS:-$R}"
for tool in /usr/sbin/e2fsck /sbin/e2fsck /usr/sbin/resize2fs /sbin/resize2fs; do
    if [ -x "$IR_SRC$tool" ]; then
        python3 "$HERE/scripts/collect-libs.py" "$IR_SRC" "$tool" "$IR" | sed 's/^/  /'
    fi
done
# the init script below looks for the tools in /usr/sbin
for t in e2fsck resize2fs; do
    if [ -x "$IR/sbin/$t" ] && [ ! -e "$IR/usr/sbin/$t" ]; then
        mkdir -p "$IR/usr/sbin"
        ln -sfn "/sbin/$t" "$IR/usr/sbin/$t"
    fi
    [ -x "$IR/usr/sbin/$t" ] || echo "  !! $t missing from the initramfs, first-boot growth disabled"
done

# CDC-NCM gadget helper: the kernel no longer builds the legacy g_ether gadget, so the
# USB network interface is created here through configfs.  NCM (packet aggregation) is
# tried first, RNDIS second.
cp -f "$HERE/config/gadget-setup.sh" "$IR/gadget-setup.sh"
chmod 644 "$IR/gadget-setup.sh"

cat > "$IR/init" <<'INIT'
#!/bin/sh
# Mount the distribution root filesystem, grow it to its partition on the first
# boot, and hand over to systemd.
#
# Root device selection, in order:
#   1. root= from /proc/cmdline, if it names an existing block device
#   2. dedicated dual-boot GPT partition /dev/sdc60 (PARTLABEL=ubuntu) or
#      /dev/sda60 /dev/sdb60 /dev/sdd60
#   3. legacy single-system fallback: loop0 over /dev/sdc at offset 0x304000000
#      (12,952,010,752 bytes) - the filesystem spans the rest of the disk
#
# Optional cmdline hook: evergo.shrink=<size> runs `e2fsck -fy` +
# `resize2fs <rootdev> <size>` before the normal mount.  This is used when an
# existing single-system install has to be shrunk to make room for a new GPT
# partition layout (see docs/DUAL-BOOT.md).
#
# f2fs was tried first and abandoned: resize.f2fs never returns on this handset
# (three attempts, with -F, stdin on /dev/null and discard disabled), and
# ext4's resize2fs is what postmarketOS and the raphael-uboot project use for
# the same job.  The rootfs image is labelled "evergo" (see /etc/fstab); the
# initramfs mounts it explicitly with noatime from the very first mount.
UD_OFF=$((0x304000000))
export PATH=/usr/sbin:/usr/bin:/sbin:/bin

# Nothing below assumes sleep exists.  An earlier image was missing the applet and the
# console filled with "sleep: not found", so this falls back to usleep and then to
# polling /proc/uptime.
_now() { awk '{printf "%d", $1}' /proc/uptime 2>/dev/null || echo 0; }

# Probe the tools by running them, not with `command -v`: a dangling symlink passes
# command -v and then fails at exec time, which is exactly how the console ended up
# full of "sleep: not found".
HAVE_SLEEP=0
HAVE_USLEEP=0
if sleep 0.05 >/dev/null 2>&1; then HAVE_SLEEP=1; fi
if usleep 1000 >/dev/null 2>&1; then HAVE_USLEEP=1; fi

delay() {
    _n=${1:-1}
    if [ "$HAVE_SLEEP" = 1 ]; then
        sleep "$_n" 2>/dev/null && return 0
    fi
    if [ "$HAVE_USLEEP" = 1 ]; then
        usleep $((_n * 1000000)) 2>/dev/null && return 0
    fi
    # last resort: poll the kernel clock.  Bounded so a broken clock cannot hang boot.
    _e=$(( $(_now) + _n ))
    _guard=0
    while [ "$(_now)" -lt "$_e" ]; do
        _guard=$((_guard + 1))
        [ "$_guard" -gt 200000 ] && break
    done
}

# Log to a file only.  Printing to the console scrolls the kernel's Tux logo off the
# screen, which is why no penguin was visible even though CONFIG_LOGO is enabled.
log() {
    echo "[init] $*" >> /tmp/init.log 2>/dev/null
}

mount -t proc     none /proc 2>/dev/null
mount -t sysfs    none /sys  2>/dev/null
mount -t devtmpfs none /dev  2>/dev/null
mkdir -p /newroot /tmp

# ------------------------------------------------------------------ usb gadget --
# There is no built-in g_ether any more (its single UDC has to stay free for configfs),
# so the network interface is created here.  usb0 comes up before the disk work, which
# means the phone is reachable even while the filesystem is being grown.
. /gadget-setup.sh
setup_usb_gadget
GADGET_RC=$?
ifconfig usb0 169.254.42.1 netmask 255.255.0.0 up 2>/dev/null
# BBR wants an fq queue; the interface is created here, so the default qdisc never gets
# a chance to be applied by sysctl
tc qdisc replace dev usb0 root fq 2>/dev/null || true
sysctl -w net.ipv4.tcp_congestion_control=bbr >/dev/null 2>&1 || true
log "usb0: $(ifconfig usb0 2>/dev/null | awk '/inet addr/{print $2}' | cut -d: -f2) qdisc=$(tc qdisc show dev usb0 2>/dev/null | head -1 | awk '{print $2}') cc=$(cat /proc/sys/net/ipv4/tcp_congestion_control 2>/dev/null)"
: > /tmp/grow.log
log "init start"

# LK arms the hardware watchdog for 31 s and nothing else feeds it yet.  Keep the fd
# open across switch_root: re-opening /dev/watchdog afterwards fails, which is what
# caused a reboot loop every ~33 s.
WDT_PID=""
if [ -e /dev/watchdog ]; then
    exec 3>/dev/watchdog
    ( while : ; do echo . >&3; delay 8; done ) &
    WDT_PID=$!
    log "watchdog fed (pid $WDT_PID)"
fi

# mirror the log continuously, so a hang still leaves a readable trace

ROOTDEV=""
SHRINK=""
for arg in $(cat /proc/cmdline 2>/dev/null); do
    case "$arg" in
        root=*) ROOTDEV="${arg#root=}" ;;
        evergo.shrink=*) SHRINK="${arg#evergo.shrink=}" ;;
    esac
done
case "$ROOTDEV" in
    /dev/*) [ -b "$ROOTDEV" ] || ROOTDEV="" ;;
    *) ROOTDEV="" ;;
esac

i=0; while [ $i -lt 60 ]; do [ -b /dev/sdc ] && break; delay 1; i=$((i+1)); done
if [ -z "$ROOTDEV" ]; then
    for cand in /dev/sdc60 /dev/sda60 /dev/sdb60 /dev/sdd60 /dev/disk/by-partlabel/ubuntu; do
        if [ -b "$cand" ]; then ROOTDEV="$cand"; break; fi
    done
fi
if [ -z "$ROOTDEV" ] && [ -b /dev/sdc ]; then
    losetup -o "$UD_OFF" /dev/loop0 /dev/sdc 2>/dev/null
    [ -b /dev/loop0 ] && ROOTDEV=/dev/loop0
fi

if [ -b "$ROOTDEV" ]; then
    log "rootdev=$ROOTDEV size=$(blockdev --getsize64 "$ROOTDEV" 2>/dev/null)"
    if [ -n "$SHRINK" ]; then
        log "shrink hook: resize2fs $ROOTDEV $SHRINK"
        if [ -x /usr/sbin/e2fsck ] && [ -x /usr/sbin/resize2fs ]; then
            /usr/sbin/e2fsck -fy "$ROOTDEV" >> /tmp/grow.log 2>&1
            log "shrink e2fsck rc=$?"
            if /usr/sbin/resize2fs "$ROOTDEV" "$SHRINK" >> /tmp/grow.log 2>&1; then
                log "shrink resize2fs ok"
            else
                log "shrink resize2fs FAILED rc=$?"
            fi
        else
            log "shrink skipped: e2fsck/resize2fs missing"
        fi
    fi

    # noatime from the very first mount: the rootfs is on eMMC and every atime
    # update is a metadata write.  /etc/fstab also says noatime (systemd-remount-fs
    # re-applies it once userspace is up); this closes the window before that.
    mount -t ext4 -o rw,noatime "$ROOTDEV" /newroot 2>/dev/null
    MRC=$?
    log "mount rc=$MRC"
    if [ "$MRC" = "0" ] && [ ! -e /newroot/.evergo-grown ]; then
        log "growing to $(blockdev --getsize64 "$ROOTDEV" 2>/dev/null) bytes"
        umount /newroot 2>/dev/null
        GREW=0
        if [ -x /usr/sbin/resize2fs ]; then
            # -p is preen mode: never prompts, which matters because there is no tty
            if [ -x /usr/sbin/e2fsck ]; then
                /usr/sbin/e2fsck -fp "$ROOTDEV" >> /tmp/grow.log 2>&1
                log "e2fsck rc=$?"
            fi
            if /usr/sbin/resize2fs "$ROOTDEV" >> /tmp/grow.log 2>&1; then
                log "resize2fs ok"
                GREW=1
            else
                log "resize2fs FAILED rc=$?"
                cat /tmp/grow.log > /dev/console 2>/dev/null
            fi
        else
            log "resize2fs missing"
        fi
        mount -t ext4 -o rw,noatime "$ROOTDEV" /newroot 2>/dev/null
        log "remount rc=$?"
        if [ "$GREW" = 1 ]; then
            touch /newroot/.evergo-grown 2>/dev/null
            log "marker written rc=$?"
        else
            log "grow did not complete - marker NOT written, will retry next boot"
        fi
        df -h /newroot 2>/dev/null | tail -1 >> /tmp/grow.log
    elif [ -e /newroot/.evergo-grown ]; then
        log "already grown"
    fi
else
    log "no root device (checked root=, sd?60, legacy loop0)"
fi
# Bluetooth BD address: the BT stack reads /lib/firmware/mediatek/mt6833/BT_Addr
# (six bytes, most significant first) and falls back to HCI_QUIRK_INVALID_BDADDR
# when it is missing.  The factory address lives in the Android nvdata partition
# which we cannot decode here, so generate a locally-administered address once
# and persist it in the rootfs.  The BT probe of the next boot picks it up.
if [ -d /newroot/lib/firmware ]; then
    BTD=/newroot/lib/firmware/mediatek/mt6833
    if [ ! -e "$BTD/BT_Addr" ]; then
        mkdir -p "$BTD" 2>/dev/null
        bytes=$(head -c 6 /dev/urandom | od -An -tu1)
        set -- $bytes
        if [ "$#" -ge 6 ]; then
            b1=$(( (($1 & 0xfc) | 0x02) ))
            {
                printf "\\$(printf '%03o' "$b1")"
                printf "\\$(printf '%03o' "$2")"
                printf "\\$(printf '%03o' "$3")"
                printf "\\$(printf '%03o' "$4")"
                printf "\\$(printf '%03o' "$5")"
                printf "\\$(printf '%03o' "$6")"
            } > "$BTD/BT_Addr" 2>/dev/null && log "generated Bluetooth BD address"
        fi
    fi
fi

# A systemd rootfs built inside a chroot can lose the /sbin/init symlink that
# the systemd postinst normally creates.  Without it this initramfs fell through
# to a shell even though the system itself was perfectly bootable, which is how
# "the board never reaches switch_root" happened.  Create it here and hand over
# to an explicit init path so a missing /sbin/init cannot stop the boot.
INITBIN=""
if [ -x /newroot/usr/lib/systemd/systemd ]; then
    if [ ! -e /newroot/sbin/init ]; then
        ln -sfn ../lib/systemd/systemd /newroot/sbin/init 2>/dev/null
        log "created /sbin/init -> ../lib/systemd/systemd"
    fi
    if [ ! -e /newroot/usr/sbin/init ]; then
        ln -sfn ../lib/systemd/systemd /newroot/usr/sbin/init 2>/dev/null
    fi
fi
[ -x /newroot/sbin/init ] && INITBIN=/sbin/init
[ -z "$INITBIN" ] && [ -x /newroot/usr/sbin/init ] && INITBIN=/usr/sbin/init
[ -z "$INITBIN" ] && [ -x /newroot/init ] && INITBIN=/init
[ -z "$INITBIN" ] && [ -x /newroot/bin/sh ] && INITBIN=/bin/sh

if [ -n "$INITBIN" ]; then
    log "switch_root -> $INITBIN"
    # Stop the feed loop and close the fd before handing over.  Otherwise it survives
    # switch_root holding /dev/watchdog open, the systemd unit gets EBUSY, nobody feeds
    # the watchdog and the phone resets every 31 s.  nowayout=0, so closing the last
    # reference disarms it cleanly and the unit can take over.
    echo V >&3 2>/dev/null
    if [ -n "$WDT_PID" ]; then kill "$WDT_PID" 2>/dev/null; wait "$WDT_PID" 2>/dev/null; fi
    exec 3>&- 2>/dev/null
    log "watchdog handed over to systemd"
    mkdir -p /newroot/dev /newroot/proc /newroot/sys /newroot/run
    mount --move /dev  /newroot/dev  2>/dev/null
    mount --move /proc /newroot/proc 2>/dev/null
    mount --move /sys  /newroot/sys  2>/dev/null
    exec switch_root /newroot "$INITBIN"
fi

log "no init, dropping to a shell"
while : ; do /bin/sh; delay 1; done
INIT
chmod 755 "$IR/init"

# Fedora's dynamic loader only searches /usr/lib64 for these, and collect-libs.py
# flattens everything into /usr/lib.  Without the mirror e2fsck exits with
# "libext2fs.so.2: cannot open shared object file" and the grow silently does nothing.
if [ -d "$IR/usr/lib" ]; then
    mkdir -p "$IR/usr/lib64"
    cp -a "$IR/usr/lib/." "$IR/usr/lib64/" 2>/dev/null || true
    ln -sfn usr/lib64 "$IR/lib64" 2>/dev/null || true
fi
echo "  initramfs libs: $(ls "$IR/usr/lib" 2>/dev/null | wc -l) in usr/lib, $(ls "$IR/usr/lib64" 2>/dev/null | wc -l) in usr/lib64"

say "build kernel with the initramfs"
cd "$L"
# Drop the generated initramfs data so kbuild re-embeds the freshly generated tree.
rm -f "$KOUT"/usr/initramfs_data.cpio "$KOUT"/usr/initramfs_data.o \
      "$KOUT"/usr/initramfs_inc_data "$KOUT"/usr/.initramfs_data.cpio.d
make -s $KMAKE -j"$(nproc)" Image
IMG="$KOUT/arch/arm64/boot/Image"
[ -f "$IMG" ] || { echo "kernel build failed: $IMG missing"; exit 1; }
ls -l "$IMG"

say "stage UEFI kernel artifacts"
install -m 0644 "$IMG" "$OUT/Image"
install -m 0644 "$DTB" "$OUT/evergo.dtb"
mkdir -p "$OUT/esp/linux"
install -m 0644 "$OUT/Image" "$OUT/esp/linux/Image"
install -m 0644 "$OUT/evergo.dtb" "$OUT/esp/linux/evergo.dtb"
ls -l "$OUT/Image" "$OUT/evergo.dtb" "$OUT/esp/linux/Image" "$OUT/esp/linux/evergo.dtb"

fi  # ROOTFS_ONLY != 1

# ---------------------------------------------------------------- uefi ------
# Build the evergo-uefi-port firmware and package it into the hardware-validated
# 128 MiB boot_b layout.  The UEFI firmware boots the Linux Image/DTB from the
# ESP; it is independent of the kernel/rootfs jobs.
if [ "$UEFI_ONLY" = 1 ] || [ "$UEFI" = 1 ]; then
say "UEFI firmware (evergo-uefi-port)"
if [ -n "$UEFI_SRC" ]; then
    [ -d "$UEFI_SRC" ] || { echo "  !! UEFI_SRC=$UEFI_SRC does not exist" >&2; exit 1; }
    U="$(cd "$UEFI_SRC" && pwd)"
    echo "  reusing $U"
else
    U="$SRC/evergo-uefi-port"
    if [ ! -d "$U/.git" ]; then
        mkdir -p "$U"
        git -C "$U" init -q .
        git -C "$U" remote add origin "$UEFI_REPO"
    fi
    if ! git -C "$U" cat-file -e "$UEFI_COMMIT^{commit}" 2>/dev/null; then
        if ! git -C "$U" fetch --depth 1 origin "$UEFI_COMMIT"; then
            echo "  !! could not fetch UEFI commit $UEFI_COMMIT from $UEFI_REPO" >&2
            echo "     point UEFI_SRC at a checkout or fix network access" >&2
            exit 1
        fi
    fi
    git -C "$U" checkout -q "$UEFI_COMMIT" || {
        echo "  !! could not check out UEFI commit $UEFI_COMMIT" >&2; exit 1; }
    echo "  using pinned UEFI commit $UEFI_COMMIT"
fi

UEFI_TREE="${UEFI_WORKDIR:-$WORK/uefi-tree}"
case "$UEFI_TREE" in
    /*) ;;
    *) UEFI_TREE="$(pwd)/$UEFI_TREE" ;;
esac
if [ "$UEFI_SKIP_FETCH" = 1 ]; then
    echo "  UEFI_SKIP_FETCH=1: reusing $UEFI_TREE"
else
    echo "  fetching pinned UEFI dependencies into $UEFI_TREE"
    ( cd "$U" && bash scripts/fetch-deps.sh --workdir "$UEFI_TREE" --jobs "$(nproc)" )
fi
[ -f "$UEFI_TREE/Platforms/Xiaomi/evergoPkg/evergo.dsc" ] || {
    echo "  !! $UEFI_TREE is not a prepared evergo UEFI tree" >&2; exit 1; }

UEFI_NDK_ARGS=()
if [ -n "$UEFI_NDK" ]; then
    [ -d "$UEFI_NDK" ] || { echo "  !! UEFI_NDK=$UEFI_NDK does not exist" >&2; exit 1; }
    export ANDROID_NDK_ROOT="$UEFI_NDK"
    UEFI_NDK_ARGS=(--ndk "$UEFI_NDK")
fi

UEFI_FD="$WORK/uefi/SILICIUM_UEFI.fd"
UEFI_SHIM="$WORK/uefi/BootShim.bin"
mkdir -p "$WORK/uefi"
( cd "$U" && bash scripts/build.sh --tree "$UEFI_TREE" --out "$UEFI_FD" ${UEFI_NDK_ARGS[@]+"${UEFI_NDK_ARGS[@]}"} )
( cd "$U" && bash scripts/build-shim.sh --tree "$UEFI_TREE" --out "$UEFI_SHIM" ${UEFI_NDK_ARGS[@]+"${UEFI_NDK_ARGS[@]}"} )

UEFI_DTB="$UEFI_TREE/Resources/DTBs/evergo.dtb"
[ -f "$UEFI_DTB" ] || { echo "  !! missing UEFI DTB: $UEFI_DTB" >&2; exit 1; }
if [ -z "$UEFI_BUILD_LABEL" ]; then
    UEFI_BUILD_LABEL="uefi-$(git -C "$U" rev-parse --short HEAD 2>/dev/null || echo local)"
fi
[ -n "$UEFI_BUILD_DATE" ] || UEFI_BUILD_DATE="$(date -u +%F)"
python3 "$HERE/scripts/pack-uefi-boot.py" \
    --fd "$UEFI_FD" \
    --shim "$UEFI_SHIM" \
    --dtb "$UEFI_DTB" \
    --template-dir "$HERE/config/uefi" \
    --build-label "$UEFI_BUILD_LABEL" \
    --stamp-date "$UEFI_BUILD_DATE" \
    --out "$OUT/boot-uefi.img"
install -m 0644 "$UEFI_FD" "$OUT/SILICIUM_UEFI.fd"
ls -l "$OUT/boot-uefi.img" "$OUT/SILICIUM_UEFI.fd"
fi  # UEFI_ONLY or UEFI

# ---------------------------------------------------------------- esp ------
# Build the filesystem image written to the GPT esp partition.
# The image is 1 GiB FAT32 with 4096-byte logical sectors (the UFS sector size)
# and contains /linux/Image, /linux/evergo.dtb and /EFI/UniXNU/unixnu.toml.
# ESP_ONLY=1 packages prebuilt ESP_IMAGE/ESP_DTB files without rebuilding the
# kernel (used by the CI esp job); ESP=1 adds the image to a normal build.
if [ "$ESP_ONLY" = 1 ] || [ "$ESP" = 1 ]; then
say "ESP filesystem image (FAT32, 4096-byte sectors)"
ESP_IN="${ESP_IMAGE:-$OUT/Image}"
ESP_DTB_IN="${ESP_DTB:-$OUT/evergo.dtb}"
ESP_CFG="${ESP_CONFIG:-$HERE/config/esp/unixnu.toml}"
case "$ESP_IN" in /*) ;; *) ESP_IN="$(pwd)/$ESP_IN" ;; esac
case "$ESP_DTB_IN" in /*) ;; *) ESP_DTB_IN="$(pwd)/$ESP_DTB_IN" ;; esac
case "$ESP_CFG" in /*) ;; *) ESP_CFG="$(pwd)/$ESP_CFG" ;; esac
for f in "$ESP_IN" "$ESP_DTB_IN" "$ESP_CFG"; do
    [ -f "$f" ] || { echo "  !! missing ESP input: $f" >&2; exit 1; }
done
python3 "$HERE/scripts/make-esp-image.py" \
    --image "$ESP_IN" \
    --dtb "$ESP_DTB_IN" \
    --config "$ESP_CFG" \
    --size-mib "$ESP_SIZE_MIB" \
    --label ESP \
    --out "$OUT/esp.img"
gzip -9 -n -c "$OUT/esp.img" > "$OUT/esp.img.gz"
ls -l "$OUT/esp.img" "$OUT/esp.img.gz"
fi  # ESP_ONLY or ESP

say "artifacts"
ls -l "$OUT/Image" "$OUT/evergo.dtb" "$OUT"/rootfs.img "$OUT"/rootfs.img.gz "$OUT"/rootfs.simg \
    "$OUT/esp.img" "$OUT/esp.img.gz" "$OUT/boot-uefi.img" "$OUT/SILICIUM_UEFI.fd" 2>/dev/null \
    | awk '{printf "  %-28s %s bytes\n", $9, $5}' || true
cat > "$OUT/SHA256SUMS" <<'EOF'
EOF
( cd "$OUT" && sha256sum Image evergo.dtb rootfs.img rootfs.img.gz rootfs.simg \
    esp.img esp.img.gz boot-uefi.img SILICIUM_UEFI.fd 2>/dev/null >> SHA256SUMS || true )
cat "$OUT/SHA256SUMS"

say "next steps"
if [ -f "$OUT/esp.img" ]; then
    cat <<'MSG'
  ESP image: write the 1 GiB FAT32 filesystem image to the GPT esp partition,
  NOT to the whole disk /dev/sdc:
      sudo umount /mnt/esp 2>/dev/null || true
      sudo dd if=out/esp.img of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
      # or compressed: gzip -dc out/esp.img.gz | sudo dd of=/dev/disk/by-partlabel/esp bs=4M conv=fsync
  It contains /linux/Image, /linux/evergo.dtb and /EFI/UniXNU/unixnu.toml.
MSG
fi
if [ -f "$OUT/esp/linux/Image" ] || [ -f "$OUT/esp/linux/evergo.dtb" ]; then
    cat <<'MSG'
  ESP manual update: copy out/esp/linux/Image and out/esp/linux/evergo.dtb to the ESP:
      mount /dev/sdc61 /mnt/esp      # FAT32 ESP, PARTLABEL=esp
      cp out/esp/linux/* /mnt/esp/linux/
      umount /mnt/esp
MSG
fi
if [ -f "$OUT/boot-uefi.img" ]; then
    cat <<'MSG'
  UEFI boot slot: flash out/boot-uefi.img to boot_b (fastboot, NOT dd from Ubuntu):
      fastboot flash boot_b boot-uefi.img
      fastboot --set-active=b
  Boot menu: Evergo Linux / Android (Slot A) / UniXNU.
MSG
fi
if [ -f "$OUT/rootfs.simg" ] || [ -f "$OUT/rootfs.img.gz" ]; then
    cat <<'MSG'
  Rootfs: write to the dedicated ubuntu GPT partition (/dev/sdc60 in dual-boot)
  via TWRP/adb/SSH dd, or convert/serve as needed; see docs/DUAL-BOOT.md.
  First boot mounts the rootfs automatically (initramfs prefers /dev/sdc60,
  falls back to loop0 on legacy single-system installs) and grows it.
MSG
fi
cat <<'MSG'

  On first boot the phone comes up as a DHCP client on usb0 (router mode) and also
  holds 169.254.42.1/16, so a directly attached PC can reach it without any
  configuration:
      ssh root@169.254.42.1        (password: evergo, then the first-login wizard)
MSG

say "done"
printf '  🎉 build finished in %ss\n' "$((SECONDS-BUILD_T0))"
for f in "$OUT/Image" "$OUT/evergo.dtb" "$OUT/rootfs.simg" "$OUT/esp.img" "$OUT/esp.img.gz" "$OUT/boot-uefi.img" "$OUT/SILICIUM_UEFI.fd"; do
    [ -f "$f" ] && printf '  📦 %-24s %s bytes\n' "$(basename "$f")" "$(stat -c%s "$f")"
done
printf '  💾 %s\n' "$OUT"
