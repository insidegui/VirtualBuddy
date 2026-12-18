# VirtualBuddyGuest support

| Guest | Supported features |
| --- | --- |
| macOS 14 or later with the latest VirtualBuddyGuest | Clipboard sharing and all current guest integration features |
| macOS 13 with a legacy VirtualBuddyGuest | Automatic mounting of shared folders only |
| macOS 12 or earlier | VirtualBuddyGuest is not supported |

Archived guest apps do not support clipboard sharing with the current host, even when selected on a newer guest OS. The host no longer creates a serial connection or handles the legacy protocol. Linux SPICE integration is unchanged.

Clipboard sharing is on by default for supported macOS guests. When VirtualBuddyGuest connects, it first copies your Mac’s clipboard to the guest. Subsequent changes can reach your Mac and other guests. To keep the clipboard separate, shut down the VM and turn off **Sharing → Share Clipboard**, or [start it with `--no-clipboard`](CommandLine.md#keep-the-clipboard-separate). The host enforces this setting, so you can keep using your installed guest app for shared folders, tunnels and system reports. Click the guest app icon in the VM window’s toolbar to check the current setting.

[macOS beta profiles](../README.md#macos-beta-updates-in-a-vm) require a host advertising `betaEnrollment.v1` and a current guest app. The guest matches the signed catalog against its running macOS version and build when the window opens. On an older host, the guest can still open Software Update and show removal instructions.

`GuestAppSupport` applies the same policy to configuration UI, guest installer attachment, and guest communication startup. The latest app’s minimum OS comes from its embedded `LSMinimumSystemVersion`. Unsupported guests skip installer preparation and attachment even if an existing configuration has the guest app enabled.

As with the guest app version picker, OS detection uses restore-image metadata, which records the OS used to create the VM rather than inspecting the running guest. Imported VMs without this metadata use their explicit legacy app selection. Unknown VMs without an override use the latest app. Existing macOS 12 overrides remain recognizable so the UI can flag them as unsupported.
