# Virtual machine automation for scripts and MCP clients

VirtualBuddy offers a Model Context Protocol (MCP) server that allows agents to perform actions in virtual machines on your behalf. Those include capturing the screen of a virtual machine, moving the virtual mouse cursor, clicking, and sending keystrokes, even when other windows cover the VM or when the VM window is minimized in the Dock.

The MCP server requires macOS 15 or later. [Capturing with the window minimized](CommandLine.md#work-with-a-minimized-vm) requires your Mac to be running macOS 27 or later.

## Choose who can do what

1. Choose **VirtualBuddy > Settings** and click **Security**. Click **Unlock Settings**, then use Touch ID or enter your password.
2. Turn on **Allow MCP access** for agents, [command-line access](CommandLine.md#turn-it-on) for [scripts](CommandLine.md#wait-for-the-screen-in-scripts), or both.
3. Click **Manage Permissions**. Choose a permission for each VM, or use **Set All to** for the current library.

| Permission  | MCP clients                                                  | `vbctl` screen and input commands                            |
|-------------|--------------------------------------------------------------|--------------------------------------------------------------|
| **Off**     | Clients can’t find or use the VM.                            | No capture, screen waits, or input.                          |
| **View**    | Find the VM, check status and display settings, capture the screen, and wait for changes. | Capture the screen and wait for changes.                     |
| **Control** | Everything in View, plus keyboard and pointer input, display changes, window resizing, startup, pause, resume, and shutdown requests. | Everything in View, plus input and [`stop --yes`](CommandLine.md#shut-down-a-macos-guest). |

All approved agents share these permissions. Screen capture includes screenshots, image sequences, and silent video.

**Command-line access also allows management commands.** Any process running under your account can use `vbctl` to [configure or reset a VM](CommandLine.md), even with automation set to **Off**. Plain `stop` and `stop --wait` need only command-line access. `stop --yes` requires **Control** because it reads the screen and clicks a button.

**Default for new virtual machines** starts at **Off**. If you choose **View** or **Control**, VirtualBuddy applies it when you create or duplicate a VM, including one created from a base image, as long as MCP or command-line access is on at the time. Changing the default for new virtual machines doesn’t change the settings for your existing ones.

The **Automation** section in a VM’s configuration window can be used to change the access level for a specific VM. Control-click a VM in the library and choose **Configure**, or choose **Guest > Virtual Machine Settings** when the VM is running. Changing access level requires authenticating with Touch ID or your password.

By default, VirtualBuddy shows you what MCP clients can potentially get access to if you enable View or Control permissions and asks you to confirm the change. Selecting **Don’t show again** skips this additional confirmation step in the future.

**Avoid enabling broad access to all VMs**. An agent with Control permission can do pretty much anything that you can do in the virtual machine, including accessing signed-in accounts, shared folders, tunnels, network services, microphones, and USB devices available in the guest.

VirtualBuddyGuest can share the Clipboard with your Mac and other guests. To keep it separate, shut down the VM and deselect **Share Clipboard** in **Sharing**. For one macOS session, [start the VM with `--no-clipboard`](CommandLine.md#keep-the-clipboard-separate) before giving an agent access. Agents can check whether Clipboard sharing is on.

VirtualBuddy stores permissions in your Mac’s keychain. You can rename a VM, move it on the same volume, or reset it to its base image without losing access. Certain changes such as duplicating a VM outside of VirtualBuddy (in Finder or Terminal, for example) or moving a VM to another volume can require its permissions to be approved again before they can be used.

## Review and pause automation

Click **Automation** in the VM toolbar to audit recent events. A dot indicates recent activity, an eye indicates active observation, and a recording symbol appears during video capture.

Each entry shows when the request arrived, what it asked for, and where it came from. VirtualBuddy identifies agents by their verified name and signing team when available. It marks other agents as unverified and ignores names supplied by MCP clients. The audit history includes authorized requests even if the guest couldn’t complete them.

VirtualBuddy keeps two histories in memory for each VM so frequent status checks don’t displace input requests. Each holds up to 50 requests.

- **Actions** include input, display and window changes, starting, pausing, resuming, shutting down, and setting up Xcode.
- **Observations** include listing VMs, checking status or display settings, capturing or waiting for the screen, and checking debugging support.

The system log keeps the same details after VirtualBuddy quits. To review the last hour, run this command in Terminal.

```sh
log show --last 1h --info --predicate 'eventMessage BEGINSWITH "Automation request"'
```

Click **Pause Automation** to hide the VM from MCP, block MCP requests, and stop `vbctl` screen capture, waits, and input, including `stop --yes`. Other `vbctl` commands remain available, and actions already sent may still take effect. To end the pause, click **Resume Automation** or quit VirtualBuddy.

To disconnect clients while keeping their permissions, turn off the corresponding interface in Security settings. To revoke access to a VM, unlock Security settings, click **Manage Permissions**, then choose **Off**. **Revoke All** clears VM permissions (including VMs no longer in the library), agent approvals, and Xcode project access. It also turns off **Allow any agent** and resets the default for new VMs to **Off**.

## Approve an agent

The first time that a new agent tries to run an action using the VirtualBuddy MCP server, the app displays information about the agent and asks you to review and approve or deny access.

![](Assets/AgentPermission.webp)

- Click **Allow Once** to allow requests until the connection closes or VirtualBuddy quits.
- For an eligible signed agent, select **Always allow this agent** and click **Always Allow**. VirtualBuddy saves the approval in the macOS keychain. Updates retain access if the verified signing identifier, team, and distribution type stay the same.
- Click **Don’t Allow** if you don’t recognize the agent. VirtualBuddy automatically declines unanswered requests after a minute.

VirtualBuddy doesn’t offer the always option for shared runtimes such as Node.js or Python since they can be used to run arbitrary scripts that don’t have a verifiable code signature. Each new connection from such a runtime requires approval. The app denies access if it can’t identify which process started the request.

Unlock Security settings and click **Manage Agents** to review or remove approvals. Click the Info button next to an agent to check its developer, signing identifier, executable path, and whether access is temporary. Removing an agent stops active requests and denies future access.

Turn on **Allow any agent** to completely disable these protections, allowing any process running on your Mac to use VirtualBuddy MCP. Individual virtual machine permissions, project access, temporary pauses, and managed restrictions still apply in both modes.

A [`vbctl` reservation](CommandLine.md#reserve-a-virtual-machine) temporarily hides the VM from all MCP clients, including clients pinned to its UUID.

## Connect an MCP client

In Security settings, click **Copy MCP Configuration** and add the server to your client’s configuration. The command uses the app’s actual location. For VirtualBuddy in the Applications folder, use this configuration.

```json
{
  "mcpServers": {
    "virtualbuddy": {
      "command": "/Applications/VirtualBuddy.app/Contents/MacOS/vbctl",
      "args": ["mcp"]
    }
  }
}
```

Have your client start `vbctl mcp` directly over standard input and output. The first tool call can open VirtualBuddy in the background. Add `--no-launch` to require a running app. Restart MCP connections after updating VirtualBuddy.

To limit a connection to one VM, set `"args": ["mcp", "--vm", "<uuid>"]`, replacing `<uuid>` with the VM’s UUID. This doesn’t grant the agent any additional permissions.

## What agents can do with VirtualBuddy MCP

You can ask an agent to reproduce a problem or compare how an app works on different versions of macOS. For example, “Open the app’s settings on macOS 26 and 27. Take a screenshot of each window and tell me if any labels are cut off.”

With **View** permission, an agent can find the VMs you’ve made available and check their status, operating system versions, and display settings. It can also check whether VirtualBuddyGuest is connected and whether Clipboard sharing is on.

The agent can wait for the screen to be ready for input or for an animation to finish. It can take screenshots, review a sequence of images to see what changed, or record up to 10 seconds of silent video.

With **Control** permission, the agent can also interact with the VM on your behalf.

- **Manage a session.** The agent can start a VM, restore a saved session, pause or resume the VM, and request a shutdown. You may need to log in or confirm the shutdown in the VM.
- **Use apps.** The agent can type text, use keyboard shortcuts, move the pointer, click, drag, and scroll. It can check the screen after each action.
- **Test different display sizes.** The agent can resize the VM window on your Mac or change the VM’s resolution and automatic resizing settings. In a macOS VM, it can also change the pixel density. Display settings persist across restarts.
- **Debug a Mac app.** If you [set up Xcode debugging](../README-Developers.md#debug-with-a-coding-agent), the agent can check your project and VM, create or reuse a personal Xcode scheme, and use Xcode MCP to run and debug your app in the VM.

## Limitations and troubleshooting

If a screenshot is black during startup, make sure the window is not minimized by restoring it from the Dock. Wait for the guest and try again. A virtual trackpad supports screen coordinates and wheel scrolling. VirtualBuddy doesn’t support multifinger gestures, holding keys between requests, arbitrary Unicode input, running without a window, or inspecting the accessibility tree.
