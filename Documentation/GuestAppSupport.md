# VirtualBuddyGuest support

| Guest | Supported features |
| --- | --- |
| macOS 14 or later with the latest VirtualBuddyGuest | Clipboard sharing and all current guest integration features |
| macOS 13 with a legacy VirtualBuddyGuest | Automatic mounting of shared folders only |
| macOS 12 or earlier | VirtualBuddyGuest is not supported |

Archived guest apps do not support clipboard sharing with the current host, even when selected on a newer guest OS. The host no longer creates a serial connection or handles the legacy protocol. Linux SPICE integration is unchanged.

Clipboard sharing is on by default for supported macOS guests. When VirtualBuddyGuest connects, it first copies your Mac’s clipboard to the guest. Subsequent changes can reach your Mac and other guests. To keep the clipboard separate, shut down the VM and turn off **Sharing → Share Clipboard**, or [start it with `--no-clipboard`](CommandLine.md#keep-the-clipboard-separate). The host enforces this setting, so you can keep using your installed guest app for shared folders, tunnels and system reports. Click the guest app icon in the VM window’s toolbar to check the current setting.

[macOS beta profiles](../README.md#macos-beta-updates-in-a-vm) require a host advertising `betaEnrollment.v1` and a current guest app. The guest matches the signed catalog against its running macOS version and build when the window opens. On an older host, the guest can still open Software Update and show removal instructions.

VirtualBuddyGuest updates itself when you update VirtualBuddy, including in a VM that was running or saved at the time. You don’t need to restart the VM. The guest app briefly relaunches to finish updating. If you’re debugging an app in the VM from Xcode, it waits for the debug session to end first.

A VM that was saved with an older VirtualBuddyGuest, from before it could update itself this way, needs to be shut down and started again once. The guest app icon in the VM window’s toolbar turns orange and tells you when that’s the case. After that restart, updates no longer require one. Legacy guest apps are not updated automatically.

The same icon tells you about the other cases where VirtualBuddyGuest needs your attention, along with what to do:

- VirtualBuddyGuest is outdated and couldn’t update itself. In the VM, quit VirtualBuddyGuest, then open VirtualBuddyGuest on the “Guest” disk in Finder.
- The “Guest” disk is unavailable. Shut down the VM, then start it again in VirtualBuddy to retry. Choosing Restart in macOS or resuming a saved session keeps the same disks attached.

`GuestAppSupport` applies the same policy to configuration UI, guest installer attachment, and guest communication startup. The latest app’s minimum OS comes from its embedded `LSMinimumSystemVersion`. Unsupported guests skip installer preparation and attachment even if an existing configuration has the guest app enabled.

As with the guest app version picker, OS detection uses restore-image metadata, which records the OS used to create the VM rather than inspecting the running guest. Imported VMs without this metadata use their explicit legacy app selection. Unknown VMs without an override use the latest app. Existing macOS 12 overrides remain recognizable so the UI can flag them as unsupported.
