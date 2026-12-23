# VirtualBuddyGuest support

| Guest system | What VirtualBuddyGuest can do |
| --- | --- |
| macOS 14 or later | The latest app mounts shared folders, shares the Clipboard, reports system information, and supports features such as service tunnels and Xcode debugging. |
| macOS 13 | The legacy app mounts shared folders automatically. |
| macOS 12 or earlier | VirtualBuddyGuest isn’t available. |

[Install VirtualBuddyGuest](../README.md#virtualbuddyguest-app) from the **Guest** disk in your virtual machine (VM). Click the guest app icon in the VM window’s toolbar to check the connection, Clipboard sharing, and update status. Click the VirtualBuddyGuest icon in the guest’s menu bar to configure the guest app, shared folders, service tunnels, and macOS beta updates.

![The VirtualBuddyGuest app](assets/GuestMenuBar.webp)

## Update the guest app

VirtualBuddyGuest is included in VirtualBuddy and both apps are updated together when a new VirtualBuddy update is released. VirtualBuddy will automatically generate a disk image that’s mounted in virtual machines that have the Guest App feature enabled.

Recent versions can update the VirtualBuddyGuest app automatically after a VirtualBuddy update, even for a VM that was restored from a saved session.

If the guest app needs attention (orange badge in the toolbar button), click its toolbar icon for instructions.

- **An older saved session needs a restart.** This means that the version of VirtualBuddyGuest that was running in the saved session didn’t have the feature that allows it to update itself. Shut down the VM in VirtualBuddy and start it again. This installs the latest version that can update itself.
- **The update failed.** Quit VirtualBuddyGuest in the VM. Select **Guest** in the Finder sidebar and double-click **VirtualBuddyGuest** to reinstall the app.
- **The Guest disk is unavailable.** Shut down the VM, quit and relaunch VirtualBuddy, then start it again.

## How VirtualBuddy chooses a version

VirtualBuddy uses the macOS version recorded in the original restore image. Upgrading macOS inside the guest doesn’t change that record. If an imported VM has no restore image information, VirtualBuddy uses your guest app selection or, if you haven’t chosen a version, the latest app.

Support for [macOS beta profiles](../README.md#macos-beta-updates-in-a-vm) requires the latest guest app. When you open macOS Beta Updates, the app checks the signed catalog against the version and build actually running in the guest.

## Keep the guest’s Clipboard separate

Clipboard sharing is on by default for supported macOS guests. When VirtualBuddyGuest connects, it copies your Mac’s Clipboard to the guest. After that, anything you copy in the guest can reach your Mac and other guests that share the Clipboard.

To turn off sharing, shut down the VM and deselect **Share Clipboard** in **Sharing**. For a single session started using `vbctl`, [start the VM with `--no-clipboard`](CommandLine.md#keep-the-clipboard-separate).

Older guest apps can’t share the Clipboard with current versions of VirtualBuddy, even on newer macOS guests. For Linux guests, VirtualBuddy enables a SPICE device, a guest with appropriate drivers enables clipboard sharing between a Linux guest and the host.
