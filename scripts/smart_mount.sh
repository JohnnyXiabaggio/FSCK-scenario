#!/bin/bash
# smart_mount.sh — On-demand FSCK mount wrapper
#
# Flow:
#   1. Attempt direct mount (no FSCK)
#   2. On failure → run fsck_repair.sh
#   3. On repair success → retry mount
#   4. On repair failure → log and exit (never hang)
#
# Usage: smart_mount.sh <device> <mountpoint> [fstype] [options]
#
# Exit codes:
#   0  mount succeeded (direct or after repair)
#   1  mount failed after repair, or repair failed (non-fatal, caller must handle)
#   2  usage error

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FSCK_REPAIR="${SCRIPT_DIR}/fsck_repair.sh"
LOG_TAG="smart_mount"

# ── helpers ──────────────────────────────────────────────────────────────────

log_info()  { echo "[INFO]  $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a /var/log/smart_mount.log; }
log_warn()  { echo "[WARN]  $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a /var/log/smart_mount.log >&2; }
log_error() { echo "[ERROR] $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a /var/log/smart_mount.log >&2; }

usage() {
    echo "Usage: $0 <device> <mountpoint> [fstype] [options]"
    echo "  device      block device path, e.g. /dev/sda1 or /dev/block/sda1"
    echo "  mountpoint  target directory"
    echo "  fstype      filesystem type: ext4 | vfat | exfat | ntfs (default: auto)"
    echo "  options     comma-separated mount options (default: defaults)"
    exit 2
}

# ── argument parsing ──────────────────────────────────────────────────────────

[[ $# -lt 2 ]] && usage

DEVICE="$1"
MOUNTPOINT="$2"
FSTYPE="${3:-auto}"
OPTIONS="${4:-defaults}"

# For ext4: append errors=remount-ro so kernel auto-demotes to read-only
# on in-use corruption (Step 3 of the design — kernel-native protection).
if [[ "$FSTYPE" == "ext4" || "$FSTYPE" == "auto" ]]; then
    if [[ "$OPTIONS" != *errors=* ]]; then
        OPTIONS="${OPTIONS},errors=remount-ro"
    fi
fi

# ── pre-flight ────────────────────────────────────────────────────────────────

if [[ ! -b "$DEVICE" ]]; then
    log_error "Device not found or not a block device: ${DEVICE}"
    exit 1
fi

if [[ ! -d "$MOUNTPOINT" ]]; then
    log_info "Creating mountpoint: ${MOUNTPOINT}"
    mkdir -p "$MOUNTPOINT"
fi

# ── Step 1: attempt direct mount ──────────────────────────────────────────────

log_info "Attempting direct mount: ${DEVICE} → ${MOUNTPOINT} (${FSTYPE}, ${OPTIONS})"

if mount -t "$FSTYPE" -o "$OPTIONS" "$DEVICE" "$MOUNTPOINT" 2>/tmp/smart_mount_err; then
    log_info "Direct mount succeeded: ${DEVICE}"
    exit 0
fi

MOUNT_ERR=$(cat /tmp/smart_mount_err)
log_warn "Direct mount failed: ${MOUNT_ERR}"

# ── Step 2: trigger on-demand FSCK repair ────────────────────────────────────

log_info "Triggering on-demand FSCK repair for: ${DEVICE}"

if [[ ! -x "$FSCK_REPAIR" ]]; then
    log_error "fsck_repair.sh not found or not executable: ${FSCK_REPAIR}"
    exit 1
fi

if "$FSCK_REPAIR" "$DEVICE" "$FSTYPE"; then
    log_info "FSCK repair succeeded for: ${DEVICE}"
else
    REPAIR_RC=$?
    log_error "FSCK repair failed (rc=${REPAIR_RC}) for: ${DEVICE} — giving up mount"
    exit 1
fi

# ── Step 3: retry mount after repair ─────────────────────────────────────────

log_info "Retrying mount after repair: ${DEVICE} → ${MOUNTPOINT}"

if mount -t "$FSTYPE" -o "$OPTIONS" "$DEVICE" "$MOUNTPOINT" 2>/tmp/smart_mount_err; then
    log_info "Mount after repair succeeded: ${DEVICE}"
    exit 0
fi

MOUNT_ERR=$(cat /tmp/smart_mount_err)
log_error "Mount after repair still failed: ${MOUNT_ERR} — partition severely damaged"
exit 1
