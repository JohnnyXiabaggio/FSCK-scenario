#!/bin/bash
# validate_integration.sh — Pre-flight check for on-demand FSCK integration
#
# Run this on the target device after flashing to verify the integration
# is complete before handing off to QA for full test coverage.
#
# Usage: adb shell /vendor/bin/validate_integration.sh
# Exit: 0 = all checks passed, 1 = one or more checks failed

set -uo pipefail

PASS=0
FAIL=1
TOTAL_PASS=0
TOTAL_FAIL=0
RED='\033[0;31m'
GRN='\033[0;32m'
YLW='\033[1;33m'
NC='\033[0m'

check() {
    local desc="$1"
    local result="$2"   # PASS or FAIL
    if [[ "$result" == "PASS" ]]; then
        echo -e "  ${GRN}[PASS]${NC} ${desc}"
        ((TOTAL_PASS++)) || true
    else
        echo -e "  ${RED}[FAIL]${NC} ${desc}"
        ((TOTAL_FAIL++)) || true
    fi
}

warn() {
    echo -e "  ${YLW}[WARN]${NC} $1"
}

section() {
    echo ""
    echo "── $1 ──────────────────────────────────────────────────────────"
}

# ── Section 1: Script presence and permissions ────────────────────────────────

section "Scripts"

for bin in smart_mount fsck_repair usb_hotplug_handler; do
    path="/vendor/bin/${bin}"
    if [[ -f "$path" && -x "$path" ]]; then
        check "${bin} present and executable" "PASS"
    else
        check "${bin} present and executable (missing: ${path})" "FAIL"
    fi
done

# ── Section 2: Init RC ────────────────────────────────────────────────────────

section "Init RC"

RC_FILE="/vendor/etc/init/init.fsck_on_demand.rc"
if [[ -f "$RC_FILE" ]]; then
    check "init.fsck_on_demand.rc present" "PASS"
else
    check "init.fsck_on_demand.rc present (missing: ${RC_FILE})" "FAIL"
fi

# Verify smart_mount_trigger service is registered
if getprop init.svc.smart_mount_trigger &>/dev/null; then
    check "smart_mount_trigger service registered in init" "PASS"
else
    warn "smart_mount_trigger not yet visible (may start on-demand only — OK if not triggered)"
fi

# ── Section 3: fstab sanity ───────────────────────────────────────────────────

section "fstab — no forced check"

FSTAB_FILES=$(find /vendor/etc /odm/etc /system/etc -name "fstab.*" 2>/dev/null)

FOUND_CHECK=0
for f in $FSTAB_FILES; do
    if grep -qE "^[^#].*\bcheck\b" "$f" 2>/dev/null; then
        check "fstab ${f}: 'check' flag still present (must be removed)" "FAIL"
        FOUND_CHECK=1
    fi
done

if [[ $FOUND_CHECK -eq 0 ]]; then
    check "No 'check' flag found in any fstab (correct)" "PASS"
fi

FOUND_REMOUNT_RO=0
for f in $FSTAB_FILES; do
    if grep -qE "^[^#].*(ext4).*errors=remount-ro" "$f" 2>/dev/null; then
        FOUND_REMOUNT_RO=1
        check "fstab ${f}: errors=remount-ro present for ext4" "PASS"
    fi
done

if [[ $FOUND_REMOUNT_RO -eq 0 ]]; then
    check "errors=remount-ro found for ext4 partitions" "FAIL"
fi

# ── Section 4: udev rules ─────────────────────────────────────────────────────

section "udev rules"

UDEV_RULE="/vendor/etc/udev/rules.d/99-usb-storage.rules"
if [[ -f "$UDEV_RULE" ]]; then
    check "99-usb-storage.rules present" "PASS"
else
    check "99-usb-storage.rules present (missing: ${UDEV_RULE})" "FAIL"
fi

# ── Section 5: vold check_fs property ────────────────────────────────────────

section "vold configuration"

VOLD_CHECK=$(getprop ro.vold.check_fs 2>/dev/null || echo "not_set")
if [[ "$VOLD_CHECK" == "0" ]]; then
    check "ro.vold.check_fs=0 (vold forced fsck disabled)" "PASS"
elif [[ "$VOLD_CHECK" == "not_set" ]]; then
    warn "ro.vold.check_fs not set — verify vold source does not call fsck unconditionally"
else
    check "ro.vold.check_fs=${VOLD_CHECK} (should be 0 to disable vold fsck)" "FAIL"
fi

# ── Section 6: Required binaries available ────────────────────────────────────

section "Required binaries"

for bin in mount umount blkid timeout flock; do
    if command -v "$bin" &>/dev/null; then
        check "${bin} available" "PASS"
    else
        check "${bin} available (MISSING — check busybox or toolbox)" "FAIL"
    fi
done

for fsck_bin in fsck.ext4 fsck.vfat; do
    if command -v "$fsck_bin" &>/dev/null; then
        check "${fsck_bin} available" "PASS"
    else
        warn "${fsck_bin} not found — repair for that FS type will fail gracefully"
    fi
done

# ── Section 7: Log directories writable ───────────────────────────────────────

section "Log directories"

for logdir in /var/log /run/smart_mount_locks; do
    if mkdir -p "$logdir" 2>/dev/null && touch "${logdir}/.write_test" 2>/dev/null; then
        rm -f "${logdir}/.write_test"
        check "${logdir} writable" "PASS"
    else
        check "${logdir} writable (FAILED — check tmpfs mounts or permissions)" "FAIL"
    fi
done

# ── Section 8: SELinux ────────────────────────────────────────────────────────

section "SELinux"

SELINUX_MODE=$(getenforce 2>/dev/null || echo "unknown")
echo "  SELinux mode: ${SELINUX_MODE}"

if [[ "$SELINUX_MODE" == "Enforcing" ]]; then
    # Check that smart_mount binary has the right label
    LABEL=$(ls -Z /vendor/bin/smart_mount 2>/dev/null | awk '{print $1}')
    if echo "$LABEL" | grep -q "smart_mount_exec"; then
        check "smart_mount has SELinux label smart_mount_exec" "PASS"
    else
        check "smart_mount SELinux label (got: ${LABEL}, want: smart_mount_exec)" "FAIL"
    fi
fi

# ── Summary ───────────────────────────────────────────────────────────────────

echo ""
echo "════════════════════════════════════════════════════════════════"
echo -e "  Result: ${GRN}${TOTAL_PASS} passed${NC}  ${RED}${TOTAL_FAIL} failed${NC}"
echo "════════════════════════════════════════════════════════════════"

if [[ $TOTAL_FAIL -gt 0 ]]; then
    echo "  Fix the FAIL items above before handing to QA."
    exit 1
else
    echo "  All checks passed. Ready for QA test coverage."
    exit 0
fi
