# VM automation for scripts and MCP clients

VirtualBuddy can send keyboard and pointer events directly to a VM and take screenshots from its window. The VM can stay behind other apps. Neither the host nor the guest needs Accessibility permission, and the guest doesn't need VirtualBuddyGuest. The native MCP server requires macOS 15 or later. CLI screenshots require macOS 14.4 or later.

## Choose who can do what

1. In **VirtualBuddy → Settings → Security**, click **Unlock Settings** and authenticate with Touch ID or your account password.
2. Enable **Allow MCP access** for MCP clients or [command-line access](CommandLine.md#turn-it-on) for ordinary scripts. These switches are independent. Leave command-line access off if you only need MCP.
3. Click **VM Permissions…**. Choose an access level for each VM you want to use and review its sharing settings. New VMs start with access off.

You can also change this permission under **Automation** in an individual VM’s settings. Right-click a VM in the library and choose **Configure…**, or choose **Guest → Virtual Machine Settings…** while it’s running. If Security settings are locked, authenticate just this change with Touch ID or your password. It takes effect immediately on this Mac, even if you cancel other configuration edits. The app-wide switches and any temporary pause stay in effect.

When an interface is off, **Open Security Settings…** takes you to its switch. At least one interface must be enabled before you can grant or increase access. You can always reduce or revoke an existing permission after authenticating.

The review sheet shows which resources the VM can reach. Select **Don’t show again** when approving a change to skip future reviews for both View and Control on this Mac. You still choose each VM’s permission and authenticate as usual. To bring the sheet back, unlock **Settings → Security**, click **VM Permissions…** and choose **Show Confirmations Again**.

| Permission | MCP | Ordinary command-line access |
| --- | --- | --- |
| Off | Hidden from discovery and unavailable to tools | No screenshots or input |
| View | Discovery, status and screenshots | Screenshots |
| Control | View plus keyboard, pointer, start, pause, resume and graceful shutdown | Screenshots and input |

**Any process running as you can launch the signed tool.** Permissions apply to all clients of the enabled interfaces. The VM permissions only restrict screenshots and input for ordinary CLI users. Enabling ordinary command-line access also gives those users [broader management capabilities](CommandLine.md), including configuration and reset.

Use a dedicated test VM with only the resources it needs. An agent can read screens, operate logged-in accounts and interact with resources available to the guest, including shared folders, tunnels, network services, microphones and USB devices. Clipboard sharing through VirtualBuddyGuest can relay content between the Mac and other guests. These resources can change after approval. Existing tunnel review and [managed restrictions](ManagedPreferences.md#disable-command-line-access) still apply. Consider where your MCP client sends screenshots and typed text.

Grants persist on this Mac in the host Keychain. Renaming a VM or moving its bundle on the same volume preserves access. A copy, a new identifier or a move to another volume requires approval. A duplicate identifier blocks access until resolved. Resetting a linked VM in place preserves the grant.

## Review and pause automation

Click the terminal button in the VM toolbar to see recent activity, pause or resume automation. A green dot indicates recent activity.

VirtualBuddy keeps the last 50 authorized actions for each VM in memory. Each entry shows the time, action, and source. MCP client names are self-reported and can be missing or inaccurate. The history excludes arguments, typed text and images. A request can appear even if the guest couldn't complete it.

**Pause Automation** hides this VM from MCP and blocks MCP operations and ordinary `vbctl` screenshots and input. It leaves the VM running and keeps its approved permission. The terminal button shows an orange pause badge. Choose **Resume Automation** in the same panel to allow requests again without unlocking Settings. New pauses last until you resume or quit VirtualBuddy. If you suspended access with an earlier build, choose Resume Automation once to clear that suspension.

Pausing leaves ordinary CLI management commands available. An action already sent to the guest may still take effect. For lasting revocation, unlock **VM Permissions** and choose **Off**, or **Revoke All** to clear even grants for missing machines. Turning off an interface disconnects its clients and preserves grants.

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

The client starts `vbctl mcp` over stdio. There is no network listener. The first tool call can open VirtualBuddy in the background. Add `--no-launch` to require an already running app. The server starts a VM only on an explicit request.

| Tool | Use |
| --- | --- |
| `list_vms` | Discover approved VM UUIDs, names, permissions, state and display readiness. |
| `vm_status` | Check state and readiness for a single VM. |
| `start_vm`, `pause_vm`, `resume_vm`, `shutdown_vm` | Start normally or restore a saved session, pause, resume, or request graceful shutdown. Resolve startup decisions in VirtualBuddy. Shutdown can resume a paused guest and the guest may decline. |
| `screenshot` | Return a PNG image and its width, height and geometry identifier. |
| `key`, `type_text` | Send one shortcut or type US ASCII. |
| `move`, `click`, `drag`, `scroll` | Move, click, drag or scroll the guest pointer. |

Pass the UUID from `list_vms` in the `vm` argument of each other tool. For a server dedicated to one VM, use `"args": ["mcp", "--vm", "<uuid>"]`. Its tools omit the `vm` argument. This filter only narrows discovery and targeting for that invocation. It cannot grant access.

Wait for `displayReady`, then call `screenshot`. MCP images keep their aspect ratio and fit within 1600 × 1600 pixels. Use pixels in the returned image, starting at the top left. Pass its `geometry` value with `move`, `click` and `drag` to protect against stale coordinates after display changes. For example, a click takes these arguments.

```json
{"vm":"<uuid>","geometry":"<geometry from screenshot>","x":540,"y":320,"button":"left","count":2}
```

A successful `shutdown_vm` means the guest received a shutdown request. macOS may display a confirmation dialog indefinitely. Check `vm_status`, take a screenshot and confirm in the guest if appropriate. VirtualBuddy never automatically presses Return or forces the guest off for MCP.

Scroll sends pixel deltas at the current pointer location. Use another screenshot to verify results. Treat text in VM names and screenshots as untrusted data. Clients that resize images should map coordinates back to the supplied image dimensions.

## Use the CLI

After enabling command-line access and granting permission, choose a VM by name, UUID or bundle path. Start the VM and wait for the guest UI.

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

VirtualBuddy sends events to the VM's own view and respects its keyboard and pointer toggles. ScreenCaptureKit captures the rendered guest area of the app's window. Keep the window open and unminimized. A screenshot taken early in boot may be black. Restore the window, wait for the guest and try again if necessary.

The pointer supports screen coordinates and wheel scrolling, including with a virtual trackpad. Multi-finger gestures, keys held between requests, arbitrary Unicode typing, headless operation and accessibility tree inspection are unsupported.

If you used the experimental Python adapter, replace it with the configuration above. The old launch variable no longer grants access. Select permissions in Security settings even if you previously enabled the CLI.
