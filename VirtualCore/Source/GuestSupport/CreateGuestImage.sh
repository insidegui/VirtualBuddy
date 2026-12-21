#!/bin/sh

# Build the image in a private staging directory. The host publishes it only after a successful detach.
set -eu

GUEST_APP_PATH="${1:?Missing guest app path}"
GUEST_APP_DIGEST="${2:?Missing guest app digest}"
GUEST_SIZE_ALLOCATION="${3:?Missing disk image size}"
GUEST_DMG_NAME="${4:?Missing disk image name}"
GUEST_STAGING_PATH="${5:?Missing staging directory}"
GUEST_TEMP_MOUNT_PATH="$GUEST_STAGING_PATH/Guest"
GUEST_TEMP_DMG_PATH="$GUEST_STAGING_PATH/$GUEST_DMG_NAME.dmg"

mkdir "$GUEST_TEMP_MOUNT_PATH"
mounted=false
cleanup() {
    if [ "$mounted" = true ]; then
        hdiutil detach -force "$GUEST_TEMP_MOUNT_PATH" || return
    fi
    rmdir "$GUEST_TEMP_MOUNT_PATH" 2>/dev/null || :
}
trap cleanup EXIT

hdiutil create -layout MBRSPUD -size "$GUEST_SIZE_ALLOCATION" -fs HFS+ -volname Guest "$GUEST_TEMP_DMG_PATH"
hdiutil attach -imagekey diskimage-class=CRawDiskImage -noverify "$GUEST_TEMP_DMG_PATH" -mountpoint "$GUEST_TEMP_MOUNT_PATH"
mounted=true

echo "$GUEST_APP_DIGEST" > "$GUEST_TEMP_MOUNT_PATH/$GUEST_DMG_NAME.digest"
cp -R "$GUEST_APP_PATH" "$GUEST_TEMP_MOUNT_PATH/"

hdiutil detach "$GUEST_TEMP_MOUNT_PATH"
mounted=false
xattr -c "$GUEST_TEMP_DMG_PATH" 2>/dev/null || :
