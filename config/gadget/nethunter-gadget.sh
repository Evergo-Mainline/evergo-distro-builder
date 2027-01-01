#!/bin/sh
# SPDX-License-Identifier: GPL-3.0-or-later
#
# evergo-nethunter-gadget: 在 initramfs 已建立的 configfs USB gadget
# (/sys/kernel/config/usb_gadget/evergo) 上动态挂载 HID 或大容量存储功能。
#
# 现有 evergo gadget 还承载 USB 网络（NCM/RNDIS）。修改 config 前必须先解绑
# UDC，修改后重新绑定；因此过程中 usb0 会短暂断开并重新枚举。建议在本机
# 终端或通过串口/ADB 运行，不要通过一条依赖 usb0 的 SSH 会话来执行需要
# 重新绑定 UDC 的命令。
#
# 需要内核内建：
#   CONFIG_USB_CONFIGFS_F_HID=y              -> /dev/hidg0
#   CONFIG_USB_CONFIGFS_MASS_STORAGE=y       -> mass_storage.usb0
# 本仓库的 evergo.config 已包含这些选项，并由 build.sh 断言。

set -u

GADGET_ROOT="${EVERGO_GADGET_ROOT:-/sys/kernel/config/usb_gadget}"
UDC_ROOT="${EVERGO_UDC_ROOT:-/sys/class/udc}"
G="$GADGET_ROOT/evergo"
CFG=""
HID_NAME="hid.usb0"
MS_NAME="mass_storage.usb0"
HID_NODE="${EVERGO_HID_NODE:-/dev/hidg0}"

NEED_REBIND=0
TARGET_UDC=""

log() {
    printf 'evergo-nethunter-gadget: %s\n' "$*" >&2
}

die() {
    log "ERROR: $*"
    exit 1
}

usage() {
    cat <<'EOF'
Usage: evergo-nethunter-gadget <command>

Commands:
  status                    Show gadget/UDC, linked functions and HID node state.
  hid keyboard              Attach a boot keyboard HID function (alias: hid on).
  hid mouse                 Attach a boot mouse HID function.
  hid off                   Remove the HID function.
  storage on <path> [ro|rw] Attach USB mass storage backed by a regular file or
                            block device (default rw).
  storage off               Remove the mass storage function.
  help                      Show this help.

Notes:
  - Modifying the gadget unbinds and rebinds the UDC, so usb0 may re-enumerate.
  - HID reports are written to /dev/hidg0 after "hid keyboard" or "hid mouse".
  - The backing file for "storage on" must already exist.  Create one with e.g.:
      truncate -s 4G /root/usb-share.img
  - Only one HID function (keyboard OR mouse) is supported at a time.
EOF
}

ensure_root() {
    if [ -z "${EVERGO_GADGET_ROOT:-}" ] && [ "$(id -u)" -ne 0 ]; then
        die "must be run as root (needed to modify configfs/UDC)"
    fi
}

ensure_configfs_mounted() {
    # In tests EVERGO_GADGET_ROOT points at a mock directory; do not touch mounts.
    if [ -n "${EVERGO_GADGET_ROOT:-}" ]; then
        return 0
    fi
    if ! grep -qs ' /sys/kernel/config configfs ' /proc/mounts; then
        mount -t configfs none /sys/kernel/config 2>/dev/null || true
    fi
}

get_bound_udc() {
    if [ -s "$G/UDC" ]; then
        cat "$G/UDC" 2>/dev/null | tr -d '\r\n'
    fi
}

first_udc() {
    if [ -d "$UDC_ROOT" ]; then
        ls "$UDC_ROOT" 2>/dev/null | head -n 1
    fi
}

require_gadget() {
    ensure_configfs_mounted
    [ -d "$G" ] || die "USB gadget $G not found (was initramfs gadget setup skipped?)"
    if [ -d "$G/configs/c.1" ]; then
        CFG="$G/configs/c.1"
    else
        CFG="$(find "$G/configs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1)"
    fi
    [ -n "$CFG" ] && [ -d "$CFG" ] || die "no configuration directory under $G/configs"
}

unbind_gadget() {
    bound="$(get_bound_udc 2>/dev/null || true)"
    TARGET_UDC="$bound"
    if [ -n "$bound" ]; then
        if ! printf '\n' > "$G/UDC" 2>/dev/null; then
            die "failed to unbind UDC $bound"
        fi
    fi
    if [ -z "$TARGET_UDC" ]; then
        TARGET_UDC="$(first_udc)"
    fi
    NEED_REBIND=1
}

bind_gadget() {
    [ -n "${TARGET_UDC:-}" ] || {
        log "no UDC found under $UDC_ROOT"
        return 1
    }
    if ! printf '%s\n' "$TARGET_UDC" > "$G/UDC" 2>/dev/null; then
        log "failed to bind UDC $TARGET_UDC"
        return 1
    fi
    NEED_REBIND=0
    return 0
}

on_exit() {
    rc=$?
    trap - 0 HUP INT TERM
    if [ "$NEED_REBIND" = 1 ] && [ -n "${TARGET_UDC:-}" ]; then
        if [ -z "$(get_bound_udc 2>/dev/null || true)" ]; then
            if ! printf '%s\n' "$TARGET_UDC" > "$G/UDC" 2>/dev/null; then
                log "WARNING: failed to rebind UDC $TARGET_UDC; reboot to restore USB"
            fi
        fi
    fi
    exit "$rc"
}
trap on_exit 0 HUP INT TERM

force_remove_dir() {
    dir="$1"
    [ -d "$dir" ] || return 0
    rmdir "$dir" 2>/dev/null && return 0
    # Mock directories contain ordinary attribute files; configfs default
    # groups (mass_storage lun.0) may also need the parent removal path.
    rm -rf "$dir" 2>/dev/null || true
    [ ! -d "$dir" ]
}

remove_function() {
    name="$1"
    rm -f "$CFG/$name" 2>/dev/null || true
    if [ -d "$G/functions/$name" ]; then
        if [ "$name" = "$MS_NAME" ] && [ -e "$G/functions/$name/lun.0/file" ]; then
            printf '\n' > "$G/functions/$name/lun.0/file" 2>/dev/null || true
        fi
        force_remove_dir "$G/functions/$name" || return 1
    fi
    return 0
}

wait_for_node() {
    node="$1"
    i=0
    while [ "$i" -lt 10 ]; do
        [ -e "$node" ] && return 0
        sleep 1
        i=$((i + 1))
    done
    return 1
}

write_hid_desc() {
    mode="$1"
    case "$mode" in
        keyboard)
            printf '1\n' > "$G/functions/$HID_NAME/protocol" || return 1
            printf '1\n' > "$G/functions/$HID_NAME/subclass" || return 1
            printf '8\n' > "$G/functions/$HID_NAME/report_length" || return 1
            # Standard USB HID boot keyboard report descriptor (63 bytes).
            printf '\005\001\011\006\241\001\005\007\031\340\051\347\025\000\045\001\165\001\225\010\201\002\225\001\165\010\201\001\225\006\165\010\025\000\045\145\005\007\031\000\051\145\201\000\005\010\031\001\051\005\225\005\165\001\221\002\225\001\165\003\221\001\300' \
                > "$G/functions/$HID_NAME/report_desc" || return 1
            ;;
        mouse)
            printf '2\n' > "$G/functions/$HID_NAME/protocol" || return 1
            printf '1\n' > "$G/functions/$HID_NAME/subclass" || return 1
            printf '4\n' > "$G/functions/$HID_NAME/report_length" || return 1
            # Standard USB HID boot mouse report descriptor (buttons + X/Y/wheel).
            printf '\005\001\011\002\241\001\011\001\241\000\005\011\031\001\051\003\025\000\045\001\225\003\165\001\201\002\225\001\165\005\201\001\005\001\011\060\011\061\025\201\045\177\165\010\225\002\201\006\011\070\025\201\045\177\165\010\225\001\201\006\300\300' \
                > "$G/functions/$HID_NAME/report_desc" || return 1
            ;;
        *)
            log "unsupported HID mode: $mode"
            return 1
            ;;
    esac
    return 0
}

cleanup_hid_partial() {
    rm -f "$CFG/$HID_NAME" 2>/dev/null || true
    [ -d "$G/functions/$HID_NAME" ] && rmdir "$G/functions/$HID_NAME" 2>/dev/null || true
}

add_hid() {
    mode="$1"
    require_gadget
    unbind_gadget

    if ! remove_function "$HID_NAME"; then
        die "failed to remove existing HID function"
    fi
    if ! mkdir "$G/functions/$HID_NAME" 2>/dev/null; then
        die "cannot create HID function; is CONFIG_USB_CONFIGFS_F_HID=y built in?"
    fi
    if ! write_hid_desc "$mode"; then
        cleanup_hid_partial
        die "failed to write HID descriptor"
    fi
    if ! ln -s "$G/functions/$HID_NAME" "$CFG/$HID_NAME" 2>/dev/null; then
        cleanup_hid_partial
        die "failed to link HID function into $CFG"
    fi
    if ! bind_gadget; then
        cleanup_hid_partial
        die "failed to rebind UDC with HID function"
    fi

    if wait_for_node "$HID_NODE"; then
        log "$mode HID attached; device node $HID_NODE is ready"
    else
        log "$mode HID attached; $HID_NODE did not appear within 10s"
    fi
    log "note: usb0 may have re-enumerated after UDC rebind"
}

remove_hid() {
    require_gadget
    if [ ! -L "$CFG/$HID_NAME" ] && [ ! -d "$G/functions/$HID_NAME" ]; then
        log "HID function is already off"
        return 0
    fi
    unbind_gadget
    if ! remove_function "$HID_NAME"; then
        die "failed to remove HID function"
    fi
    if ! bind_gadget; then
        die "failed to rebind UDC after removing HID function"
    fi
    log "HID function removed"
    log "note: usb0 may have re-enumerated after UDC rebind"
}

cleanup_ms_partial() {
    rm -f "$CFG/$MS_NAME" 2>/dev/null || true
    if [ -d "$G/functions/$MS_NAME" ]; then
        printf '\n' > "$G/functions/$MS_NAME/lun.0/file" 2>/dev/null || true
        force_remove_dir "$G/functions/$MS_NAME" || true
    fi
}

add_mass_storage() {
    backing="$1"
    mode="${2:-rw}"

    case "$mode" in
        ro|rw) ;;
        *) die "storage mode must be ro or rw (got: $mode)" ;;
    esac

    [ -e "$backing" ] || die "backing file/device does not exist: $backing"
    if [ ! -f "$backing" ] && [ ! -b "$backing" ]; then
        die "backing path must be a regular file or block device: $backing"
    fi
    if command -v readlink >/dev/null 2>&1; then
        resolved="$(readlink -f "$backing" 2>/dev/null || true)"
        [ -n "$resolved" ] && backing="$resolved"
    fi
    case "$backing" in
        /*) ;;
        *) die "backing path must be absolute: $backing" ;;
    esac

    require_gadget
    unbind_gadget

    if ! remove_function "$MS_NAME"; then
        die "failed to remove existing mass storage function"
    fi
    if ! mkdir "$G/functions/$MS_NAME" 2>/dev/null; then
        die "cannot create mass storage function; is CONFIG_USB_CONFIGFS_MASS_STORAGE=y built in?"
    fi
    # configfs creates lun.0 as a default group; create it only in mock/test
    # directories where the kernel is not providing that default group.
    if [ ! -d "$G/functions/$MS_NAME/lun.0" ]; then
        mkdir "$G/functions/$MS_NAME/lun.0" 2>/dev/null || true
    fi
    if [ ! -d "$G/functions/$MS_NAME/lun.0" ]; then
        cleanup_ms_partial
        die "mass storage lun.0 group is missing"
    fi

    if [ "$mode" = ro ]; then ro_value=1; else ro_value=0; fi
    if ! printf '0\n' > "$G/functions/$MS_NAME/stall" 2>/dev/null ||
       ! printf '1\n' > "$G/functions/$MS_NAME/lun.0/removable" 2>/dev/null ||
       ! printf '0\n' > "$G/functions/$MS_NAME/lun.0/cdrom" 2>/dev/null ||
       ! printf '%s\n' "$ro_value" > "$G/functions/$MS_NAME/lun.0/ro" 2>/dev/null ||
       ! printf '%s\n' "$backing" > "$G/functions/$MS_NAME/lun.0/file" 2>/dev/null; then
        cleanup_ms_partial
        die "failed to configure mass storage LUN"
    fi
    if ! ln -s "$G/functions/$MS_NAME" "$CFG/$MS_NAME" 2>/dev/null; then
        cleanup_ms_partial
        die "failed to link mass storage function into $CFG"
    fi
    if ! bind_gadget; then
        cleanup_ms_partial
        die "failed to rebind UDC with mass storage function"
    fi

    log "mass storage attached ($mode): $backing"
    log "note: usb0 may have re-enumerated after UDC rebind"
}

remove_mass_storage() {
    require_gadget
    if [ ! -L "$CFG/$MS_NAME" ] && [ ! -d "$G/functions/$MS_NAME" ]; then
        log "mass storage function is already off"
        return 0
    fi
    unbind_gadget
    if ! remove_function "$MS_NAME"; then
        die "failed to remove mass storage function"
    fi
    if ! bind_gadget; then
        die "failed to rebind UDC after removing mass storage function"
    fi
    log "mass storage function removed"
    log "note: usb0 may have re-enumerated after UDC rebind"
}

show_status() {
    ensure_configfs_mounted
    printf 'gadget: %s\n' "$G"
    if [ -d "$G" ]; then
        udc="$(get_bound_udc 2>/dev/null || true)"
        printf 'UDC: %s\n' "${udc:-<unbound>}"

        printf 'functions:'
        any=0
        for f in "$G"/functions/*; do
            [ -d "$f" ] || continue
            printf ' %s' "$(basename "$f")"
            any=1
        done
        [ "$any" = 1 ] && printf '\n' || printf ' (none)\n'

        if [ -d "$G/configs/c.1" ]; then
            status_cfg="$G/configs/c.1"
        else
            status_cfg="$(find "$G/configs" -mindepth 1 -maxdepth 1 -type d 2>/dev/null | head -n 1)"
        fi
        printf 'config links:'
        any=0
        if [ -n "$status_cfg" ] && [ -d "$status_cfg" ]; then
            for l in "$status_cfg"/*; do
                [ -L "$l" ] || continue
                printf ' %s -> %s' "$(basename "$l")" "$(readlink "$l" 2>/dev/null || echo '?')"
                any=1
            done
        fi
        [ "$any" = 1 ] && printf '\n' || printf ' (none)\n'
    else
        printf 'UDC: <gadget not initialized>\n'
    fi

    if [ -e "$HID_NODE" ]; then
        printf 'HID node: %s\n' "$HID_NODE"
    else
        printf 'HID node: %s (not present)\n' "$HID_NODE"
    fi
}

cmd="${1:-}"
case "$cmd" in
    status)
        show_status
        ;;
    hid)
        [ "$#" -ge 2 ] || { usage; exit 1; }
        case "$2" in
            keyboard|on)
                ensure_root
                add_hid keyboard
                ;;
            mouse)
                ensure_root
                add_hid mouse
                ;;
            off)
                ensure_root
                remove_hid
                ;;
            *)
                usage
                exit 1
                ;;
        esac
        ;;
    storage)
        [ "$#" -ge 2 ] || { usage; exit 1; }
        case "$2" in
            on)
                [ "$#" -ge 3 ] && [ "$#" -le 4 ] || { usage; exit 1; }
                ensure_root
                add_mass_storage "$3" "${4:-rw}"
                ;;
            off)
                [ "$#" -eq 2 ] || { usage; exit 1; }
                ensure_root
                remove_mass_storage
                ;;
            *)
                usage
                exit 1
                ;;
        esac
        ;;
    help|-h|--help)
        usage
        ;;
    *)
        usage
        exit 1
        ;;
esac
