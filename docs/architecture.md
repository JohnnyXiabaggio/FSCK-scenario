# On-Demand FSCK Architecture

## Problem

Legacy approach: FSCK runs on **every** mount (boot + USB insert).  
Result on A7870: slow device recognition, slow boot animation, poor UX.

## Solution: Try-Mount-First, Repair-On-Failure

```
                        ┌─────────────────────────────────────┐
                        │          TRIGGER POINT               │
                        │  Boot partition  OR  USB inserted    │
                        └──────────────────┬──────────────────┘
                                           │
                                           ▼
                        ┌─────────────────────────────────────┐
                        │   Step 1: Direct Mount (no FSCK)    │
                        │   smart_mount.sh → mount -t <fs>    │
                        └──────────────┬──────────────────────┘
                                       │
                          ┌────────────┴────────────┐
                          │ success (99% of cases)  │ failure (corruption)
                          ▼                         ▼
                   ┌─────────────┐    ┌─────────────────────────────┐
                   │  MOUNTED ✓  │    │   Step 2: On-Demand FSCK    │
                   │  Fast path  │    │   fsck_repair.sh            │
                   │  Normal use │    │   with 120s hard timeout    │
                   └─────────────┘    └──────────┬──────────────────┘
                                                 │
                                    ┌────────────┴────────────┐
                                    │ repair OK               │ repair FAIL
                                    ▼                         ▼
                         ┌──────────────────┐    ┌──────────────────────┐
                         │  Retry mount     │    │  Give up gracefully  │
                         │  smart_mount.sh  │    │  Log error, skip     │
                         └────────┬─────────┘    │  System stays alive  │
                                  │              └──────────────────────┘
                         ┌────────┴────────┐
                         │ success │ fail  │
                         ▼         ▼       │
                  ┌──────────┐  ┌──────────┘
                  │MOUNTED ✓ │  │Severe damage
                  │After fix │  │Skip mount
                  └──────────┘  └──────────

                        ┌─────────────────────────────────────┐
                        │   Step 3: In-Use Corruption Guard   │
                        │   (Kernel-native, zero cost)        │
                        │                                     │
                        │   mount option: errors=remount-ro   │
                        │                                     │
                        │   Kernel detects bad IO / journal   │
                        │   error → auto remount read-only    │
                        │   → prevents system hang / crash    │
                        └─────────────────────────────────────┘
```

## File Map

```
fsck-scenario/
├── scripts/
│   ├── smart_mount.sh            # Core orchestrator: try→fsck→retry
│   ├── fsck_repair.sh            # FSCK runner with timeout + type detection
│   └── usb_hotplug_handler.sh    # udev event handler for USB drives
├── init/
│   ├── init.fsck_on_demand.rc    # Android init service definitions
│   ├── fstab.example             # fstab WITHOUT "check" flag
│   └── 99-usb-storage.rules      # udev rules invoking hotplug handler
├── android/
│   └── Android.mk                # Build rules (vendor partition)
└── docs/
    └── architecture.md           # This file
```

## Key Design Decisions

### 1. Remove `check` from fstab fs_mgr_flags
The `check` flag in Android's fstab triggers `e2fsck` (or equivalent) on **every**
mount regardless of partition health. Removing it gives back boot speed immediately.

### 2. Filesystem type auto-detection in fsck_repair.sh
Uses `blkid` to detect ext4 / vfat / exfat / ntfs / f2fs and selects the
matching `fsck.*` binary. Exits cleanly if no tool is available rather than hanging.

### 3. Hard timeout (120 s) on all FSCK runs
Prevents a badly corrupt partition from blocking the boot sequence or USB
recognition for an unbounded time. After timeout, the partition is skipped
(`recoverable` flag in fstab ensures the system continues booting).

### 4. `errors=remount-ro` mount option (ext4)
Built into the Linux kernel's ext4 driver. When the driver detects journal
errors or bad metadata during normal read/write, it automatically remounts
the partition read-only instead of triggering a kernel panic or I/O hang.
This covers the "partition passed initial mount but has hidden corruption" case
at zero software cost — no daemon, no polling.

### 5. Per-device flock in usb_hotplug_handler.sh
Prevents a race condition where rapid plug/unplug events (or udev firing
`add` + `change` simultaneously) could launch two concurrent mount attempts
on the same device.

## Integration Steps

1. **fstab**: Remove `check` from `fs_mgr_flags`. Add `errors=remount-ro` to
   `mnt_flags` for ext4 partitions. Add `recoverable` to allow boot to continue
   if a non-critical partition fails to mount.

2. **init.rc**: Import `init.fsck_on_demand.rc` from your board init.rc.

3. **Scripts**: Install `smart_mount.sh`, `fsck_repair.sh`,
   `usb_hotplug_handler.sh` to `/vendor/bin/` (see `Android.mk`).

4. **udev**: Install `99-usb-storage.rules` to `/vendor/etc/udev/rules.d/`.
   Disable any existing automount rule that runs fsck unconditionally.

5. **SELinux**: Add a policy for `usb_storage_manager` and
   `smart_mount_trigger` services if running on Android with enforcing SELinux.

## Test Matrix

| Scenario | Expected Result |
|---|---|
| Normal boot, clean partitions | Direct mount succeeds, no FSCK, fast boot |
| USB insert, healthy FAT32 drive | Mounted in < 1 s, no FSCK |
| USB insert, corrupt ext4 | FSCK triggered, repaired, remounted |
| USB insert, unrecoverable corruption | FSCK fails within 120 s, system continues |
| File written to ext4, sudden power cut | errors=remount-ro kicks in, no hang |
| rapid USB plug/unplug | flock prevents double-mount race |
| No fsck binary for exfat | Error logged, graceful skip |

## Compared to Legacy Approach

| | Legacy (forced FSCK) | This Design (on-demand FSCK) |
|---|---|---|
| Boot speed | Slow (always scans) | Fast (direct mount) |
| USB recognition | Slow (always scans) | Fast (direct mount) |
| Corrupt partition | Fixed | Fixed (on-demand) |
| System hang risk | Higher (unbounded fsck) | Lower (120 s timeout) |
| In-use corruption | No protection | errors=remount-ro |
| Code complexity | Low | Low (3 scripts) |
