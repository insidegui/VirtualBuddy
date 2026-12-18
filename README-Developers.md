# Run and debug Mac apps with VirtualBuddy

VirtualBuddy can help you set up an Xcode project so that you can run and debug a Mac app in a virtual machine, similar to how you can build and run an app to an iPhone or iOS Simulator.

For details on scheme approval, debugger access, code signing, and App Store Connect key handling, read [The security of Xcode debugging in VirtualBuddy](Documentation/XcodeDebuggingSecurity.md).

## Requirements

Developer features are on when Xcode is installed, until you choose otherwise under **VirtualBuddy Settings → Developer → Enable Developer Features**. After that, VirtualBuddy keeps your choice.

The guest needs the current VirtualBuddyGuest app running in a logged-in desktop session and Apple’s Command Line Tools or Xcode installed. Build a signed arm64 macOS app with the Debug configuration and the `com.apple.security.get-task-allow` entitlement, which is added by default in debug builds with Xcode.

## Set up the Xcode scheme

With a macOS virtual machine’s window focused, choose **Guest → Set Up Xcode Debugging…**. You can also right-click the virtual machine in the VirtualBuddy library and choose **Set Up Xcode Debugging…**. In the setup sheet, choose the app’s project or workspace and its app scheme. If needed, click **Turn On** for **Custom LLDB Commands**, then click **Create Scheme**. Quit and reopen Xcode if you changed the setting. Choose the generated scheme named after your app and virtual machine with **My Mac** as the destination, then press **⌘R**.

## Debug with a coding agent

Give your agent access to both Xcode MCP and [VirtualBuddy MCP](Documentation/VMInput.md#connect-an-mcp-client). Xcode builds on the host. VirtualBuddy transfers the built app to the guest and connects the debugger. Your source stays on the host. You can leave Remote Login, shared folders and general command-line access off.

1. In **Settings → Security**, turn on **Allow MCP access**. Under **Manage Permissions…**, grant **Control** to each test virtual machine.
2. In **Settings → Developer**, turn on **Allow agents to set up Xcode debugging**. Click **Add Project Folder…** and choose a folder containing the workspace and its projects. To skip individual approvals, turn on **Allow all project folders**. Turn it off to use your saved list again.
3. If **Turn On Custom LLDB Commands** appears, click it and quit and reopen Xcode. This experimental setting affects all projects.
4. Check the [guest and signing requirements](#requirements). The latest VirtualBuddyGuest can check for Apple’s debugger before launch. Older compatible versions check at launch.

Developer and Security settings share one unlock for changes to these permissions. Authenticate once with Touch ID or your password. Closing Settings, locking Security settings, switching users or putting the display to sleep locks them again.

For example, ask your agent to “Reproduce the settings window bug on macOS 27, fix it, and repeat the same steps on macOS 26 and 27.” The agent can discover the guest builds and prepare a scheme for each approved combination. [Device registration and signing](#provisioning-and-device-registration) can still require your attention.

Choose folders containing only projects you trust. [Approve the agent](Documentation/VMInput.md#approve-an-agent) when it first requests access. All approved agents share the same project and virtual machine permissions. Xcode can execute project scripts on your Mac, and Run arguments and environment variables can reach the guest. To withdraw access, remove a folder from the list or turn off automatic setup for all projects. VirtualBuddy leaves personal schemes in place. See [how approvals work](Documentation/XcodeDebuggingSecurity.md#automatic-setup-for-coding-agents).

### Workflow guides

VirtualBuddy publishes [three Agent Skills](Plugins/VirtualBuddy/skills) over MCP. Clients can also request the same guides with `get_workflow`. For Codex, the optional [VirtualBuddy plugin](Plugins/VirtualBuddy) packages those skills with a local `vbctl mcp` connection. Make sure `vbctl` is on the client’s PATH before using the plugin. Use one VirtualBuddy connection per client to avoid duplicate tools. Configure Xcode MCP separately.

To install the plugin from VirtualBuddy in Applications, run these commands and start a new Codex session.

```sh
codex plugin marketplace add /Applications/VirtualBuddy.app/Contents/Resources/Plugins
codex plugin add virtualbuddy@virtualbuddy-local
```

When developing VirtualBuddy, you can use the checkout’s `Plugins` directory as the marketplace instead.

## Provisioning and device registration

Apps with restricted entitlements, such as a provisioned app group, need a development profile that includes the VM. VirtualBuddy checks the app and its extensions at Run time. With automatic signing, it refreshes profiles when needed using the Xcode selected with `xcode-select` and the account signed in to Xcode. This can be a different installation from the one that ran the scheme.

Register each VM once per signing team. If registration is needed, the provisioning window shows the guest’s **Provisioning UDID**, a copy button, and a link to Apple Developer. After registering the virtual machine, click **Refresh Profiles** to continue the same Run. For manual signing, choose **Import Profiles…** and select the Apple-issued development profiles for the app and its extensions.

For one-click registration, choose **Add Team API Key…** in the provisioning window or in **VirtualBuddy Settings → Developer**. Select the downloaded `.p8` file and enter the App Store Connect issuer ID. VirtualBuddy fills in the key ID from the filename and, when opened from a Run, the signing team ID from the app. Use a **team** key with device registration permission. The key is stored in the host Mac’s Keychain and VirtualBuddy asks for Touch ID or your password before using it, so the provisioning window shows **Check Registration** first. VirtualBuddy asks before registering a virtual machine because registration uses one of the team’s Mac device slots for the membership year. [Apple’s API key permissions](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api) · [Apple’s device limits](https://developer.apple.com/help/account/devices/devices-overview/)

## Debugging symbols and performance gauges

The first run can take a while because it copies and extracts symbols for the guest’s macOS build. Manage disk usage in **VirtualBuddy Settings → Developer → Xcode Debugging Symbols**. Deployment and debugging use the VirtualBuddyGuest connection. The custom Xcode launch style is experimental and has been tested with Xcode 27.3 and macOS 27 guests.

Xcode’s Debug navigator uses the selected **My Mac** destination for its performance gauges. Those gauges can show zero or host-side readings during a VM run. Use Activity Monitor inside the VM to inspect the guest process.

## Dealing with Security & Privacy (TCC) permissions

If your app requires Full Disk Access or other permissions that are tied to your app's identifier, they may not get them when launched remotely from Xcode on the host. To check, try launching the same app directly in Finder in the VM. If it gets the permissions in that case, it means that you need to give the permission to `/Applications/VirtualBuddyGuest.app` instead, which is the launcher for your to-be-debugged app.
