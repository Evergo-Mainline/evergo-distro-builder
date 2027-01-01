#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
#
# Build and install the evergo camera userspace stack into a distribution
# rootfs:
#   * libcamera 0.8 (Evergo branch: software ISP, rotation, sensor helpers)
#   * PipeWire libspa-libcamera.so (Evergo branch: rotated mount sizes)
#   * snapshot-video-scale LD_PRELOAD helper
#   * libcamera runtime configuration and udev rules (config/camera)
#
# The build runs inside the target rootfs chroot under qemu-user, so the
# resulting binaries are linked against the target distribution's libraries.
# Sources are pinned by SHA; local checkouts can be supplied with
# LIBCAMERA_SRC/PIPEWIRE_SRC/SNAPSHOT_SCALE_SRC for development.
#
# Usage: scripts/camera-userland.sh <rootfs-dir> [distro] [edition]

set -euo pipefail

R="${1:?usage: camera-userland.sh <rootfs-dir> [distro] [edition]}"
DISTRO="${2:-ubuntu}"
EDITION="${3:-desktop}"
HERE="$(cd "$(dirname "$0")/.." && pwd)"
SRC="${SRC:-$HERE/out/src}"

log() { printf '  %s\n' "$*"; }
die() { printf '  !! camera-userland: %s\n' "$*" >&2; exit 1; }

case "$DISTRO" in
    ubuntu|debian) ;;
    *) die "camera userland build is only implemented for apt-based distributions (got $DISTRO)" ;;
esac

[ "$(id -u)" = 0 ] || die "must run as root (called from build.sh)"
[ -d "$R" ] || die "rootfs directory does not exist: $R"

LIBCAMERA_REPO="${LIBCAMERA_REPO:-https://github.com/Evergo-Mainline/libcamera.git}"
LIBCAMERA_COMMIT="${LIBCAMERA_COMMIT:-43a31f96eb257726bde5111faa879303cff1d610}"
PIPEWIRE_REPO="${PIPEWIRE_REPO:-https://github.com/Evergo-Mainline/pipewire.git}"
PIPEWIRE_COMMIT="${PIPEWIRE_COMMIT:-3654999b1b8247b97648f8e37a5708edef5f4c6d}"
SNAPSHOT_SCALE_REPO="${SNAPSHOT_SCALE_REPO:-https://github.com/Evergo-Mainline/snapshot-video-scale.git}"
SNAPSHOT_SCALE_COMMIT="${SNAPSHOT_SCALE_COMMIT:-b099947c3cd4228c565b529e8b301c157cdbaac5}"

ensure_pinned_repo() {
    local dest="$1" repo="$2" commit="$3"
    mkdir -p "$(dirname "$dest")"
    if [ ! -d "$dest/.git" ]; then
        rm -rf "$dest"
        mkdir -p "$dest"
        git -C "$dest" init -q
        git -C "$dest" remote add origin "$repo"
    else
        git -C "$dest" remote set-url origin "$repo"
    fi
    if ! git -C "$dest" cat-file -e "$commit^{commit}" 2>/dev/null; then
        log "fetching $(basename "$dest") @ ${commit:0:12}"
        git -C "$dest" fetch --depth 1 origin "$commit" >/dev/null 2>&1 || \
            die "could not fetch $repo @ $commit"
    fi
    git -C "$dest" checkout -q -f --detach "$commit" || \
        die "could not check out $commit in $dest"
}

# ---------------------------------------------------------------- sources ----
if [ -n "${LIBCAMERA_SRC:-}" ]; then
    [ -d "$LIBCAMERA_SRC" ] || die "LIBCAMERA_SRC is not a directory: $LIBCAMERA_SRC"
    LM_TREE="$LIBCAMERA_SRC"
else
    LM_TREE="$SRC/camera/libcamera"
    ensure_pinned_repo "$LM_TREE" "$LIBCAMERA_REPO" "$LIBCAMERA_COMMIT"
fi
if [ -n "${PIPEWIRE_SRC:-}" ]; then
    [ -d "$PIPEWIRE_SRC" ] || die "PIPEWIRE_SRC is not a directory: $PIPEWIRE_SRC"
    PW_TREE="$PIPEWIRE_SRC"
else
    PW_TREE="$SRC/camera/pipewire"
    ensure_pinned_repo "$PW_TREE" "$PIPEWIRE_REPO" "$PIPEWIRE_COMMIT"
fi
if [ -n "${SNAPSHOT_SCALE_SRC:-}" ]; then
    [ -d "$SNAPSHOT_SCALE_SRC" ] || die "SNAPSHOT_SCALE_SRC is not a directory: $SNAPSHOT_SCALE_SRC"
    SS_TREE="$SNAPSHOT_SCALE_SRC"
else
    SS_TREE="$SRC/camera/snapshot-video-scale"
    ensure_pinned_repo "$SS_TREE" "$SNAPSHOT_SCALE_REPO" "$SNAPSHOT_SCALE_COMMIT"
fi
[ -f "$SS_TREE/snapshot-video-scale.c" ] || \
    die "snapshot-video-scale.c not found in $SS_TREE"

# Static board configuration (also copied by build.sh for all images; keep the
# standalone invocation working too).
if [ -d "$HERE/config/camera" ]; then
    cp -r "$HERE/config/camera/." "$R/"
fi

# ---------------------------------------------------------------- chroot -----
QEMU_HOST="/usr/bin/qemu-aarch64-static"
[ -x "$QEMU_HOST" ] || die "$QEMU_HOST is missing (install qemu-user-static)"
[ -x "$R/sbin/init" ] || [ -x "$R/usr/lib/systemd/systemd" ] || \
    die "$R does not look like a populated rootfs"

QEMU_IN="$R/usr/bin/qemu-aarch64-static"
QEMU_CREATED=0
if [ ! -e "$QEMU_IN" ]; then
    mkdir -p "$R/usr/bin"
    cp -f "$QEMU_HOST" "$QEMU_IN"
    chmod 755 "$QEMU_IN"
    QEMU_CREATED=1
fi
mkdir -p "$R/tmp"
chmod 1777 "$R/tmp" 2>/dev/null || true

STAGE="$R/tmp/evergo-camera"
# Path of the same staging directory *inside* the chroot.  The host path
# ($R/tmp/...) does not exist after chroot(); every command passed to
# chroot_run() must use this path instead.
CSTAGE="/tmp/evergo-camera"
POLICY_RC="$R/usr/sbin/policy-rc.d"
POLICY_CREATED=0
cleanup() {
    rm -rf "$STAGE" 2>/dev/null || true
    if [ "$POLICY_CREATED" = 1 ]; then
        rm -f "$POLICY_RC" 2>/dev/null || true
    fi
    if [ "$QEMU_CREATED" = 1 ]; then
        rm -f "$QEMU_IN" 2>/dev/null || true
    fi
}
trap cleanup EXIT

# Copy sources into the rootfs; chroot cannot see host paths.
log "staging camera sources into rootfs"
rm -rf "$STAGE"
mkdir -p "$STAGE/libcamera" "$STAGE/pipewire/spa/plugins"
tar -C "$LM_TREE" \
    --exclude=./build --exclude=./builddir --exclude=./.git \
    -cf - . | tar -C "$STAGE/libcamera" -xf -
printf '%s\n' "0.8.0+evergo" > "$STAGE/libcamera/.tarball-version"
cp -a "$PW_TREE/spa/include" "$STAGE/pipewire/spa/"
cp -a "$PW_TREE/spa/plugins/libcamera" "$STAGE/pipewire/spa/plugins/"
cp -f "$SS_TREE/snapshot-video-scale.c" "$STAGE/snapshot-video-scale.c"

chroot_run() {
    chroot "$R" /usr/bin/qemu-aarch64-static /bin/sh -c "$1"
}

# Ensure DNS is available to the build chroot (the distro scripts normally
# leave resolv.conf behind, but a standalone call may not).
if [ ! -s "$R/etc/resolv.conf" ] && [ -s /etc/resolv.conf ]; then
    cp -L /etc/resolv.conf "$R/etc/resolv.conf"
fi

# dpkg postinst scripts check invoke-rc.d/systemctl; in a chroot there is no
# init, so make service actions a no-op (distro-common removes its copy at the
# end of its own phase).
if [ ! -e "$POLICY_RC" ]; then
    mkdir -p "$(dirname "$POLICY_RC")"
    printf '#!/bin/sh\nexit 101\n' > "$POLICY_RC"
    chmod 755 "$POLICY_RC"
    POLICY_CREATED=1
fi

# ------------------------------------------------------------- packages ------
RUNTIME_PKGS="pipewire wireplumber gstreamer1.0-tools gstreamer1.0-pipewire gstreamer1.0-libcamera libspa-0.2-libcamera"
if [ "$EDITION" = desktop ] && [ "$DISTRO" = ubuntu ]; then
    RUNTIME_PKGS="$RUNTIME_PKGS gnome-snapshot"
fi
BUILD_PKGS="meson ninja-build pkg-config gcc g++ make python3 python3-ply python3-yaml \
    ca-certificates openssl \
    libudev-dev libyaml-dev libssl-dev libegl-dev libgles-dev libdrm-dev \
    libpipewire-0.3-dev libspa-0.2-dev"

log "installing camera runtime + build packages in $DISTRO chroot"
chroot_run "
set -e
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y --no-install-recommends \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    $RUNTIME_PKGS $BUILD_PKGS
apt-get clean
rm -rf /var/lib/apt/lists/*
"

# ------------------------------------------------------------- libcamera -----
log "building libcamera 0.8 (evergo-cam)"
chroot_run "
set -e
cd $CSTAGE/libcamera
meson setup build \
    --prefix=/usr \
    --libdir=lib/aarch64-linux-gnu \
    --sysconfdir=/etc \
    -Dpipelines=simple \
    -Dipas=softisp \
    -Dgstreamer=disabled \
    -Dcam=disabled \
    -Dqcam=disabled \
    -Dpycamera=disabled \
    -Dlc-compliance=disabled \
    -Ddocumentation=disabled \
    -Dtest=false \
    -Dwerror=false \
    -Dbuildtype=release
ninja -C build -j$(nproc)
ninja -C build install
"

# ABI compatibility: Ubuntu 26.04 ships libcamera 0.7 consumers (GStreamer's
# libgstlibcamera, etc.).  The Evergo 0.8 branch keeps the old
# generateConfiguration(Span<>) symbol and the 0.7 shared objects are replaced
# by 0.8 plus 0.7 compatibility links so those consumers keep loading.
log "switching system libcamera links to 0.8 (0.7 ABI compatibility)"
chroot_run '
set -e
LIBDIR=""
for d in /usr/lib/aarch64-linux-gnu /usr/lib64 /usr/lib; do
    if [ -f "$d/libcamera.so.0.8.0" ]; then LIBDIR="$d"; break; fi
done
if [ -z "$LIBDIR" ]; then
    echo "  !! libcamera.so.0.8.0 not found after install" >&2
    exit 1
fi
[ -f "$LIBDIR/libcamera-base.so.0.8.0" ] || {
    echo "  !! libcamera-base.so.0.8.0 not found in $LIBDIR" >&2
    exit 1
}
rm -f "$LIBDIR/libcamera.so.0.7" "$LIBDIR/libcamera.so.0.7.0" \
      "$LIBDIR/libcamera-base.so.0.7" "$LIBDIR/libcamera-base.so.0.7.0"
ln -sfn libcamera.so.0.8.0 "$LIBDIR/libcamera.so.0.7"
ln -sfn libcamera-base.so.0.8.0 "$LIBDIR/libcamera-base.so.0.7"
ldconfig 2>/dev/null || true
'

# ------------------------------------------------------------- PipeWire ------
log "building PipeWire SPA libcamera plugin (evergo-rotation)"
chroot_run "
set -e
PW=$CSTAGE/pipewire
OBJ=$CSTAGE/spa-obj
mkdir -p \$OBJ
if [ -f /usr/include/spa-0.2/spa/support/plugin.h ]; then
    SPA_CFLAGS='-I/usr/include/spa-0.2'
else
    SPA_CFLAGS='-I'\$PW'/spa/include'
fi
gcc -O2 -fPIC \$SPA_CFLAGS -I/usr/include/libcamera \
    -c \$PW/spa/plugins/libcamera/libcamera.c -o \$OBJ/libcamera.o
for f in libcamera-manager.cpp libcamera-device.cpp libcamera-source.cpp; do
    g++ -std=c++20 -O2 -fPIC \$SPA_CFLAGS -I/usr/include/libcamera \
        -c \$PW/spa/plugins/libcamera/\$f -o \$OBJ/\${f%.cpp}.o
done
g++ -shared -Wl,-soname,libspa-libcamera.so -o $CSTAGE/libspa-libcamera.so \
    \$OBJ/*.o -lcamera -lcamera-base -lpthread
"

SPA_REL="usr/lib/aarch64-linux-gnu/spa-0.2"
if [ -d "$R/usr/lib64/spa-0.2" ]; then
    SPA_REL="usr/lib64/spa-0.2"
elif [ ! -d "$R/usr/lib/aarch64-linux-gnu/spa-0.2" ] && [ -d "$R/usr/lib/spa-0.2" ]; then
    SPA_REL="usr/lib/spa-0.2"
fi
mkdir -p "$R/$SPA_REL/libcamera"
install -m 0644 "$STAGE/libspa-libcamera.so" "$R/$SPA_REL/libcamera/libspa-libcamera.so"

# ------------------------------------------------------------- Snapshot ------
log "building snapshot-video-scale helper"
chroot_run "
set -e
gcc -shared -fPIC -O2 -Wall -Wextra \
    -o $CSTAGE/libsnapshot-video-scale.so \
    $CSTAGE/snapshot-video-scale.c -ldl
"
mkdir -p "$R/usr/local/lib"
install -m 0755 "$STAGE/libsnapshot-video-scale.so" \
    "$R/usr/local/lib/libsnapshot-video-scale.so"

# ------------------------------------------------------------ verify ---------
log "verifying installed camera files"
[ -f "$R/etc/libcamera/configuration.yaml" ] || die "missing /etc/libcamera/configuration.yaml"
[ -f "$R/etc/udev/rules.d/70-dma-heap-video.rules" ] || die "missing dma-heap udev rule"
[ -f "$R/usr/share/libcamera/ipa/softisp/s5kjn1.yaml" ] || die "missing s5kjn1 tuning file"
[ -f "$R/usr/local/lib/libsnapshot-video-scale.so" ] || die "missing snapshot-video-scale helper"
[ -f "$R/$SPA_REL/libcamera/libspa-libcamera.so" ] || die "missing libspa-libcamera.so"

chroot_run '
set -e
LIBDIR=""
for d in /usr/lib/aarch64-linux-gnu /usr/lib64 /usr/lib; do
    if [ -f "$d/libcamera.so.0.8.0" ]; then LIBDIR="$d"; break; fi
done
[ -n "$LIBDIR" ] || { echo "  !! libcamera 0.8 missing" >&2; exit 1; }
[ -f /usr/share/libcamera/ipa/softisp/s5kjn1.yaml ] || { echo "  !! tuning missing" >&2; exit 1; }
SPA_SO=""
for f in /usr/lib/aarch64-linux-gnu/spa-0.2/libcamera/libspa-libcamera.so \
         /usr/lib64/spa-0.2/libcamera/libspa-libcamera.so \
         /usr/lib/spa-0.2/libcamera/libspa-libcamera.so; do
    if [ -e "$f" ]; then SPA_SO="$f"; break; fi
done
[ -n "$SPA_SO" ] || { echo "  !! libspa-libcamera.so missing" >&2; exit 1; }
for f in "$LIBDIR/libcamera.so.0.8.0" \
         "$LIBDIR/libcamera-base.so.0.8.0" \
         "$LIBDIR/libcamera.so.0.7" \
         "$LIBDIR/libcamera/ipa/ipa_softisp.so" \
         "$LIBDIR/libcamera/ipa/ipa_softisp.so.sign" \
         "$SPA_SO"; do
    [ -e "$f" ] || { echo "  !! expected file missing: $f" >&2; exit 1; }
done
if command -v ldd >/dev/null 2>&1; then
    for f in "$LIBDIR/libcamera.so.0.8.0" \
             "$LIBDIR/libcamera/ipa/ipa_softisp.so" \
             "$SPA_SO"; do
        if ldd "$f" 2>/dev/null | grep -q "not found"; then
            echo "  !! unresolved dependency in $f" >&2
            ldd "$f" >&2 || true
            exit 1
        fi
    done
fi
echo "  libcamera 0.8 + ipa_softisp + SPA plugin + tuning present"
'

log "camera userspace ready"
