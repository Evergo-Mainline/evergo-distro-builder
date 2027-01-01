#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Kali NetHunter ARM64 root filesystem for evergo, from the official NetHunter
# generic rootfs tarball.
#
# The handset boots this rootfs natively on the dedicated ubuntu partition (not
# as an Android chroot).  Kali publishes three generic ARM64 NetHunter rootfs
# variants at https://kali.download/nethunter-images/:
#   minimal  -> kali-nethunter-rootfs-minimal-arm64.tar.xz (CLI NetHunter core)
#   nano     -> kali-nethunter-rootfs-nano-arm64.tar.xz
#   full     -> kali-nethunter-rootfs-full-arm64.tar.xz (XFCE + NetHunter full)
#
# Edition mapping: minimal -> minimal, nano -> nano, nethunter -> full.
# The tarball is pinned to NETHUNTER_VERSION (default 2026.4) and verified
# against the published SHA256SUMS before extraction.  Android/chroot-only
# directories are removed, then distro-common.sh normalizes the Debian-family
# rootfs (apt mirror, base packages, root password, SSH/systemd, cleanup).
#
# Usage: distro-kali.sh <rootfs-dir>
set -euo pipefail

R="${1:?usage: distro-kali.sh <rootfs-dir>}"
VERSION="${NETHUNTER_VERSION:-${KALI_VERSION:-2026.4}}"
EDITION="${EVERGO_EDITION:-minimal}"
HERE="$(cd "$(dirname "$0")" && pwd)"
WORK="${WORK:-/tmp/evergo-work}"

case "$EDITION" in
    minimal)          VARIANT=minimal ;;
    nano)             VARIANT=nano ;;
    nethunter|full)   VARIANT=full ;;
    *)
        echo "  !! Kali NetHunter supports EDITION=minimal|nano|nethunter (got: $EDITION)" >&2
        exit 1
        ;;
esac

# Official NetHunter rootfs security: require the published SHA256SUMS by
# default (EVERGO_VERIFY_DOWNLOADS=1 or 0 remain explicit escape hatches).
: "${EVERGO_VERIFY_DOWNLOADS:=strict}"
# shellcheck source=verify-download.sh
. "$HERE/verify-download.sh"

log() { printf '  %s\n' "$*"; }

mkdir -p "$WORK"
rm -rf "$R"
mkdir -p "$R" "$(dirname "$R")"

TARBALL_NAME="kali-nethunter-rootfs-$VARIANT-arm64.tar.xz"
BASES=()
if [ -n "${KALI_ROOTFS_MIRROR:-}" ]; then
    BASES+=("${KALI_ROOTFS_MIRROR%/}")
fi
BASES+=(
    "https://kali.download/nethunter-images/kali-$VERSION/rootfs"
    "https://cdimage.kali.org/nethunter-images/kali-$VERSION/rootfs"
)

if [ -n "${KALI_ROOTFS_TARBALL:-}" ] && [ -s "$KALI_ROOTFS_TARBALL" ]; then
    TARBALL="$KALI_ROOTFS_TARBALL"
    log "reusing KALI_ROOTFS_TARBALL=$TARBALL"
else
    TARBALL="$WORK/$TARBALL_NAME"
    if [ ! -s "$TARBALL" ]; then
        log "downloading Kali NetHunter $VERSION ($VARIANT) arm64 rootfs"
        ok=0
        for base in "${BASES[@]}"; do
            url="$base/$TARBALL_NAME"
            log "  $url"
            if curl -fsSL --max-time 1800 -o "$TARBALL" "$url"; then
                ok=1
                break
            fi
            rm -f "$TARBALL"
        done
        [ "$ok" = 1 ] || { echo "  !! cannot download $TARBALL_NAME"; exit 1; }
    else
        log "reusing cached $TARBALL_NAME"
    fi
fi

SUM_URLS=()
for base in "${BASES[@]}"; do
    SUM_URLS+=("$base/SHA256SUMS")
done
verify_download "$TARBALL" "$TARBALL_NAME" \
    "Kali NetHunter $VERSION $VARIANT arm64 rootfs" "${SUM_URLS[@]}"

log "extracting $(stat -c%s "$TARBALL") bytes"
tar -xJf "$TARBALL" -C "$R" --numeric-owner --strip-components=1

# The official tarball has a single kali-arm64/ top directory; be defensive if
# that ever changes.
if [ ! -e "$R/usr/lib/os-release" ] && [ ! -e "$R/etc/os-release" ]; then
    inner=$(find "$R" -mindepth 1 -maxdepth 1 -type d | head -1)
    if [ -n "$inner" ] && [ -e "$inner/etc" ]; then
        log "flattening $(basename "$inner")"
        shopt -s dotglob
        mv "$inner"/* "$R"/ 2>/dev/null || true
        shopt -u dotglob
        rmdir "$inner" 2>/dev/null || true
    fi
fi
[ -e "$R/usr/lib/os-release" ] || [ -e "$R/etc/os-release" ] || {
    echo "  !! Kali rootfs extraction did not produce /etc/os-release"; exit 1; }

# The Android-chroot payload contains empty mount points that are meaningless on
# a native boot; keep /captures because NetHunter tools use it for output.
for d in sdcard external_sd system; do
    if [ -d "$R/$d" ]; then
        rmdir "$R/$d" 2>/dev/null || log "keeping non-empty chroot dir /$d"
    fi
done
rm -rf "$R/root/.vnc" "$R/home/kali/.vnc" 2>/dev/null || true

log "extracted $(find "$R" -xdev -type f 2>/dev/null | wc -l) files"
log "configuring Kali NetHunter $VERSION ($VARIANT)"
EVERGO_EDITION="$EDITION" bash "$HERE/distro-common.sh" "$R" kali

log "done: $(du -sh "$R" | cut -f1)"
