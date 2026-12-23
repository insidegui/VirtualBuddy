# Run and debug Mac apps with VirtualBuddy

Xcode builds your app on your Mac. VirtualBuddy copies the signed app to a macOS virtual machine and connects the Xcode debugger to it.

## Requirements

- **On your Mac**, install Xcode. VirtualBuddy turns on developer features by default when Xcode is installed. To change this, choose **VirtualBuddy > Settings**, click **Developer**, and change **Enable developer features**.
- **In the guest**, install Apple’s Command Line Tools (or Xcode). To install Apple’s Command Line Tools, run `sudo xcode-select --install` in the guest Terminal. Make sure the guest is running the latest version of VirtualBuddyGuest.
- **In your project**, use the Debug configuration to build your Mac app for Apple Silicon. If your Mac app already builds for Apple Silicon or is an universal app, then you’re all set.

## Set up the Xcode scheme

1. With the VM window active, choose **Guest > Set Up Xcode Debugging**. You can also Control-click the VM in the library and choose **Set Up Xcode Debugging**.
2. Choose your project or workspace and the app scheme.
3. If **Turn On** appears next to **Custom LLDB Commands**, click it. Xcode has this experimental feature that allows a custom LLDB command to be used when you run your app from Xcode, and it’s what VirtualBuddy uses to debug apps running in virtual machines.
4. Click **Create Scheme**. If you turned on Custom LLDB Commands, quit and reopen Xcode.
5. In Xcode, choose the new scheme named after your app and VM. Choose **My Mac** as the destination and press Command-R. You can switch back to your usual scheme to run the app locally.

The new scheme is personal. It won’t be included in version control as long as your `.gitignore` contains `xcuserdata`, which is usually the case.

Sharing schemes created by VirtualBuddy with other developers or other Macs won’t work because the feature enrolls specific Xcode projects and schemes with local virtual machines using data stored in the Keychain. You can always set up Xcode debugging again when using another Mac. See [how VirtualBuddy checks scheme approvals and code signing](Documentation/XcodeDebuggingSecurity.md).

## Debug with a coding agent

Give your agent access to both Xcode MCP and [VirtualBuddy MCP](Documentation/VMInput.md#connect-an-mcp-client). General command-line access can stay off, but `vbctl` is still used as the launcher for VirtualBuddy’s MCP server.

1. In VirtualBuddy’s **Security** settings, click **Unlock Settings** and use Touch ID or enter your password. Turn on **Allow MCP access**.
2. Click **Manage Permissions** and choose **Control** for each test VM.
3. In **Developer** settings, turn on **Allow agents to set up Xcode debugging**. Click **Add Project Folder** and choose a folder containing the workspace and its projects. This step is only required if you want agents to be able to set up Xcode debugging unattended. If **Turn On Custom LLDB Commands** appears, click it, then quit and reopen Xcode.
4. Check the [guest and signing requirements](#requirements). The latest VirtualBuddyGuest can check for Apple’s debugger before launch.

Choose folders containing only projects you trust. Xcode can run project scripts on your Mac. Arguments and environment variables in the Run action can reach the guest. **Allow all project folders** gives agents access to any accessible project.

[Approve the agent](Documentation/VMInput.md#approve-an-agent) when it first requests access. All approved agents share the same project and VM permissions.

After the VirtualBuddyMCP is configured, you can ask your agent to reproduce and fix bugs on specific versions of macOS using your VirtualBuddy VMs.

Example: “Reproduce the settings window bug on macOS 27, fix it, and repeat the same steps on macOS 26 and 27.” The agent can check the guest builds and prepare a scheme for each approved project and VM. You may need to [register a device or update signing profiles](#provisioning-and-device-registration) if your app uses entitlements such as App Groups or CloudKit.

To withdraw access, remove a folder or turn off automatic setup. See [how automatic approvals work](Documentation/XcodeDebuggingSecurity.md#automatic-setup-for-coding-agents).

### Workflow guides

VirtualBuddy provides [Agent Skills](Plugins/VirtualBuddy/skills) for Xcode debugging, guest interaction, and compatibility testing. MCP clients can request the same guides with `get_workflow`.

The optional [VirtualBuddy plug-in for Codex](Plugins/VirtualBuddy) bundles the skills with a local `vbctl mcp` connection. Make sure `vbctl` is in the client’s `PATH`. Use one VirtualBuddy connection per client to avoid duplicate tools. Configure Xcode MCP separately.

If VirtualBuddy is in Applications, run these commands and start a new Codex session.

```sh
codex plugin marketplace add /Applications/VirtualBuddy.app/Contents/Resources/Plugins
codex plugin add virtualbuddy@virtualbuddy-local
```

For a source checkout, use the checkout’s `Plugins` folder as the marketplace.

## Provisioning and device registration

Apps that use restricted entitlements such as App Groups or CloudKit require a development provisioning profile that includes the UDID of the virtual machine. When you run your app in Xcode targeting a VM, VirtualBuddy checks the profile of the app and any embedded executables such as extensions.

VirtualBuddy can use the App Store Connect API to register virtual machines with your development team automatically, or you can copy the **Provisioning UDID** from the provisioning window and click **Register in Apple Developer** to do it yourself. This is a one-time process for each virtual machine, and it’s only required for apps that use restricted entitlements.

With automatic signing enabled in your Xcode target, VirtualBuddy attempts to refresh profiles using the Xcode installation selected by `xcode-select` and the account you use in Xcode. That installation can differ from the one running your scheme. For manual signing, click **Import Profiles** and select the Apple-issued development profiles for the app and its extensions.

### Register from VirtualBuddy

You can register VMs with an App Store Connect **team** API key that has [permission to register devices](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api).

1. Click **Add Team API Key** in the provisioning window or in VirtualBuddy settings > Developer.
2. Choose the `.p8` file downloaded from App Store Connect and enter the issuer ID. VirtualBuddy reads the key ID from the filename. If you opened the window during a run, it also fills in the app’s signing team ID.
3. Check the IDs and click **Save Key**. VirtualBuddy stores the key in your Mac’s keychain with user presence protection. macOS requires you to authenticate with Touch ID or your password before it releases the key to VirtualBuddy.
4. In the provisioning window, click **Check Registration**. Use Touch ID or your password to authorize use of the key.
5. If the VM needs registration, confirm the VM name and team before registering. Registration uses one of the [team’s Mac device slots](https://developer.apple.com/help/account/devices/devices-overview/) for the membership year.

## Debugging symbols and performance gauges

The first run can take a few minutes while VirtualBuddy copies and extracts symbols for the guest’s macOS build. To check disk usage or remove cached symbols for versions of macOS you’re no longer using, check **Debugging symbols** in VirtualBuddy settings > Developer. The experimental launch method has been tested with Xcode 27.3 and macOS 27 guests.

Xcode’s Debug navigator gets performance readings from the **My Mac** destination, so the gauges for CPU, memory, and other metrics don’t work. Use Activity Monitor in the guest to inspect your app’s performance.