# Android.mk — Build rules for on-demand FSCK scripts
#
# Place this module in: vendor/<oem>/<board>/fsck_on_demand/

LOCAL_PATH := $(call my-dir)

# ── smart_mount.sh ────────────────────────────────────────────────────────────

include $(CLEAR_VARS)
LOCAL_MODULE        := smart_mount
LOCAL_MODULE_CLASS  := EXECUTABLES
LOCAL_SRC_FILES     := ../scripts/smart_mount.sh
LOCAL_MODULE_PATH   := $(TARGET_OUT_VENDOR)/bin
LOCAL_MODULE_TAGS   := optional
include $(BUILD_PREBUILT)

# ── fsck_repair.sh ────────────────────────────────────────────────────────────

include $(CLEAR_VARS)
LOCAL_MODULE        := fsck_repair
LOCAL_MODULE_CLASS  := EXECUTABLES
LOCAL_SRC_FILES     := ../scripts/fsck_repair.sh
LOCAL_MODULE_PATH   := $(TARGET_OUT_VENDOR)/bin
LOCAL_MODULE_TAGS   := optional
include $(BUILD_PREBUILT)

# ── usb_hotplug_handler.sh ────────────────────────────────────────────────────

include $(CLEAR_VARS)
LOCAL_MODULE        := usb_hotplug_handler
LOCAL_MODULE_CLASS  := EXECUTABLES
LOCAL_SRC_FILES     := ../scripts/usb_hotplug_handler.sh
LOCAL_MODULE_PATH   := $(TARGET_OUT_VENDOR)/bin
LOCAL_MODULE_TAGS   := optional
include $(BUILD_PREBUILT)

# ── init RC file ─────────────────────────────────────────────────────────────

include $(CLEAR_VARS)
LOCAL_MODULE        := init.fsck_on_demand.rc
LOCAL_MODULE_CLASS  := ETC
LOCAL_SRC_FILES     := ../init/init.fsck_on_demand.rc
LOCAL_MODULE_PATH   := $(TARGET_OUT_VENDOR)/etc/init
LOCAL_MODULE_TAGS   := optional
include $(BUILD_PREBUILT)

# ── udev rules ───────────────────────────────────────────────────────────────

include $(CLEAR_VARS)
LOCAL_MODULE        := 99-usb-storage.rules
LOCAL_MODULE_CLASS  := ETC
LOCAL_SRC_FILES     := ../init/99-usb-storage.rules
LOCAL_MODULE_PATH   := $(TARGET_OUT_VENDOR)/etc/udev/rules.d
LOCAL_MODULE_TAGS   := optional
include $(BUILD_PREBUILT)
