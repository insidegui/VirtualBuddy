<img src="./assets/VirtualBuddyIcon.png" width="128" alt="VirtualBuddy icon" />

# VirtualBuddy

VirtualBuddy runs macOS and Linux virtual machines (VMs) on Macs with Apple silicon. Use it to test your apps on multiple versions of macOS, including betas.

![The VirtualBuddy library, a running macOS VM, the installation wizard, and VM settings](./assets/Showcase.webp)

## System Requirements

- **Host** — A Mac with Apple silicon running macOS 14 Sonoma or later.
- **Guest** — macOS 12 Monterey or later, or ARM64 Linux. The Linux catalog includes Ubuntu Desktop, Ubuntu Server, Debian, Fedora, and Kali Linux.

## Download

| Download from GitHub | Install with Homebrew |
| --- | --- |
| [Latest stable release](https://github.com/insidegui/VirtualBuddy/releases/latest) | `brew install --cask virtualbuddy` |
| [VirtualBuddy 2.3 beta](https://github.com/insidegui/VirtualBuddy/releases) | `brew install --cask virtualbuddy@beta` |

The [stable](https://formulae.brew.sh/cask/virtualbuddy) and [beta](https://formulae.brew.sh/cask/virtualbuddy@beta) Homebrew casks can’t be installed together. If you already use VirtualBuddy, you can opt into beta updates under **Settings → General → Join Beta**.

VirtualBuddy is free and open-source. If you’d like to support its development, [you may purchase it on Gumroad](https://insidegui.gumroad.com/l/virtualbuddy) or [sponsor my work on GitHub](https://github.com/sponsors/insidegui).

## Installing macOS or Linux

Click **+** in the VirtualBuddy library and choose **macOS** or **Linux**. Select a version from the catalog to see which features your Mac supports and download the installer. To use your own macOS IPSW restore image or ARM64 Linux ISO, choose **Local File** or **Custom Link**.

If a macOS restore image requires newer device support on the host, the catalog shows installation instructions. Apple provides device support with compatible versions of Xcode and sometimes as a separate [Apple Developer download](https://developer.apple.com/download/).

**Installing macOS 27 Golden Gate from an IPSW** requires a host running macOS 26 or later with compatible device support. To upgrade an existing macOS VM, open **System Settings → General → Software Update** inside the guest. For beta releases, see [macOS beta updates in a VM](#macos-beta-updates-in-a-vm).

## Features

- Configure CPU cores, memory, storage, displays, and networking for each VM. You can also copy settings from another VM.
- Boot macOS into Recovery to change startup security settings.
- [Share folders](#share-folders-with-a-macos-guest) with macOS 13 or later guests and share the clipboard with macOS 14 or later guests running [VirtualBuddyGuest](#virtualbuddyguest-app).
- Save and resume supported macOS 14 or later VMs, or [duplicate a VM](#duplicate-a-virtual-machine) to keep a copy for testing.
- When both the host and guest run macOS 27 or later, you can pass USB devices through to the VM and skip Setup Assistant by configuring the first user account before startup.
- Use [managed preferences](./Documentation/ManagedPreferences.md) to restrict folder sharing, USB passthrough, and other features on managed Macs.

### Features Currently in Development

- [Run and debug Mac apps in a VM from Xcode](#run-a-macos-app-from-xcode).
- [Create VMs from a shared base image](#create-vms-from-a-shared-base-image) and reset them between tests on a Mac running macOS 27 or later.
- Forward loopback TCP ports and Unix sockets between your Mac and a macOS guest with [Service Tunnels](./Documentation/ServiceTunnels.md), even when the VM’s network adapter is off.
- Control virtual machines from Terminal and scripts with [`vbctl`](./Documentation/CommandLine.md). When exactly one VM is booted, use [`booted`](./Documentation/CommandLine.md#use-it) in place of its name, as in `vbctl status booted`. [Wait for the screen](./Documentation/VMInput.md#wait-for-the-screen-in-scripts) to become interactive, change, or settle. Set [automation permissions](./Documentation/VMInput.md#choose-who-can-do-what) in **Configure… → Automation**.
- [Read and change display settings through MCP](./Documentation/VMInput.md#change-display-settings) with `get_display` and `set_display`, including resolution, pixel density, and automatic resizing.
- [Resize a VM window](./Documentation/CommandLine.md#resize-the-vm-window) with `vbctl window booted --size 1280x720` or match its configured resolution with `--match-display`. The [MCP tool `resize_window`](./Documentation/VMInput.md#resize-the-vm-window) supports the same options. Both keep automatic resizing as configured.
- [Start a VM in the Dock](./Documentation/CommandLine.md#work-with-a-minimized-vm) with `vbctl start Sequoia --minimized` or MCP’s `start_vm` with `minimized` set to `true`. On macOS 27 or later, you can take screenshots, wait for screen changes and record with the window minimized.
- [Record guest video](./Documentation/CommandLine.md#record-a-longer-video) with `vbctl record-screen Sequoia --duration 120 --output run.mp4`. Press Control-C to finish early and save the video. File recordings default to 30 fps and support up to 60 fps, 4K and 30 minutes within a 1 GiB limit.
- [Reserve a VM for a script](./Documentation/CommandLine.md#reserve-a-virtual-machine) with `vbctl reserve`. Borrow a stopped guest or create a fresh linked VM with `--base … --create`.
- [Find a NAT guest’s IPv4 address or wait for SSH](./Documentation/CommandLine.md#guest-ip-and-ssh) with `vbctl`, even without VirtualBuddyGuest.
- [Confirm the macOS shutdown dialog](./Documentation/CommandLine.md#shut-down-a-macos-guest) on a trusted English-language VM with `vbctl stop <vm> --yes`. Requires Control permission.
- Connect AI agents with the [built-in MCP server](./Documentation/VMInput.md#connect-an-mcp-client) on macOS 15 or later. In **Settings → Security**, turn on **Allow MCP access** and click **Manage Permissions…** to set access individually, change the whole library with **Set All to**, or choose a default for new virtual machines. [Approve each agent](./Documentation/VMInput.md#approve-an-agent) when it first requests access, or select **Allow any agent**. Use **Manage Agents…** to inspect or revoke approvals. MCP works with command-line access off.
- [Debug a Mac app with a coding agent](./README-Developers.md#debug-with-a-coding-agent). In **Settings → Developer**, choose specific project folders or allow all folders. Agents can then prepare personal Xcode schemes, check guest readiness, and track launches through MCP. VirtualBuddy includes workflow guides for Xcode debugging, guest interaction, and compatibility testing.
- The MCP server [waits for an interactive screen](./Documentation/VMInput.md#wait-for-the-screen) on startup and returns a screenshot. Agents and scripts can [check the result of an action or record a short video](./Documentation/VMInput.md#observe-and-record-the-screen). Recordings include timestamped images of key screen changes.
- While a virtual machine is running, use the Automation button in the toolbar to [review requests and pause or resume automation](./Documentation/VMInput.md#review-and-pause-automation). Choose **Guest → Virtual Machine Settings…** to change permissions, shared folders, or display resolution. Changing resolution for macOS guests requires macOS 14 or later.
- Toggle Dark Mode or choose **Automatically Sync with Host** from the VirtualBuddyGuest button in the toolbar.
- Control-click a virtual machine in the library and choose **Get Info…** to see the macOS version and build last reported by VirtualBuddyGuest.
- Open a `.vbvm` bundle from another folder or drive to add it to the library without moving it. **Remove from Library** leaves the files in place.

## Tips and Tricks

### VirtualBuddyGuest app

VirtualBuddy automatically mounts the **Guest** disk when you start a supported macOS VM with **Enable VirtualBuddyGuest App** turned on in **Guest App** settings. In the VM, select **Guest** in the Finder sidebar and double-click **VirtualBuddyGuest** to install it.

On macOS 14 or later, the current guest app mounts shared folders automatically and supports clipboard sharing. Keep it running to use Service Tunnels, appearance controls, and Xcode debugging in the 2.3 beta.

To keep a guest’s clipboard separate from your Mac and other VMs, shut down the VM and turn off **Sharing → Share Clipboard** in its settings. For a single run, use [`vbctl start Sequoia --no-clipboard`](Documentation/CommandLine.md#keep-the-clipboard-separate). Other guest features stay available.

The [legacy guest app for macOS 13](./Documentation/GuestAppSupport.md) only mounts shared folders automatically. macOS 12 guests run without VirtualBuddyGuest.

![VirtualBuddyGuest on the Guest disk in Finder and its menu bar panel](./assets/GuestApp.webp)

### macOS beta updates in a VM

Open **macOS Beta Updates…** from the VirtualBuddyGuest menu bar icon inside the VM. You can open Apple’s beta settings from there. If the program is missing, the experimental **Beta Profiles** section can offer Developer Beta updates for your current macOS version and an optional upgrade to the next major release. The [catalog](Documentation/Development/BetaEnrollmentPlan.md) covers macOS 14, 15, 26, and 27. You need a recent host and guest app. The available choices depend on the published catalog, and Apple determines whether an update is available.

1. [Duplicate the VM](#duplicate-a-virtual-machine) before trying a beta. Choose **Review Profile…** for the desired version and confirm.
2. In the guest’s **System Settings → General → Device Management**, double-click **VirtualBuddy — macOS Beta Updates**. Check that it’s signed by **Developer ID Application: Buddy Software LTDA (8C7439RJLG)** before installing.
3. Open **Software Update** in the VM. The profile changes update checks for all users of that VM. A beta may appear even when macOS hides its Beta Updates setting.

VirtualBuddy and VirtualBuddyGuest verify the catalog and profiles against Buddy Software’s Developer ID Application signing team (`8C7439RJLG`). If macOS rejects a replacement after a certificate renewal, remove the old profile in Device Management before installing the new one.

To stop using the profile, remove it in Device Management. This keeps the installed macOS version. **Forget Choice** only clears the app’s saved selection. For background and troubleshooting, see [discussion #194](https://github.com/insidegui/VirtualBuddy/discussions/194).

### Run a macOS app from Xcode

Experimental Xcode debugging is available starting with **VirtualBuddy 2.3 beta 2**. Xcode builds the app on your Mac, and VirtualBuddy runs it in the VM and connects the debugger.

In the guest, install Xcode or Apple’s Command Line Tools and run the current VirtualBuddyGuest app in a logged-in session.

On your Mac, right-click the VM in the library and choose **Set Up Xcode Debugging…**. If the command is missing, check **Settings → Developer → Enable developer features** in VirtualBuddy. See the [Xcode setup and provisioning guide](./README-Developers.md) for details.

### Duplicate a virtual machine

Shut down the VM or choose **Guest → Save & Close**, then right-click it in the VirtualBuddy library and choose **Duplicate**. If the VM has a saved session, the copy can resume from the same point. On APFS the two copies initially share disk space, so you can keep a clean VM and use the duplicate for testing.

### Create VMs from a shared base image

Shared base images require **VirtualBuddy 2.3 beta 3 or later** and **macOS 27 or later on the host**. VMs created from the same image share a read-only copy of the boot disk. Each starts with the same accounts, apps, and settings and stores its own changes separately.

1. Start with a macOS VM whose boot disk is managed by VirtualBuddy. Resume any saved session, then shut down the VM.
2. Right-click the VM in the library and choose **Create Base Image…**. Name the image and click **Create Base Image**. The original VM stays unchanged.
3. In the **Base Images** window, click **New Virtual Machine…** next to the image. You can reopen this window from **Window → Base Images**.

To repeat a test, shut down the new VM, right-click it in the library, and choose **Reset to Base Image…**. **Resetting permanently discards that VM’s boot disk changes and saved session.** Other VMs that use the image keep their changes.

### Share folders with a macOS guest

For a guest running macOS 13 or later, add folders under **Sharing** in the VM’s settings. VirtualBuddyGuest can mount them automatically. To mount them manually, run this command in the guest’s Terminal.

```bash
mkdir -p ~/Desktop/VirtualBuddyShared && mount -t virtiofs VirtualBuddyShared ~/Desktop/VirtualBuddyShared
```

For older guests, use macOS File Sharing over the VM’s network connection.

## Building from source

1. Open `VirtualBuddy.xcodeproj` in Xcode 27 with the macOS 27 SDK.
2. In [Signing.xcconfig](./VirtualBuddy/Config/Signing.xcconfig), set `VB_BUNDLE_ID_PREFIX` to a unique prefix such as `com.yourname.` (including the trailing period).
3. In **Signing & Capabilities**, select your development team for the app and its embedded targets, including `VirtualBuddyGuest`, `VirtualBuddyGuestHelper`, `VirtualBuddyMCP`, and `VirtualInstallationService`. Set `VB_DEVELOPMENT_TEAM` in [Security.xcconfig](./VirtualBuddy/Config/Security.xcconfig) to the same team ID for the installation service’s signing checks.
4. Choose the **VirtualBuddy** scheme and build and run it on **My Mac**.
