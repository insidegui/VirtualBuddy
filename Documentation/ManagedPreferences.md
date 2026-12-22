# Managed preferences

Use a mobile device management (MDM) configuration profile to restrict VirtualBuddy on managed Macs. Put the settings in a custom settings payload for the preference domain `codes.rambo.VirtualBuddy`. For a custom build, use its bundle identifier.

In VirtualBuddy, choose **VirtualBuddy > Settings**, click **Virtualization**, then click **Managed Preferences**. You can export the app’s reference as Markdown or save a ProfileManifests-compatible property list for your management tool. The manifest describes the available preferences.

All `Disable…` keys take a property-list Boolean. Set a key to `true` to apply the restriction. A missing key, `false`, or a value of the wrong type (including a string or integer) leaves that restriction off. VirtualBuddy keeps the user’s saved settings while a restriction applies. [Service tunnel lists](#restrict-service-tunnels) and the [minimum review level](#require-service-tunnels-to-be-reviewed) handle invalid values differently.

## Disable shared folders

```xml
<key>DisableSharedFolders</key>
<true/>
```

This setting applies to all macOS and Linux virtual machines (VMs). It locks the shared folder controls and blocks attempts to add or change folders, including while a VM is running.

When the policy takes effect, VirtualBuddy disconnects shared folders from running VMs. It also checks the policy before and after each start or resume. Saved folder mappings stay intact. Removing the restriction restores sharing.

Rosetta for Linux uses a separate share for Apple’s translation software and stays available. Clipboard sharing, USB passthrough, and networking have separate settings.

To check enforcement in Console, filter for the `codes.rambo.VirtualCore` subsystem. The `ManagedPreferences` category covers configuration and attempts to add folders. The `VMInstance` category covers disconnections in running VMs.

## Disable developer features

```xml
<key>DisableDeveloperFeatures</key>
<true/>
```

This locks **Enable developer features** off in Developer settings, even on Macs with Xcode installed. VirtualBuddy hides **Set Up Xcode Debugging** and blocks new runs from existing schemes. Attached sessions can finish, and users can still delete cached symbols.

## Disable command-line access

```xml
<key>DisableCommandLineAccess</key>
<true/>
```

This setting blocks [`vbctl`](CommandLine.md) and locks both **Allow vbctl to control VirtualBuddy** and **Allow MCP access** off in Security settings. VirtualBuddy closes both sockets and cancels outstanding requests. Actions already sent to a VM may still take effect. Deep links still work.

## Disable MCP access

```xml
<key>DisableMCPAccess</key>
<true/>
```

Use this key to disconnect [MCP clients](VMInput.md) and lock **Allow MCP access** off while leaving command-line access and script permissions unchanged.

## Restrict service tunnels

[Service tunnels](ServiceTunnels.md) forward loopback TCP ports and Unix sockets between the host Mac and a macOS guest. To block all tunnels, use this setting.

```xml
<key>DisableServiceTunnels</key>
<true/>
```

For narrower restrictions, combine the keys that apply to your deployment.

| Boolean preference | What it blocks |
| --- | --- |
| `DisableServiceTunnelsToHostServices` | Connections from VMs to services on the host. |
| `DisableServiceTunnelsToGuestServices` | Connections from the host to services in VMs. |
| `DisableServiceTunnelUnixSockets` | Tunnels with a Unix socket at either end. |
| `DisableServiceTunnelTCPPorts` | Tunnels with a TCP port at either end. |
| `DisableServiceTunnelRequests` | Requests from guests. Users can still add tunnels in VM settings on the host. |

To restrict individual ports or sockets, supply arrays of **host** addresses. The lists cover both host services and addresses where the host listens for connections. They don’t restrict addresses inside guests.

| Preference | Effect |
| --- | --- |
| `ServiceTunnelAllowedHostPorts` | Allows only the listed TCP ports. |
| `ServiceTunnelDeniedHostPorts` | Blocks the listed TCP ports. |
| `ServiceTunnelAllowedHostSocketPaths` | Allows only the listed socket paths. |
| `ServiceTunnelDeniedHostSocketPaths` | Blocks the listed socket paths. |

Enter a port as a string or integer (`8080`) and a range as a string (`8000-8099`). Use a socket’s full path, or end a folder path with a slash to include everything in the folder. A leading `~` means the home folder of the person running VirtualBuddy. VirtualBuddy resolves symbolic links before comparing paths, so `/tmp/agent.sock` and `/private/tmp/agent.sock` match the same rule.

A denied entry takes precedence over an allowed entry. Omitting a list imposes no restriction. An empty allowed list blocks every address of that type. If the value isn’t an array or any entry is invalid, VirtualBuddy blocks all host ports or all host socket paths, depending on the list.

This example limits host TCP ports to `5432` and `8000` through `8099` and blocks access to sockets in the user’s SSH folder.

```xml
<key>ServiceTunnelAllowedHostPorts</key>
<array>
    <string>5432</string>
    <string>8000-8099</string>
</array>
<key>ServiceTunnelDeniedHostSocketPaths</key>
<array>
    <string>~/.ssh/</string>
</array>
```

VirtualBuddy stops blocked tunnels and closes their connections as soon as it detects a policy change. They appear as **Blocked** in VM settings and keep their approvals. When the restriction ends, eligible tunnels restart without restarting the VM.

Users can’t add a blocked tunnel in settings. VirtualBuddy rejects requests for blocked tunnels without displaying them and tells the guest only that the organization doesn’t allow the tunnel.

### Require service tunnels to be reviewed

`ServiceTunnelMinimumReviewLevel` sets the least restrictive choice available under **Tunnel review** in Security settings. Users can always choose stricter review.

| String | Minimum review |
| --- | --- |
| `EveryChange` | Review each guest request and each saved tunnel without approval for that VM on this Mac. This is VirtualBuddy’s default. |
| `NewTunnels` | Approve a host port or socket once per direction. Any VM can then use it in that direction. |
| `Never` | Let users skip review. This has the same effect as omitting the key. |

```xml
<key>ServiceTunnelMinimumReviewLevel</key>
<string>EveryChange</string>
```

VirtualBuddy ignores a saved choice below the minimum and stops tunnels that now need approval until someone reviews them. An unrecognized value requires review of every change.

## Device and account restrictions

| Boolean preference | Effect |
| --- | --- |
| `DisableGuestApp` | Omits the Guest installer disk at startup. Installed copies of VirtualBuddyGuest can still run and communicate with the host. |
| `DisableUSBPassthrough` | Blocks automatic and manual attachment and disconnects attached host devices. Emulated USB devices still work. |
| `DisableBridgedNetworking` | Disconnects bridged adapters and prevents reconnection. Users can select NAT. |
| `DisableMicrophoneInput` | Supplies silence at startup. Sound output still works. |
| `DisableProvisioningRemoteLogin` | Prevents VirtualBuddy from turning on Remote Login (SSH) when creating a macOS guest account. |
| `DisableProvisioningAutomaticLogin` | Prevents VirtualBuddy from turning on automatic login when creating a macOS guest account. |

The account restrictions leave existing accounts alone. Users can still change login settings inside the guest. If you remove the restriction before VirtualBuddy creates the account, it uses the saved selection.

Shut down and start the VM to apply Guest disk and microphone restrictions. A running VM keeps its audio configuration until shutdown. You can’t resume a session that needs a disk or microphone the policy now blocks. To start under the new policy, discard the saved session. **You’ll lose any unsaved work in that session.**

If VirtualBuddy can’t disconnect a USB device, it logs the failure and displays it in the USB Devices menu. You can disconnect the device there manually. To restore all saved selections, remove the profile and restart the VMs.

### Generate a signed test profile

Run this command from the repository root.

```sh
./Scripts/generate_restricted_profile.swift /tmp/VirtualBuddy-Restricted.mobileconfig
```

The script sets all Boolean restrictions to `true` in a systemwide [managed preferences payload](https://developer.apple.com/documentation/devicemanagement/managedpreferences). It signs the profile with SHA-256 CMS and verifies the signature and payload before writing a new file.

The script tries valid, trusted signing identities in keychain search order until one succeeds. Each needs a certificate and its private key. macOS may ask for permission to use it. If no identity can sign the profile, the script stops.

Install the profile in System Settings or through MDM, then remove it after testing. For the profile to appear as verified, the test Mac must trust the certificate.

### Local defaults

To test locally, set a default in the running app’s preference domain. For the production build, use this command.

```sh
defaults write codes.rambo.VirtualBuddy DisableSharedFolders -bool true
```

Remove the override after testing.

```sh
defaults delete codes.rambo.VirtualBuddy DisableSharedFolders
```

An MDM-enforced value takes precedence over local defaults.
