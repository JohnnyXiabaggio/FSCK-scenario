#!/bin/bash
# fsck_repair.sh — Filesystem repair with timeout guard
#
# Called only when smart_mount.sh detects a mount failure.
# Detects filesystem type, selects the right fsck tool, and runs with
# a hard timeout to prevent indefinite blocking on severely corrupt media.
#
# Usage: fsck_repair.sh <device> [fstype]
#
# Exit codes:
#   0  repair completed (or no errors found)
#   1  repair failed / fsck tool unavailable / timeout

set -euo pipefail

LOG_TAG="fsck_repair"
FSCK_TIMEOUT_SEC=120          # hard cap: 2 minutes max for any fsck run
FSCK_LOGFILE="/var/log/fsck_repair.log"

# ── helpers ───────────────────────────────────────────────────────────────────

log_info()  { echo "[INFO]  $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a "${FSCK_LOGFILE}"; }
log_warn()  { echo "[WARN]  $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a "${FSCK_LOGFILE}" >&2; }
log_error() { echo "[ERROR] $(date '+%Y-%m-%d %T') ${LOG_TAG}: $*" | tee -a "${FSCK_LOGFILE}" >&2; }

usage() {
    echo "Usage: $0 <device> [fstype]"
    exit 1
}

# ── argument parsing ──────────────────────────────────────────────────────────

[[ $# -lt 1 ]] && usage
DEVICE="$1"
HINT_FSTYPE="${2:-}"

if [[ ! -b "$DEVICE" ]]; then
    log_error "Device not found: ${DEVICE}"
    exit 1
fi

# ── detect filesystem type ────────────────────────────────────────────────────

detect_fstype() {
    local dev="$1"
    # blkid is the most reliable detector on Android/embedded Linux
    local detected
    detected=$(blkid -o value -s TYPE "$dev" 2>/dev/null || true)
    echo "$detected"
}

FSTYPE="${HINT_FSTYPE}"
if [[ -z "$FSTYPE" || "$FSTYPE" == "auto" ]]; then
    FSTYPE=$(detect_fstype "$DEVICE")
fi

if [[ -z "$FSTYPE" ]]; then
    log_error "Cannot detect filesystem type for: ${DEVICE}"
    exit 1
fi

log_info "Starting FSCK repair: device=${DEVICE} fstype=${FSTYPE}"

# ── select fsck tool and build command ───────────────────────────────────────

# fsck exit-code semantics (POSIX standard):
#   0  no errors
#   1  errors corrected
#   2  reboot recommended (treat as success here — mount will validate)
#   4  errors left uncorrected
#   8  operational error
#  16  usage error
# 128+  shared-library error
#
# We treat 0/1/2 as "repair succeeded enough to retry mount".

build_fsck_cmd() {
    local dev="$1"
    local fstype="$2"
    case "$fstype" in
        ext2|ext3|ext4)
            # -y: auto-yes to all repair prompts
            # -f: force even if marked clean (already unmounted = dirty after failed mount)
            # -p: automatic repair (preen mode, no interactive prompts)
            echo "fsck.ext4 -y -f ${dev}"
            ;;
        vfat|fat|fat32|msdos)
            # -a: auto-fix
            # -w: write changes immediately
            echo "fsck.vfat -a -w ${dev}"
            ;;
        exfat)
            # exfatfsck: -r for repair
            if command -v exfatfsck &>/dev/null; then
                echo "exfatfsck -r ${dev}"
            elif command -v fsck.exfat &>/dev/null; then
                echo "fsck.exfat -r ${dev}"
            else
                echo ""
            fi
            ;;
        ntfs|ntfs-3g)
            # ntfsfix for basic repair; full ntfsprogs not always available
            echo "ntfsfix -d ${dev}"
            ;;
        f2fs)
            echo "fsck.f2fs -a ${dev}"
            ;;
        *)
            echo ""
            ;;
    esac
}

FSCK_CMD=$(build_fsck_cmd "$DEVICE" "$FSTYPE")

if [[ -z "$FSCK_CMD" ]]; then
    log_error "No fsck tool available for filesystem type: ${FSTYPE}"
    exit 1
fi

# Verify the fsck binary exists before launching
FSCK_BIN="${FSCK_CMD%% *}"
if ! command -v "$FSCK_BIN" &>/dev/null; then
    log_error "fsck binary not found: ${FSCK_BIN}"
    exit 1
fi

# ── run fsck with hard timeout ────────────────────────────────────────────────

log_info "Running: ${FSCK_CMD} (timeout=${FSCK_TIMEOUT_SEC}s)"

FSCK_RC=0
timeout "${FSCK_TIMEOUT_SEC}" bash -c "${FSCK_CMD}" 2>&1 | tee -a "${FSCK_LOGFILE}" || FSCK_RC=$?

# timeout exits with 124 when the process is killed
if [[ $FSCK_RC -eq 124 ]]; then
    log_error "FSCK timed out after ${FSCK_TIMEOUT_SEC}s — partition may be severely corrupt"
    exit 1
fi

log_info "FSCK exited with code: ${FSCK_RC}"

# Evaluate result per POSIX fsck exit-code semantics
case $FSCK_RC in
    0)
        log_info "FSCK: no errors found on ${DEVICE}"
        exit 0
        ;;
    1)
        log_info "FSCK: errors corrected on ${DEVICE}"
        exit 0
        ;;
    2)
        log_warn "FSCK: system reboot recommended, treating as repaired for ${DEVICE}"
        exit 0
        ;;
    *)
        log_error "FSCK: unrecoverable errors on ${DEVICE} (rc=${FSCK_RC})"
        exit 1
        ;;
esac
