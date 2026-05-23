# On-Demand FSCK — Implementation Guide for Engineers

Target platform: Android Automotive (A7870 or equivalent)  
Target audience: BSP / Bottom-Software Engineer  
Estimated integration time: 1–2 days development, 1 day testing

---

## 1. Overview of Changes

This guide replaces the legacy "forced FSCK on every mount" with a
"try-mount-first, repair-on-failure" mechanism. You will touch exactly
five areas of the source tree:

| Area | What changes |
|---|---|
| `fstab.<board>` | Remove `check` flag; add `errors=remount-ro`, `recoverable` |
| `init.<board>.rc` | Import new RC; remove any legacy `e2fsck` exec calls |
| Vendor scripts | Add three shell scripts to `/vendor/bin/` |
| udev rules | Add `99-usb-storage.rules` to `/vendor/etc/udev/rules.d/` |
| SELinux policy | Add domain for `smart_mount_trigger` service |

No framework-layer changes are required.

---

## 2. Source Tree Placement

Map each file in this repo to its location in your Android source tree:

```
THIS REPO FILE                          → ANDROID SOURCE DESTINATION
─────────────────────────────────────────────────────────────────────
scripts/smart_mount.sh                  → vendor/<oem>/<board>/bin/smart_mount.sh
scripts/fsck_repair.sh                  → vendor/<oem>/<board>/bin/fsck_repair.sh
scripts/usb_hotplug_handler.sh          → vendor/<oem>/<board>/bin/usb_hotplug_handler.sh
init/init.fsck_on_demand.rc             → vendor/<oem>/<board>/init/init.fsck_on_demand.rc
init/99-usb-storage.rules               → vendor/<oem>/<board>/etc/udev/rules.d/99-usb-storage.rules
init/fstab.example                      → reference only (edit your existing fstab.<board>)
android/Android.mk                      → vendor/<oem>/<board>/fsck_on_demand/Android.mk
```

---

## 3. Step-by-Step Implementation

---

### Step 3.1 — Copy Scripts into Vendor Tree

```bash
# From your Android repo root
BOARD_PATH=vendor/<oem>/<board>

mkdir -p ${BOARD_PATH}/bin
mkdir -p ${BOARD_PATH}/init
mkdir -p ${BOARD_PATH}/etc/udev/rules.d
mkdir -p ${BOARD_PATH}/fsck_on_demand

cp <this_repo>/scripts/smart_mount.sh           ${BOARD_PATH}/bin/
cp <this_repo>/scripts/fsck_repair.sh           ${BOARD_PATH}/bin/
cp <this_repo>/scripts/usb_hotplug_handler.sh   ${BOARD_PATH}/bin/
cp <this_repo>/init/init.fsck_on_demand.rc      ${BOARD_PATH}/init/
cp <this_repo>/init/99-usb-storage.rules        ${BOARD_PATH}/etc/udev/rules.d/
cp <this_repo>/android/Android.mk               ${BOARD_PATH}/fsck_on_demand/

chmod +x ${BOARD_PATH}/bin/smart_mount.sh
chmod +x ${BOARD_PATH}/bin/fsck_repair.sh
chmod +x ${BOARD_PATH}/bin/usb_hotplug_handler.sh
```

---

### Step 3.2 — Edit fstab.\<board\>

**Location:** `device/<oem>/<board>/fstab.<board>`  
(or `vendor/<oem>/<board>/etc/fstab.<board>` depending on your layout)

#### 3.2.1 Remove `check` from fs_mgr_flags

Find every line that has `check` in the last column and remove it.

```
BEFORE:
/dev/block/by-name/userdata  /data  ext4  noatime,nosuid,nodev  wait,check,formattable,latemount

AFTER:
/dev/block/by-name/userdata  /data  ext4  noatime,nosuid,nodev,errors=remount-ro  wait,recoverable,formattable,latemount
```

**Rule:** For every data/cache/USB-related partition:
- Remove `check` from column 5 (fs_mgr_flags)
- Add `errors=remount-ro` to column 4 (mount options) — ext4 only
- Add `recoverable` to column 5 so a mount failure does not halt boot

**Do NOT touch system/vendor/product partitions** — they are read-only (ro),
FSCK on them is irrelevant and already a no-op.

#### 3.2.2 Complete fstab diff example

```diff
-/dev/block/by-name/userdata  /data   ext4  noatime,nosuid,nodev,noauto_da_alloc         wait,check,formattable,latemount
+/dev/block/by-name/userdata  /data   ext4  noatime,nosuid,nodev,noauto_da_alloc,errors=remount-ro  wait,recoverable,formattable,latemount

-/dev/block/by-name/cache     /cache  ext4  noatime,nosuid,nodev                         wait,check,formattable
+/dev/block/by-name/cache     /cache  ext4  noatime,nosuid,nodev,errors=remount-ro        wait,recoverable,formattable
```

---

### Step 3.3 — Edit init.\<board\>.rc

**Location:** `device/<oem>/<board>/init.<board>.rc`

#### 3.3.1 Import the new RC file

Add this line near the top of `init.<board>.rc`, after existing imports:

```
import /vendor/etc/init/init.fsck_on_demand.rc
```

#### 3.3.2 Remove legacy forced-FSCK exec lines

Search for and remove any lines like these (they force fsck unconditionally):

```bash
# Search in your init rc files:
grep -rn "e2fsck\|fsck\|check_fs" device/<oem>/<board>/

# Common patterns to DELETE:
exec /system/bin/e2fsck -p /dev/block/by-name/userdata
exec /system/bin/e2fsck -y /dev/block/by-name/cache
service fsck_service /system/bin/e2fsck -p ...
```

**Delete those exec/service blocks entirely.** The new on-demand mechanism
in `init.fsck_on_demand.rc` replaces them.

#### 3.3.3 Verify: no remaining forced fsck calls

```bash
grep -rn "e2fsck\|fsck\.ext4\|check_fs" \
    device/<oem>/<board>/ \
    vendor/<oem>/<board>/init/
# Expected result: zero hits (or only hits inside smart_mount/fsck_repair scripts)
```

---

### Step 3.4 — Add Build Rules

**Option A: Android.mk (recommended for quick integration)**

Add to your board's `Android.mk` or create a new one:

```makefile
# In vendor/<oem>/<board>/fsck_on_demand/Android.mk

LOCAL_PATH := $(call my-dir)

include $(CLEAR_VARS)
LOCAL_MODULE       := smart_mount
LOCAL_MODULE_CLASS := EXECUTABLES
LOCAL_SRC_FILES    := ../bin/smart_mount.sh
LOCAL_MODULE_PATH  := $(TARGET_OUT_VENDOR)/bin
include $(BUILD_PREBUILT)

include $(CLEAR_VARS)
LOCAL_MODULE       := fsck_repair
LOCAL_MODULE_CLASS := EXECUTABLES
LOCAL_SRC_FILES    := ../bin/fsck_repair.sh
LOCAL_MODULE_PATH  := $(TARGET_OUT_VENDOR)/bin
include $(BUILD_PREBUILT)

include $(CLEAR_VARS)
LOCAL_MODULE       := usb_hotplug_handler
LOCAL_MODULE_CLASS := EXECUTABLES
LOCAL_SRC_FILES    := ../bin/usb_hotplug_handler.sh
LOCAL_MODULE_PATH  := $(TARGET_OUT_VENDOR)/bin
include $(BUILD_PREBUILT)

include $(CLEAR_VARS)
LOCAL_MODULE       := init.fsck_on_demand.rc
LOCAL_MODULE_CLASS := ETC
LOCAL_SRC_FILES    := ../init/init.fsck_on_demand.rc
LOCAL_MODULE_PATH  := $(TARGET_OUT_VENDOR)/etc/init
include $(BUILD_PREBUILT)

include $(CLEAR_VARS)
LOCAL_MODULE       := 99-usb-storage.rules
LOCAL_MODULE_CLASS := ETC
LOCAL_SRC_FILES    := ../etc/udev/rules.d/99-usb-storage.rules
LOCAL_MODULE_PATH  := $(TARGET_OUT_VENDOR)/etc/udev/rules.d
include $(BUILD_PREBUILT)
```

Then include the subdirectory from your board `Android.mk`:

```makefile
# In vendor/<oem>/<board>/Android.mk
include $(call all-makefiles-under, $(LOCAL_PATH))
```

**Option B: Android.bp (Soong, if your project uses it)**

```python
# vendor/<oem>/<board>/fsck_on_demand/Android.bp

prebuilt_etc {
    name: "smart_mount",
    src: "../bin/smart_mount.sh",
    vendor: true,
    sub_dir: "../bin",
    filename_from_src: true,
}

prebuilt_etc {
    name: "fsck_repair",
    src: "../bin/fsck_repair.sh",
    vendor: true,
    sub_dir: "../bin",
    filename_from_src: true,
}

prebuilt_etc {
    name: "usb_hotplug_handler",
    src: "../bin/usb_hotplug_handler.sh",
    vendor: true,
    sub_dir: "../bin",
    filename_from_src: true,
}

prebuilt_etc {
    name: "init.fsck_on_demand.rc",
    src: "../init/init.fsck_on_demand.rc",
    vendor: true,
    sub_dir: "init",
}

prebuilt_etc {
    name: "99-usb-storage.rules",
    src: "../etc/udev/rules.d/99-usb-storage.rules",
    vendor: true,
    sub_dir: "udev/rules.d",
}
```

---

### Step 3.5 — SELinux Policy

If your device runs with SELinux enforcing (standard for Android automotive),
add a minimal policy for the new services.

**File:** `device/<oem>/<board>/sepolicy/vendor/smart_mount.te`

```
# smart_mount.te — SELinux type enforcement for on-demand FSCK services

# Declare the domain type
type smart_mount, domain;
type smart_mount_exec, exec_type, vendor_file_type, file_type;

# Allow init to transition into this domain
init_daemon_domain(smart_mount)

# Allow smart_mount to exec fsck tools
allow smart_mount vendor_file:file { read execute };
allow smart_mount block_device:blk_file { read write ioctl };
allow smart_mount self:capability { sys_admin dac_override };

# Allow logging to /var/log (or logd on Android)
allow smart_mount log_device:chr_file { read write };

# Allow mounting/unmounting block devices
allow smart_mount self:capability { sys_admin };
allow smart_mount labeledfs:filesystem { mount unmount };
```

**File:** `device/<oem>/<board>/sepolicy/vendor/file_contexts`

```
# Append these lines:
/vendor/bin/smart_mount           u:object_r:smart_mount_exec:s0
/vendor/bin/fsck_repair           u:object_r:smart_mount_exec:s0
/vendor/bin/usb_hotplug_handler   u:object_r:smart_mount_exec:s0
```

**File:** `device/<oem>/<board>/sepolicy/vendor/service_contexts` (if needed)

```
smart_mount_trigger   u:object_r:smart_mount_service:s0
```

> **Note for first integration:** If you want to validate behavior before
> writing full SELinux policy, temporarily set the domain to `permissive`
> and collect denials with `adb shell dmesg | grep avc`, then convert them
> to allow rules. Never ship a permissive domain to production.

---

### Step 3.6 — Verify vold Does Not Conflict (Android only)

On Android, `vold` (Volume Daemon) handles USB mass storage. If your platform
uses vold for USB, ensure it does NOT run its own fsck on mount.

**Check:** `system/vold/VolumeBase.cpp` or `system/vold/PublicVolume.cpp`

```bash
grep -n "fsck\|e2fsck\|doFsck" system/vold/*.cpp system/vold/*.h
```

If vold calls `doFsck()` unconditionally, you have two options:

**Option A (minimal change):** Patch vold to skip fsck and call
`smart_mount.sh` as an external helper on mount failure:

```cpp
// In system/vold/PublicVolume.cpp, doMount():

// BEFORE (legacy):
// status_t res = doFsck(mDevice, "vfat");

// AFTER (on-demand):
status_t res = doMount(mDevice, mPath, /* readOnly */ false,
                       /* remount */ false, /* noExec */ false);
if (res != OK) {
    // Trigger external repair script, then retry
    std::string cmd = "/vendor/bin/smart_mount.sh " + mDevice +
                      " " + mPath + " auto";
    res = ForkExecvp(cmd) == 0 ? OK : -EIO;
}
```

**Option B (if vold fsck is controlled by property):** Many Android versions
respect the property `ro.vold.check_fs`. Set it to `0` in your board's
`device.mk`:

```makefile
# device/<oem>/<board>/device.mk
PRODUCT_PROPERTY_OVERRIDES += \
    ro.vold.check_fs=0
```

Then confirm with:

```bash
adb shell getprop ro.vold.check_fs
# Expected: 0
```

---

## 4. Build and Flash

```bash
# From Android repo root
source build/envsetup.sh
lunch <your_target>

# Build only vendor partition (faster iteration)
make vendorimage -j$(nproc)

# Flash vendor partition only (no full flash needed)
adb reboot bootloader
fastboot flash vendor out/target/product/<board>/vendor.img
fastboot reboot
```

---

## 5. Verification Procedure

### 5.1 Normal Case — Fast Mount (No FSCK)

```bash
# Insert a healthy USB drive, measure recognition time
adb shell 'time ls /mnt/usb/'

# Check that FSCK was NOT triggered
adb shell 'cat /var/log/smart_mount.log | grep -c "FSCK"'
# Expected: 0

# Check mount succeeded directly
adb shell 'cat /var/log/smart_mount.log | grep "Direct mount succeeded"'
# Expected: 1 line per mount
```

### 5.2 Corruption Case — FSCK Triggered on Failure

Simulate a corrupt filesystem:

```bash
# On host: create a corrupt vfat image on a USB drive
# WARNING: replace /dev/sdX with your actual USB device
sudo umount /dev/sdX1
sudo mkfs.vfat /dev/sdX1
# Corrupt the FAT header deliberately
sudo dd if=/dev/urandom of=/dev/sdX1 bs=512 count=1 seek=0 conv=notrunc

# Insert the drive, watch logs
adb shell 'tail -f /var/log/smart_mount.log'
# Expected sequence in log:
#   Direct mount failed
#   Triggering on-demand FSCK repair
#   FSCK repair succeeded  (or FSCK repair failed for severely corrupt)
#   Mount after repair succeeded  (if repair worked)
```

### 5.3 Timeout Case — Severely Corrupt, FSCK Hangs

```bash
# Check that system recovered within ~120 seconds
adb shell 'grep "timed out" /var/log/fsck_repair.log'
# Expected: 1 line, system still responsive after

# Verify the system did NOT hang
adb shell 'uptime'   # Must respond immediately
```

### 5.4 In-Use Corruption — errors=remount-ro

```bash
# After mounting a partition, force-corrupt it while mounted
adb shell 'mount | grep userdata'
# Write to the device directly to corrupt metadata (lab environment only)
# The kernel should auto-remount read-only, check dmesg:
adb shell 'dmesg | grep "remounting filesystem read-only"'
# Expected: EXT4-fs error message followed by remount-ro
```

### 5.5 Boot Speed Regression Test

```bash
# Capture boot time before and after
# Use bootchart or measure time between power-on and BOOT_COMPLETED
adb shell 'adb logcat -b events | grep boot_progress'

# Key metric: time from kernel start to BOOT_COMPLETED
# Expected: equal or faster than old project (no FSCK delay on clean boot)
```

---

## 6. Rollback Plan

If a critical issue is found during testing:

1. **Quick rollback via fstab only:**  
   Add `check` back to fstab `fs_mgr_flags` and rebuild vendorimage.
   This re-enables the old behavior without touching any scripts.

2. **Property-based kill switch:**  
   Add a check at the top of `smart_mount.sh`:
   ```bash
   # Kill switch: if property set to 1, fall back to forced fsck
   if getprop vendor.storage.force_fsck 2>/dev/null | grep -q "1"; then
       fsck.ext4 -y "$DEVICE"
   fi
   ```
   Then: `adb shell setprop vendor.storage.force_fsck 1`

3. **Full rollback:**  
   Revert fstab, remove the RC import line, rebuild and reflash vendorimage.

---

## 7. Checklist for Code Review

Before submitting the change for review, verify:

- [ ] `check` removed from all non-system partition fstab entries
- [ ] `errors=remount-ro` added to ext4 mount options in fstab
- [ ] `recoverable` added to non-critical partition fstab entries
- [ ] No `e2fsck` or `fsck` exec calls remain in any init.rc file
- [ ] `init.fsck_on_demand.rc` imported in board init.rc
- [ ] All three scripts present in `/vendor/bin/` and executable (`chmod +x`)
- [ ] udev rules file installed to `/vendor/etc/udev/rules.d/`
- [ ] SELinux policy file added and compiles without errors
- [ ] `vold` property `ro.vold.check_fs=0` set (or vold patched)
- [ ] All 7 test scenarios in Section 5 passed
- [ ] Boot time measured and confirmed equal or faster than baseline
- [ ] Log files confirmed at `/var/log/smart_mount.log` and `/var/log/fsck_repair.log`

---

## 8. Common Pitfalls

| Pitfall | Symptom | Fix |
|---|---|---|
| Forgot to remove `check` from fstab | Still slow boot | Double-check fstab diff with `grep check fstab.*` |
| vold still calling fsck | USB still slow | Set `ro.vold.check_fs=0` or patch vold |
| Scripts not executable | `Permission denied` in logs | `chmod +x` all three scripts |
| SELinux blocking scripts | `avc: denied` in dmesg | Add allow rules or set permissive temporarily |
| `blkid` not available | fsck type detection fails | Verify `blkid` binary in `/system/bin/` or use `file -s` fallback |
| `timeout` command absent | 120s guard not working | Use `busybox timeout` or implement manual background kill |
| `errors=remount-ro` missing | In-use corruption causes hang | Ensure option is in fstab mount options column (col 4) |
| Double-mount on USB hotplug | Race condition | Verify `flock` is available; check lock dir `/run/smart_mount_locks/` |
