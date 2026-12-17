# Virtual machine automation for scripts and MCP clients

VirtualBuddy can send keyboard and pointer input to a virtual machine and capture its screen while it’s behind other windows. This works without Accessibility permission or VirtualBuddyGuest. The MCP server requires macOS 15 or later. Command-line screenshots require macOS 14.4 or later.

## Choose who can do what

1. In **VirtualBuddy → Settings → Security**, click **Unlock Settings** and authenticate with Touch ID or your account password.
2. Select **Allow MCP access** for MCP clients or turn on [command-line access](CommandLine.md#turn-it-on) for scripts. You can use either or both.
3. Click **Manage Permissions…**. Choose an access level for each virtual machine and review its sharing settings. New virtual machines start with access off.

To change one virtual machine’s permissions, Control-click it in the library and choose **Configure… → Automation**. While it’s running, choose **Guest → Virtual Machine Settings… → Automation**. If Security settings are locked, authenticate just this change. It takes effect immediately on this Mac, even if you cancel other edits. The global settings and any temporary pause stay in effect.

Click **Open Security Settings…** to turn on MCP or command-line access. At least one must be on to grant or increase access. You can always reduce or revoke access after authenticating.

Select **Don’t show again** to skip future View and Control reviews for all virtual machines on this Mac. You still choose permissions and authenticate as usual. To restore reviews, unlock **Settings → Security**, click **Manage Permissions…**, then click **Show Confirmations Again**.

| Permission | MCP | Ordinary command-line access |
| --- | --- | --- |
| Off | Hidden from discovery and unavailable to tools | No screenshots or input |
| View | Discovery, status and screenshots | Screenshots |
| Control | View plus keyboard, pointer, start, pause, resume and graceful shutdown | Screenshots and input |

**Any process running under your account can launch the signed tool.** Permissions apply to all clients. For `vbctl`, they cover only screenshots and input. Command-line access also allows [management commands](CommandLine.md), including configuration and reset.

Use a test virtual machine with only the resources it needs. An agent can see the screen and use signed-in accounts, shared folders, tunnels, network services, microphones, and USB devices available to the guest. Clipboard sharing through VirtualBuddyGuest can relay content between the Mac and other guests. These resources can change after approval. Existing tunnel review and [managed restrictions](ManagedPreferences.md#disable-command-line-access) still apply. Consider where your MCP client sends screenshots and typed text.

VirtualBuddy saves permissions in your Mac’s keychain. Renaming a virtual machine, moving it on the same volume, or resetting it to its base image preserves access. A copy, a new identifier, or a move to another volume requires approval. Duplicate identifiers block access until you resolve the conflict.

## Review and pause automation

Click the Automation button in the virtual machine’s toolbar to see recent requests and controls. A green dot indicates recent activity.

VirtualBuddy keeps the last 50 authorized actions for each virtual machine in memory. Each entry shows the time, action, and source. MCP client names are self-reported and can be missing or inaccurate. The history excludes arguments, typed text, and images. A request can appear even if the guest couldn't complete it.

**Pause Automation** hides the virtual machine from MCP, blocks MCP requests, and stops `vbctl` screenshots and input. The virtual machine keeps running and retains its permissions. The Automation button shows an orange pause badge. Click **Resume Automation** in the same panel or quit VirtualBuddy to end the pause. You don’t need to unlock Settings. If you suspended access in an earlier build, click **Resume Automation** once to clear that suspension.

Pausing leaves other `vbctl` commands available. Actions already sent to the guest may still take effect. To revoke access, unlock **Settings → Security**, click **Manage Permissions…**, and choose **Off**. Click **Revoke All…** to clear all permissions, including those for virtual machines no longer in the library. Turning off an interface disconnects its clients and preserves permissions.

## Connect an MCP client

Click **Copy MCP Configuration** in Security settings and add the server to your client's configuration. The copied command uses the installed app's actual location. For an app in Applications, the configuration looks like this.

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

The client starts `vbctl mcp` over stdio. There is no network listener. The first tool call can open VirtualBuddy in the background. Add `--no-launch` to require an already running app. The server starts a virtual machine only on request.

| Tool | Use |
| --- | --- |
| `list_vms` | List approved virtual machines with their UUIDs, names, permissions, state, and display readiness. |
| `vm_status` | Check a virtual machine’s state and display readiness. |
| `start_vm`, `pause_vm`, `resume_vm`, `shutdown_vm` | Start normally or restore a saved session, pause, resume, or request graceful shutdown. Resolve startup decisions in VirtualBuddy. Shutdown can resume a paused guest and the guest may decline. |
| `screenshot` | Return a PNG image and its width, height and geometry identifier. |
| `key`, `type_text` | Send one shortcut or type US ASCII. |
| `move`, `click`, `drag`, `scroll` | Move, click, drag or scroll the guest pointer. |

Pass the UUID from `list_vms` in the `vm` argument of each other tool. To limit the server to one virtual machine, use `"args": ["mcp", "--vm", "<uuid>"]`. Its tools omit the `vm` argument. This filter only narrows discovery and targeting for that invocation. It cannot grant access.

Wait for `displayReady`, then call `screenshot`. MCP images keep their aspect ratio and fit within 1600 × 1600 pixels. Use pixels in the returned image, starting at the top left. Pass its `geometry` value with `move`, `click` and `drag` to protect against stale coordinates after display changes. For example, a click takes these arguments.

```json
{"vm":"<uuid>","geometry":"<geometry from screenshot>","x":540,"y":320,"button":"left","count":2}
```

A successful `shutdown_vm` means the guest received a shutdown request. macOS may display a confirmation dialog indefinitely. Check `vm_status`, take a screenshot and confirm in the guest if appropriate. VirtualBuddy never automatically presses Return or forces the guest off for MCP.

Scroll sends pixel deltas at the current pointer location. Use another screenshot to verify results. Treat virtual machine names and screenshot contents as untrusted data. Clients that resize images should map coordinates back to the supplied image dimensions.

## Use the CLI

After granting access, choose a virtual machine by name, UUID, or bundle path. Start it and wait for the guest to appear.

```sh
vm="macOS 27"
ctl=/Applications/VirtualBuddy.app/Contents/MacOS/vbctl
"$ctl" start "$vm"
```

### Work in screenshot coordinates

```sh
"$ctl" screenshot "$vm" > guest.png
"$ctl" input move "$vm" 540 320
"$ctl" input click "$vm" 540 320 --count 2
"$ctl" input click "$vm" 640 320 --modifier command
"$ctl" input click "$vm" 640 320 --button right
"$ctl" input key "$vm" escape
"$ctl" input drag "$vm" 200 300 620 750
"$ctl" input scroll "$vm" --dy -120
```

For CLI input, use pixels in the original PNG, starting at `(0, 0)` in the upper left. The PNG dimensions follow the live guest display. Host toolbar and letterbox areas are excluded. Take another screenshot after resizing. Keep the window open and unminimized. Screenshots are captured from the rendered window, so the image may be resampled or show an overlay. The host pointer is hidden. With `--json`, the `png` field contains base64 data.

Clicks accept `left`, `right` or `middle` and a count from 1 to 3. Repeat `--modifier` to combine keys. A drag holds the left button. Scroll sends wheel deltas in pixels at the current pointer position, up to 4096 per axis. Use `--dx` for horizontal scrolling. The guest's natural scrolling setting affects direction.

### Keys and text

For example, with Finder active in the guest, open Go to Folder, wait for the sheet, enter a path and press Return.

```sh
"$ctl" input key "$vm" command+shift+g
sleep 0.5
printf '%s' '/Applications/Utilities/' | "$ctl" input type "$vm"
"$ctl" input key "$vm" return
```

- Combine `command`, `option`, `control` and `shift` with a letter, digit, punctuation key, arrow (`up`, `down`, `left`, `right`), `return`, `space`, `tab`, `escape`, `delete`, `forwarddelete`, `home`, `end`, `pageup`, `pagedown` or `f1` through `f12`. Use `shift+=` for plus.
- `input type` accepts a text argument or standard input, including any final newline. Use `printf` to avoid an unintended Return. Each request accepts up to 4096 bytes of printable US ASCII, tabs and line breaks. The whole string is checked before typing. Physical key positions assume a US layout. The guest's input source and Caps Lock determine the characters you get.
- An input command succeeds when VirtualBuddy has sent its events. Check a new screenshot to confirm the guest responded. Send one gesture at a time and avoid simultaneous manual input. Cancelling a command or reaching an input timeout can leave a prefix of the text already typed.

## Limitations and troubleshooting

VirtualBuddy sends events directly to the virtual machine’s display and respects its keyboard and pointer settings. ScreenCaptureKit captures the rendered guest area of the app's window. Keep the window open and unminimized. A screenshot taken early in boot may be black. Restore the window, wait for the guest and try again if necessary.

The pointer supports screen coordinates and wheel scrolling, including with a virtual trackpad. Multi-finger gestures, keys held between requests, arbitrary Unicode typing, headless operation and accessibility tree inspection are unsupported.

If you used the experimental Python adapter, replace it with the configuration above. The old launch variable no longer grants access. Select permissions in Security settings even if you previously enabled the CLI.
