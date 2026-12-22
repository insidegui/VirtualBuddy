# The security of Xcode debugging in VirtualBuddy

When you [set up Xcode debugging](../README-Developers.md#set-up-the-xcode-scheme), you approve a particular app target and virtual machine (VM) on your Mac. Xcode builds the app locally. The guest receives a signed build and the arguments and environment variables you’ve selected for the run in Xcode’s scheme settings.

Your source files can stay on your Mac. The debugger connects through the VM’s virtual hardware, so you can leave Remote Login and shared folders off. If the app requires a development profile, you can register the VM yourself or [use an App Store Connect team key](#using-an-app-store-connect-key).

## What creating a scheme authorizes

Click **Create Scheme** to save a personal scheme and approve its destination. Your team’s shared scheme stays unchanged. If you also click **Turn On** next to **Custom LLDB Commands**, that experimental Xcode setting applies to all projects after you quit and reopen Xcode.

VirtualBuddy [copies the selected scheme](../Packages/MacDebugHost/Sources/MacDebugHost/DebugScheme.swift) or creates one from the app target if Xcode generates schemes automatically. It writes the copy under `xcuserdata` in the project or workspace. The Run action invokes the `vbdebug` helper and tells LLDB to load a Python module included with VirtualBuddy. Both paths use links in your Application Support folder. VirtualBuddy refreshes the links if it’s moved or updated.

During setup, VirtualBuddy reads scheme and workspace XML with external entity loading off. It writes the scheme atomically and replaces a file of the same name only if its VirtualBuddy binding already specifies the same VM and target.

The scheme contains an identifier. The [approval record](../Packages/MacDebugHost/Sources/MacDebugHost/DebugBindings.swift) lives in your login keychain on the host. VirtualBuddy uses HMAC-SHA256 and a 256-bit key in the keychain to authenticate the scheme identifier, destination UUID, target identifier, original scheme location, and record version.

When the helper requests a run, VirtualBuddy verifies the record and [selects the destination](../VirtualUI/Source/Session/VirtualMachineSessionUIManager.swift) using the UUID in that record. Exactly one VM in the library must match. You can rename the scheme without losing approval. Editing the VM name or UUID in the XML can’t redirect a run to another VM.

## Automatic setup for coding agents

[Automatic setup](../README-Developers.md#debug-with-a-coding-agent) is off by default. Approve only projects you trust. Xcode can execute project code on your Mac, including build scripts.

Developer and Security settings share an unlock session. Closing Settings, clicking **Lock**, switching users, or putting the display to sleep ends it. VirtualBuddy stores your choice, folder policy, approved folder identities, and automation permissions in the host keychain. MCP clients and `vbctl` can’t change permissions, turn on Custom LLDB Commands, or authorize device registration.

By default, each workspace and its projects must be in one approved folder. VirtualBuddy checks the folder’s identity so a replacement folder doesn’t inherit approval. **Allow all project folders** includes any accessible Xcode project, even if a workspace references projects in different folders.

Before creating a scheme, VirtualBuddy checks [agent approval](VMInput.md#approve-an-agent), MCP access, Control permission, developer settings, managed restrictions, and project access. With either folder policy, it rejects symbolic links in the project path and checks the destination folder’s identity before writing. An exclusive write under `xcuserdata` leaves conflicting files intact. Only the host generates a new binding identifier. The authenticated record includes the original scheme name and whether you or an agent requested setup.

Removing an agent blocks its MCP requests. Xcode uses a separate debugger connection for existing schemes. An automatic run requires the original personal schemes folder, the matching target, and continued permission. Removing project access, turning off automatic setup, revoking Control, or pausing automation cancels automated debugging for the affected VM. Manual approvals keep their original rules.

Automation history records the operation without project paths, arguments, or debugger output.

## From Xcode to the guest

| Connection | Data exchanged | How VirtualBuddy checks the connection |
| --- | --- | --- |
| Scheme helper and VirtualBuddy | Build locations, selected Run options, and launch details | Both processes check the local account and each other’s code signature. |
| VirtualBuddy and VirtualBuddyGuest | The host sends requests and the app archive. The guest returns requested system images and its provisioning device identifier (UDID) when needed. | The host opens the selected VM’s Virtio socket device. The guest associates each operation with the current session and run. |
| LLDB and the guest debugger | Breakpoints, memory inspection, and other debugger traffic | LLDB connects to a Unix socket for this run and account. VirtualBuddy relays traffic over a dedicated Virtio connection. The guest checks the host’s Virtio context ID. The host checks the run UUID returned by the guest. |

The [host broker](../Packages/MacDebugHost/Sources/MacDebugHost/DebugBroker.swift) creates Unix sockets with mode `0600`. It verifies that the current account owns the enclosing folder and has exclusive access. Before exchanging build information, the broker and helper use kernel audit tokens from macOS to [verify each other](../Packages/MacDebugProtocol/Sources/MacDebugProtocol/DebugPeer.swift) against VirtualBuddy’s designated code-signing requirement. The broker accepts up to 16 simultaneous clients and gives each 10 seconds to send a request.

The helper checks that Xcode built a Mac app with an executable inside it. The broker checks the absolute local paths and verifies that the executable is inside the standardized bundle path.

The helper expands named Xcode build settings in the [Run arguments and environment variables](../Packages/MacDebugHost/Sources/MacDebugHost/DebugSchemeOptions.swift). The [guest passes the values to Apple’s debugger](../Packages/MacDebugTarget/Sources/MacDebugTarget/TargetDebugRun.swift), placing the app executable and its arguments after the debugger’s end-of-options marker. Paths with spaces and literal shell characters reach the app as data.

VirtualBuddy can start or resume the approved VM. It waits for VirtualBuddyGuest to run in a logged-in desktop session and allows one active debug run per VM. Each transfer identifies its session, operation, and debugging purpose. The receiver chooses the destination for each expected transfer. The [guest debugging service](../VirtualWormhole/Source/Services/Debugging/DebugGuestService.swift) waits for the entire archive before opening it.

## Preserving the app’s signing identity

A provisioning profile authorizes a signed app to use particular capabilities, such as App Groups or CloudKit. The app and its extensions can have separate profiles. VirtualBuddy checks the built product for regular profile files and skips folders reached through symbolic links.

If it finds no embedded profiles, VirtualBuddy skips host provisioning. Otherwise, it requests the provisioning UDID from System Information in the guest and checks that each profile is current and covers that Mac.

For a replacement, VirtualBuddy checks its cache and Xcode’s profile folders. You can also click **Import Profiles**. Regardless of the source, [each profile must match](../Packages/MacDebugHost/Sources/MacDebugHost/DevelopmentProfile.swift) the device, Mac platform, team, signing certificate, app identifier, and restricted entitlements of the component. VirtualBuddy checks expiration and the CMS signature, evaluates the certificate chain against Apple roots, and requires the signer’s Mac provisioning profile signing extension.

With automatic signing enabled for a target in Xcode, VirtualBuddy can ask it to refresh missing profiles. It exports a temporary archive using the debugging export method and `-allowProvisioningUpdates`. It runs `/usr/bin/xcodebuild` with a fixed system search path and a limited environment that excludes the scheme’s `DEVELOPER_DIR`. Provisioning uses the Xcode installation selected by `xcode-select` and the account you use in Xcode.

VirtualBuddy [re-signs a temporary copy](../Packages/MacDebugHost/Sources/MacDebugHost/DebugProvisioning.swift) on your Mac. Before replacing a profile, it compares the copy with the profile bytes and code hash it inspected. It signs affected components from the inside out with their original identities, checks identifiers and entitlements, and verifies the complete signature across nested code and all architectures. If an incremental build changed only the sealed profile, VirtualBuddy can reseal the copy. Other signature damage requires a fresh build.

The guest receives the signed app and embedded profiles. [Before installing the app](../Packages/MacDebugTarget/Sources/MacDebugTarget/TargetDebugTools.swift), the guest checks that the archive contains one top-level app with an arm64 executable inside its bundle. It checks the minimum macOS version, validates the signature and nested code, and requires `com.apple.security.get-task-allow` to be true in the signed entitlements. The guest’s `/usr/bin/profiles` validates each embedded profile. The guest then installs the app under the current account’s Application Support folder, atomically replacing any earlier build at that location.

VirtualBuddyGuest finds `debugserver` in the guest’s Command Line Tools or Xcode installation and verifies its Apple signature. It passes the connected file descriptor and validated executable to `debugserver`. The host uses VirtualBuddy’s existing [virtualization entitlement](../VirtualBuddy/Config/Entitlements/VirtualBuddy.entitlements).

## Using an App Store Connect key

If your VM needs registration, the [provisioning window](../VirtualUI/Source/Library/XcodeProvisioningController.swift) shows its UDID, the signing team, and the affected bundle identifiers. Copy the UDID to register in Apple Developer, or import the team’s P-256 `.p8` key, key ID, and issuer ID. The [role assigned by your team](https://developer.apple.com/documentation/appstoreconnectapi/creating-api-keys-for-app-store-connect-api) determines the key’s permissions. VirtualBuddy uses it only for device lookup and registration.

VirtualBuddy [stores one credential per team](../Packages/AppStoreConnectDevices/Sources/AppStoreConnectDevices/DeviceRegistrationKeys.swift) in its app access group in the host’s data protection keychain. The credential stays on that Mac and is available only while the Mac is unlocked (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`). Reading it also requires user presence confirmed via Touch ID or password. A separate item lets Settings list the team without reading the private key.

When you click **Check Registration**, macOS asks for Touch ID or your password. One authentication covers the lookup and any registration you confirm in that window.

For each request, the [registration client](../Packages/AppStoreConnectDevices/Sources/AppStoreConnectDevices/MacDeviceRegistration.swift) uses the private key on your Mac to sign a JSON Web Token with ES256. The token includes the issuer and key ID, names App Store Connect as its audience, and expires after five minutes. The client sends the token as a bearer credential over HTTPS to `api.appstoreconnect.apple.com/v1/devices`. It uses an ephemeral URL session with automatic cookies and credential storage off and refuses HTTP redirects.

VirtualBuddy looks up the exact UDID and Mac platform. If Apple has no match, **Register Virtual Machine** asks you to confirm the VM name and signing team before using one of the [team’s Mac device slots](https://developer.apple.com/help/account/devices/devices-overview/) for the membership year. VirtualBuddy checks again before sending the name, UDID, and platform to Apple. It verifies the platform and UDID in the response. Ask a team administrator about disabled registrations.

**Remove Key** in Developer settings deletes the local credential and team marker. To revoke the key for the whole team, use App Store Connect.

## Preparing system symbols on the host

LLDB needs system libraries that match the guest build to display stack frames inside macOS frameworks. If there’s no matching [symbol cache](../Packages/MacDebugHost/Sources/MacDebugHost/DebugSymbolCache.swift), VirtualBuddy requests the guest’s dynamic loader (`dyld`) and shared cache files. It validates the manifest’s architecture, names, file count, and sizes, then checks available disk space. It verifies each transfer’s byte count and compares the primary cache header’s UUID with the manifest.

A separate helper extracts the libraries in a sandbox that denies access by default. In addition to macOS system rules, the sandbox grants read access to the code and staged images needed for extraction, limits writes to the output folder, and denies XPC service lookups. The helper verifies the Apple signature and identifier (`com.apple.dsc_extractor`) of Xcode’s extractor before loading it.

VirtualBuddy accepts only regular files and folders in the extracted contents. It installs the standalone guest loader and checks for the expected system library before making the cache available. It discards incomplete results. VMs with the same macOS build, architecture, and cache UUID can reuse symbols.

In Developer settings, **Debugging symbols** shows how much space each entry uses. Click **Delete** if you no longer need the symbols for a specific build of macOS.

## Ending a run and controlling future access

[LLDB claims launch details](../Packages/MacDebugHost/Sources/MacDebugHost/Resources/mac_debug.py) by renaming a file in the private runtime folder. It accepts details up to 90 seconds old and deletes the file after reading it. The relay also waits up to 90 seconds for a connection from the same account and removes its socket name once connected.

When the debugger disconnects, VirtualBuddy closes the relay and releases the run. The [guest](../VirtualWormhole/Source/Services/Debugging/DebugVirtioSocket.swift) stops its debugger and removes temporary files after outstanding transfers finish. The validated app stays installed in the guest account’s debugging folder for the next run.

If Xcode is installed, VirtualBuddy turns on developer features by default. To block new runs, turn off **Enable developer features** in Developer settings. VirtualBuddy remembers your choice and closes the host broker’s listener. It checks the setting when accepting a run and again before requesting launch. The setting also controls scheme creation, saving team keys, device lookup, and registration.

Administrators can [lock developer features off](ManagedPreferences.md) by setting `DisableDeveloperFeatures` to `true` in the `codes.rambo.VirtualBuddy` domain. This blocks new runs even from previously approved schemes. Attached sessions can finish.