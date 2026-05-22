#!/bin/bash
# usb_hotplug_handler.sh — USB storage device hotplug event handler
#
# Invoked by udev rules on USB block device add/remove events.
# Implements the same try-mount-first, FSCK-on-failure flow for USB drives.
#
# Environment variables injected by udev:
#   ACTION        add | remove | change
#   DEVNAME       /dev/sdX or /dev/block/sdX
#   ID_FS_TYPE    filesystem type hint from udev (may be empty)
#
# Can also be called directly:
#   usb_hotplug_handler.sh add /dev/sda1
#   usb_hotplug_handler.sh remove /dev/sda1

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SMART_MOUNT="${SCRIPT_DIR}/smart_mount.sh"
LOG_TAG="usb_hotplug"
USB_MOUNT_BASE="/mnt/usb"
LOCK_DIR="/run/smart_mount_locks"

log_info()  { echo "[INFO]  $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a /var/log/usb_hotplug.log; }
log_warn()  { echo "[WARN]  $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a /var/log/usb_hotplug.log >&2; }
log_error() { echo "[ERROR] $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a /var/log/usb_hotplug.log >&2; }

# ── argument / env normalization ──────────────────────────────────────────────

if [[ $# -ge 1 ]]; then
    ACTION="$1"
    DEVNAME="${2:-${DEVNAME:-}}"
else
    ACTION="${ACTION:-}"
    DEVNAME="${DEVNAME:-}"
fi

if [[ -z "$ACTION" || -z "$DEVNAME" ]]; then
    log_error "ACTION and DEVNAME must be set (via udev env or arguments)"
    exit 1
fi

FSTYPE="${ID_FS_TYPE:-auto}"

# ── per-device lock to avoid concurrent handling of same device ───────────────

mkdir -p "$LOCK_DIR"
LOCK_FILE="${LOCK_DIR}/$(echo "$DEVNAME" | tr '/' '_').lock"

acquire_lock() {
    local lockfd
    exec {lockfd}>"$LOCK_FILE"
    flock -x -w 10 "$lockfd" || { log_warn "Could not acquire lock for ${DEVNAME}"; exit 0; }
    echo $lockfd
}

# ── mount point derivation ────────────────────────────────────────────────────

derive_mountpoint() {
    local dev="$1"
    # e.g. /dev/sda1 → /mnt/usb/sda1
    local basename
    basename=$(basename "$dev")
    echo "${USB_MOUNT_BASE}/${basename}"
}

# ── handlers ──────────────────────────────────────────────────────────────────

handle_add() {
    local dev="$1"
    local fstype="$2"
    local mountpoint
    mountpoint=$(derive_mountpoint "$dev")

    log_info "USB device added: ${dev} (fstype hint: ${fstype})"

    # Guard: skip if already mounted
    if mount | grep -q "^${dev} on "; then
        log_info "Device already mounted: ${dev}"
        return 0
    fi

    mkdir -p "$mountpoint"

    # Delegate to smart_mount — handles direct mount, FSCK, retry
    if "$SMART_MOUNT" "$dev" "$mountpoint" "$fstype"; then
        log_info "USB device mounted successfully: ${dev} → ${mountpoint}"
        # Notify upper layer (e.g. Android MediaStore scan, system broadcast)
        notify_mount_success "$dev" "$mountpoint"
    else
        log_error "Failed to mount USB device: ${dev} — skipping"
        # Notify upper layer of failure so UI can inform user
        notify_mount_failure "$dev"
        rmdir "$mountpoint" 2>/dev/null || true
    fi
}

handle_remove() {
    local dev="$1"
    local mountpoint
    mountpoint=$(derive_mountpoint "$dev")

    log_info "USB device removed: ${dev}"

    if mount | grep -q " on ${mountpoint} "; then
        log_info "Unmounting: ${mountpoint}"
        # -l: lazy umount so processes with open files don't block removal
        umount -l "$mountpoint" 2>/dev/null || log_warn "umount returned non-zero for ${mountpoint}"
    fi

    rmdir "$mountpoint" 2>/dev/null || true
    notify_device_removed "$dev" "$mountpoint"
}

# ── notification stubs (integrate with platform IPC / Android broadcast) ──────

notify_mount_success() {
    local dev="$1" mp="$2"
    # On Android: am broadcast -a android.intent.action.MEDIA_MOUNTED --es path "$mp"
    # On generic Linux: write to a named pipe / D-Bus signal / socket
    log_info "NOTIFY: mount success dev=${dev} mountpoint=${mp}"
}

notify_mount_failure() {
    local dev="$1"
    log_warn "NOTIFY: mount failure dev=${dev}"
}

notify_device_removed() {
    local dev="$1" mp="$2"
    log_info "NOTIFY: device removed dev=${dev} mountpoint=${mp}"
}

# ── main ──────────────────────────────────────────────────────────────────────

LOCKFD=$(acquire_lock)

case "$ACTION" in
    add|change)
        handle_add "$DEVNAME" "$FSTYPE"
        ;;
    remove)
        handle_remove "$DEVNAME"
        ;;
    *)
        log_warn "Unhandled action: ${ACTION}"
        ;;
esac

flock -u "$LOCKFD"
