<img src="./assets/VirtualBuddyIcon.png" width="128" alt="VirtualBuddy icon" />

# VirtualBuddy

Run macOS and Linux virtual machines (VMs) on a Mac with Apple silicon. You can test your app on an older version of macOS or try a beta without upgrading your Mac.

![The VirtualBuddy library, a running macOS VM, the installation wizard, and VM settings](./assets/Showcase.webp)

## System requirements

Your Mac (the host) needs macOS Sonoma 14 or later. Each VM (the guest) can run macOS Monterey 12 or later, or ARM64 Linux.

## Download

VirtualBuddy is free and open source. To support its development, you can [buy VirtualBuddy on Gumroad](https://insidegui.gumroad.com/l/virtualbuddy) or [sponsor me on GitHub](https://github.com/sponsors/insidegui).

| Download from GitHub | Homebrew cask | Install in Terminal |
| --- | --- | --- |
| [Latest stable release](https://github.com/insidegui/VirtualBuddy/releases/latest) | [Stable](https://formulae.brew.sh/cask/virtualbuddy) | `brew install --cask virtualbuddy` |
| [VirtualBuddy 2.3 beta](https://github.com/insidegui/VirtualBuddy/releases) | [Beta](https://formulae.brew.sh/cask/virtualbuddy@beta) | `brew install --cask virtualbuddy@beta` |

To get beta updates in the app, choose **VirtualBuddy > Settings**, click **General**, then click **Join Beta**.

## Installing macOS or Linux

In the library, click **New virtual machine** (+) and choose **macOS** or **Linux**. Select a version in the catalog to check which features your Mac supports and download the installer. If you have a macOS restore image (IPSW) or ARM64 Linux disk image (ISO), use **Local File** or **Custom Link**.

If your Mac needs additional device support files, the app explains how to get them. Apple includes them with compatible versions of Xcode and sometimes offers a separate [Apple Developer download](https://developer.apple.com/download/).

To install **macOS Golden Gate 27** from an IPSW, your Mac needs macOS 26 or later and compatible device support files. To upgrade an existing VM, open System Settings in the guest and go to **General > Software Update**. For betas, see [macOS beta updates in a VM](#macos-beta-updates-in-a-vm).

## Features

Choose how many CPU cores and how much memory to give each VM. You can customize storage, displays, and networking, or copy settings from another VM. To change startup security or System Integrity Protection settings, start the macOS guest in Recovery Mode.

- [Share folders](#share-folders-with-a-macos-guest) with a guest running macOS 13 or later. If the guest runs macOS 14 or later, [VirtualBuddyGuest](#virtualbuddyguest-app) can also share the Clipboard.
- With a supported guest, choose **Guest > Save & Close** to resume your session later. To keep a copy you can return to, [duplicate the VM](#duplicate-a-virtual-machine) before you resume.
- If your Mac and the guest both run macOS 27 or later, you can connect USB devices to the guest and skip Setup Assistant by setting up the first account when creating the VM.
- On managed Macs, administrators can [restrict folder sharing, USB passthrough, and other features](./Documentation/ManagedPreferences.md) with configuration profiles.

### Features currently in development

[Run and debug your app from Xcode](#run-a-macos-app-from-xcode) or [work with a coding agent](./README-Developers.md#debug-with-a-coding-agent). If your Mac runs macOS 27 or later, you can [create several VMs from one base image](#create-vms-from-a-shared-base-image) and reset them between tests. With [Service Tunnels](./Documentation/ServiceTunnels.md), you can connect ports and Unix sockets between the guest and host even when the guest’s network adapter is off.

While a VM is running, choose **Guest > Virtual Machine Settings** to change permissions, shared folders, or display resolution. Click VirtualBuddyGuest in the toolbar to switch Dark Mode on or off, or select **Automatically Sync with Host**.

Developers can automate tests and other workflows with [`vbctl`](./Documentation/CommandLine.md) in Terminal and scripts. If your Mac runs macOS 15 or later, you can also [connect an agent over MCP](./Documentation/VMInput.md#connect-an-mcp-client). Turn on **Allow MCP access** in Security settings, [set permissions for each VM](./Documentation/VMInput.md#choose-who-can-do-what), and [approve the agent](./Documentation/VMInput.md#approve-an-agent) when it connects. In the VM toolbar, click Automation to [review requests or pause access](./Documentation/VMInput.md#review-and-pause-automation).

| Task                                                  | Example                                                      |
|-------------------------------------------------------|--------------------------------------------------------------|
| Check the only VM that’s running, starting, or paused | [`vbctl status booted`](./Documentation/CommandLine.md#use-it) |
| Run a test in the background                          | [Start minimized](./Documentation/CommandLine.md#work-with-a-minimized-vm) and wait for an interactive screen [in a script](./Documentation/CommandLine.md#wait-for-the-screen-in-scripts) or [over MCP](./Documentation/VMInput.md#what-agents-can-do-with-virtualbuddy-mcp). |
| Set up a screenshot                                   | [Ask an agent to change the display resolution](./Documentation/VMInput.md#what-agents-can-do-with-virtualbuddy-mcp) or resize the window with [`vbctl window`](./Documentation/CommandLine.md#resize-the-window). |
| Capture a problem                                     | [Record a short clip](./Documentation/CommandLine.md#check-input-and-capture-motion-in-scripts) or [save a longer video](./Documentation/CommandLine.md#record-a-longer-video). |
| Run a script on a dedicated VM                        | [Reserve a VM](./Documentation/CommandLine.md#reserve-a-virtual-machine), [wait for SSH](./Documentation/CommandLine.md#guest-ip-and-ssh), then [shut down the guest](./Documentation/CommandLine.md#shut-down-a-macos-guest). |

## Tips and tricks

### VirtualBuddyGuest app

When configuring a VM, in **Guest App** settings, turn on **Enable VirtualBuddyGuest App**. On supported macOS guests, VirtualBuddy mounts a disk named **Guest**. Select the **Guest** disk in the Finder sidebar and double-click **VirtualBuddyGuest** to install it.

In guests running macOS 14 or later, VirtualBuddyGuest mounts shared folders automatically and shares the Clipboard by default. Keep it running to use Service Tunnels, appearance controls, and Xcode debugging.

The [legacy guest app for macOS 13](./Documentation/GuestAppSupport.md) only mounts shared folders. Guests running macOS 12 run without VirtualBuddyGuest.

![VirtualBuddyGuest on the Guest disk in the Finder and its menu bar controls](./assets/GuestApp.webp)

### macOS beta updates in a VM

In the guest, click the VirtualBuddyGuest icon in the menu bar, then choose **macOS Beta Updates**. Recent versions of VirtualBuddy and VirtualBuddyGuest can offer a Developer Beta for your current macOS version or an upgrade to the next one. The catalog covers macOS 14, 15, 26, and 27. Apple determines which updates are available for your build.

1. Click **Review Profile** for the version you want, then click **Continue**.
2. In the guest, open **System Settings > General > Device Management** and double-click **VirtualBuddy — macOS Beta Updates**.
3. Before installing, check that the signer is **Developer ID Application: Buddy Software LTDA (8C7439RJLG)**. The profile changes update checks for everyone who uses the VM.
4. Install the profile, then open **Software Update**. A beta may appear even if macOS hides the Beta Updates setting.

Both apps verify the catalog and profiles against Buddy Software’s Developer ID Application signing team (`8C7439RJLG`). If macOS rejects a replacement after a certificate renewal, remove the old profile in Device Management and install the new one.

To stop checking for these betas, remove the profile in Device Management. The installed version of macOS stays the same. **Forget Choice** only clears the selection in VirtualBuddyGuest. For troubleshooting, see [discussion #194](https://github.com/insidegui/VirtualBuddy/discussions/194).

### Run a macOS app from Xcode

Starting with **VirtualBuddy 2.3 beta 2**, you can build an app on your Mac and debug it in a VM. This feature is experimental. Read the [Xcode setup and provisioning guide](./README-Developers.md).

### Duplicate a virtual machine

Shut down the VM or choose **Guest > Save & Close**. Control-click the VM in the library and choose **Duplicate**. If you saved a session, the copy can resume from the same point. On APFS, the two copies initially share disk space.

### Create VMs from a shared base image

With **VirtualBuddy 2.3 beta 3 or later** on a Mac running **macOS 27 or later**, you can give several VMs the same starting point. Each inherits the accounts, apps, and settings on a read-only copy of the boot disk and stores its changes separately.

1. Choose a macOS VM with a boot disk managed by VirtualBuddy. Resume any saved session, then shut down the VM.
2. Control-click the VM in the library and choose **Create Base Image**. Enter a name and click **Create Base Image**. The original VM stays unchanged.
3. In the **Base Images** window, click **New Virtual Machine** next to the image. To open the window again, choose **Window > Base Images**.

To repeat a test, shut down the new VM, Control-click it in the library, and choose **Reset to Base Image**. **Resetting permanently discards that VM’s boot disk changes and saved session.**

### Share folders with a macOS guest

For a guest running macOS 13 or later, add folders in the VM’s **Sharing** settings. VirtualBuddyGuest mounts them automatically. To mount them yourself, run this command in Terminal in the guest.

```bash
mkdir -p ~/Desktop/VirtualBuddyShared && mount -t virtiofs VirtualBuddyShared ~/Desktop/VirtualBuddyShared
```

On earlier versions of macOS, use File Sharing over the VM’s network connection.

## Building from source

1. Open `VirtualBuddy.xcodeproj` in Xcode 27 with the macOS 27 SDK.
2. In [Signing.xcconfig](./VirtualBuddy/Config/Signing.xcconfig), set `VB_BUNDLE_ID_PREFIX` to a unique prefix such as `com.yourname.` (including the trailing period).
3. In **Signing & Capabilities**, select your development team for the app and its embedded targets, including `VirtualBuddyGuest`, `VirtualBuddyGuestHelper`, `VirtualBuddyMCP`, and `VirtualInstallationService`. Set `VB_DEVELOPMENT_TEAM` in [Security.xcconfig](./VirtualBuddy/Config/Security.xcconfig) to the same team ID for the installation service’s signing checks.
4. Choose the **VirtualBuddy** scheme and build and run it on **My Mac**.
