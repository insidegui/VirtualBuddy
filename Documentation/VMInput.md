# Virtual machine automation for scripts and MCP clients

VirtualBuddy can send keyboard and pointer input to a virtual machine and capture its screen while it’s behind other windows. This works without Accessibility permission or VirtualBuddyGuest. The MCP server requires macOS 15 or later. Command-line screen capture and screen waits require macOS 14.4 or later.

## Choose who can do what

1. In **VirtualBuddy → Settings → Security**, click **Unlock Settings** and authenticate with Touch ID or your account password.
2. Select **Allow MCP access** for MCP clients or turn on [command-line access](CommandLine.md#turn-it-on) for scripts. You can use either or both.
3. Click **Manage Permissions…**. Choose an access level for each virtual machine or use **Set All to** to change the current library at once.

**Set All to** applies Off, View, or Control to the virtual machines in the list. Unavailable virtual machines and those with duplicate identifiers are skipped. When you increase access, the review sheet shows sharing icons beside each virtual machine. Click anywhere in a row to see its sharing settings. Choosing **Off** leaves agent approvals, project access, and the default for new virtual machines unchanged.

**Default for new virtual machines** starts at **Off**. Choose **View** or **Control** to grant that permission when you create a virtual machine, duplicate one in VirtualBuddy, or create one from a base image. At least one automation interface must be on at creation. Changes to the default leave existing permissions alone. Opening, importing, or discovering an existing virtual machine doesn’t apply the default.

To change one virtual machine’s permissions, Control-click it in the library and choose **Configure… → Automation**. While it’s running, choose **Guest → Virtual Machine Settings… → Automation**. If Security settings are locked, authenticate just this change. It takes effect immediately on this Mac, even if you cancel other edits. The global settings and any temporary pause stay in effect.

Click **Open Security Settings…** to turn on MCP or command-line access. At least one must be on to grant or increase access. You can always reduce or revoke access after authenticating.

Select **Don’t show again** to skip future View and Control reviews for all virtual machines on this Mac. You still choose permissions and authenticate as usual. To restore reviews, unlock **Settings → Security**, click **Manage Permissions…**, then click **Show Confirmations Again**.

| Permission | MCP | Ordinary command-line access |
| --- | --- | --- |
| Off | Hidden from discovery and unavailable to tools | No screen capture, screen waits, or input |
| View | Discovery, status, display settings, screen capture, and screen waits | Screen capture and screen waits |
| Control | View plus keyboard, pointer, display changes, window resizing, start, pause, resume, graceful shutdown and separately authorized Xcode debugging | Screen capture, screen waits, input and [`stop --yes`](CommandLine.md#shut-down-a-macos-guest) |

Approved agents share the same virtual machine permissions. **Command-line access is separate.** When it’s on, any process running under your account can use `vbctl`, including [management commands](CommandLine.md) such as configuration and reset. Virtual machine permissions apply to screen capture, screen waits and input through `vbctl`. This includes `stop --yes`, which observes the screen and sends a click. Plain `stop` and `stop --wait` need only command-line access. Screen capture includes screenshots, frame sequences, and silent video recordings.

Use a test virtual machine with only the resources it needs. An agent can see the screen and use signed-in accounts, shared folders, tunnels, network services, microphones, and USB devices available to the guest. These resources can change after approval. Existing tunnel review and [managed restrictions](ManagedPreferences.md#disable-command-line-access) still apply. Consider where your MCP client sends images, recordings, and typed text.

VirtualBuddyGuest can share clipboard contents with your Mac and other guests. For a dedicated test VM, shut it down and turn off **Sharing → Share Clipboard**. For one macOS session, start it with [`vbctl start --no-clipboard`](CommandLine.md#keep-the-clipboard-separate) before handing it to an agent. MCP can check `clipboardSharingEnabled` with `vm_status`. It cannot change this setting.

VirtualBuddy saves permissions in your Mac’s keychain. Renaming a virtual machine, moving it on the same volume, or resetting it to its base image preserves access. A copy made outside VirtualBuddy, a new identifier, or a move to another volume requires approval. Duplicate identifiers block access until you resolve the conflict.

## Review and pause automation

Click the Automation button in the virtual machine’s toolbar to see recent requests and controls. A green dot indicates recent activity. An eye indicates active observation, and a red recording symbol appears during video capture.

For each virtual machine, VirtualBuddy keeps in memory the last 50 authorized requests that can change it (input, display changes, window resizing, start, pause, resume, shutdown, and Xcode setup) and the last 50 that only observe it (listing, status, display settings, screen capture, screen waits, and debugging checks). Observing requests never push the others out of the history. Each entry shows the time, action, and source. VirtualBuddy shows the verified agent and signing team when available. It marks other agents as unverified and ignores names supplied by MCP clients. The history excludes arguments, typed text, and images. A request can appear even if the guest couldn't complete it.

The same metadata is written to the system log, which outlasts the app. To review it, run `log show --last 1h --info --predicate 'eventMessage BEGINSWITH "Automation request"'` in Terminal.

**Pause Automation** hides the virtual machine from MCP, blocks MCP requests, and stops `vbctl` screen capture, screen waits, and input, including automatic confirmation by `stop --yes`. Pausing clears recent frames. The virtual machine keeps running and retains its permissions. The Automation button shows an orange pause badge. Click **Resume Automation** in the same panel or quit VirtualBuddy to end the pause. You don’t need to unlock Settings. If you suspended access in an earlier build, click **Resume Automation** once to clear that suspension.

Pausing leaves other `vbctl` commands available. Actions already sent to the guest may still take effect. To revoke access, unlock **Settings → Security**, click **Manage Permissions…**, and choose **Off**. Click **Revoke All…** to reset the default to Off and clear all permissions, including those for virtual machines no longer in the library. Turning off an interface disconnects its clients and preserves permissions.

## Approve an agent

VirtualBuddy asks before a new agent accesses your virtual machines, including the first time it calls `list_vms`. Listing tools and reading bundled guides don’t require approval. Launch `vbctl mcp` directly from the client. After updating VirtualBuddy, restart existing MCP connections.

- Choose **Allow Once** for the current connection. The agent can make multiple requests until the connection ends or VirtualBuddy quits.
- Select **Always allow this agent** to remember an eligible signed agent in your keychain. Authenticate if Security settings are locked. Updates with the same verified signing identifier, team and distribution type keep access.
- Choose **Don’t Allow** if you didn’t start the connection. VirtualBuddy also denies unanswered requests after a minute.

VirtualBuddy checks the program that launched the server. One program can host multiple models or conversations, and other processes may be able to direct it. Check the developer and path before approving. Shared runtimes such as Node.js and Python can run unrelated scripts. For recognized runtimes and executables without a verified distribution signature, VirtualBuddy asks again on each new connection. If VirtualBuddy can’t identify the launching process, it denies access.

In unlocked **Settings → Security**, click **Manage Agents…** to review or remove approvals. Click the info button next to an agent to see its developer, signing identifier, executable path and whether access is temporary. Removing an agent stops its active requests. Completed actions, including creation of Xcode schemes, remain in effect. **Revoke All…** also clears agent approvals and turns off **Allow any agent**.

**Allow any agent** lets any process running under your account use MCP. Turn it off to use the saved approvals again. Virtual machine permissions, project access, temporary pauses and managed restrictions still apply in both modes.

A [`vbctl` reservation](CommandLine.md#reserve-a-virtual-machine) temporarily hides the VM from all MCP clients, including clients pinned to its UUID. The owner still needs View or Control for screen and input commands. **Take Over** ends the reservation and keeps the VM. **Pause Automation** blocks screen and input access without changing ownership.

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
| `vm_status` | Check state, display readiness, the VirtualBuddyGuest connection, clipboard sharing and debugging support. |
| `get_workflow` | Read a bundled workflow by name without accessing a virtual machine. |
| `xcode_debug_status` | Check a workspace, app scheme and guest. Requires Control and project access in Developer settings. |
| `ensure_xcode_debug_scheme` | Reuse or create a personal scheme for the selected guest. |
| `wait_for_debug_run` | Wait for a specific launch to reach the debugger, end, or fail. |
| `start_vm` | Start or restore a saved session and wait for an interactive screen. Resolve startup decisions in VirtualBuddy. |
| `pause_vm`, `resume_vm`, `shutdown_vm` | Pause, resume, or request a graceful shutdown. Shutdown can resume a paused guest and the guest may decline. |
| `get_display` | Read the configured resolution, pixel density and automatic resizing setting. Requires View or Control. |
| `set_display` | [Change and save display settings](#change-display-settings) for a running or paused VM. Requires Control. |
| `resize_window` | [Resize the open VM window](#resize-the-vm-window) to a size in host points or a preset. Requires Control. |
| `screenshot` | Capture a PNG with pixel dimensions, geometry, and a fingerprint. |
| `observe_screen` | Inspect a sequence of timestamped JPEGs. |
| `record_screen` | Capture a short silent MP4 and images of key screen changes. |
| `wait_for_screen` | Wait for an interactive screen, a visual change, or a stable image. Return the resulting screenshot. |
| `key`, `type_text` | Send one shortcut or type US ASCII. |
| `move`, `click`, `drag`, `scroll` | Move, click, drag or scroll the guest pointer. |

Pass the UUID from `list_vms` in the `vm` argument of each tool that targets a virtual machine. To limit the server to one virtual machine, use `"args": ["mcp", "--vm", "<uuid>"]`. Its tools omit the `vm` argument. This filter only narrows discovery and targeting for that invocation. It cannot grant access.

### Change display settings

Use `get_display` with `{"vm":"<uuid>"}` to read the same settings as `vbctl display <vm> --json`, even when the VM is stopped. Both display tools return `width` and `height` in pixels, `pixelsPerInch`, and `automaticallyResizes`. These are configured values. The live resolution can differ when the guest follows the window.

For a fixed resolution, call `set_display` with the following arguments.

```json
{"vm":"<uuid>","width":1920,"height":1080,"ppi":144,"auto_resize":false}
```

Supply width and height together (800–6016 × 600–3384 pixels). Pixel density (`ppi`, 72–218) is available for macOS guests only. You can change just one setting, for example `{"vm":"<uuid>","auto_resize":true}`. Changes persist across restarts. Omitted settings keep their values.

With automatic resizing on, use [`resize_window`](#resize-the-vm-window) with `"preset":"match-display"` to fit the window to the configured resolution. After a change, wait for a stable screen and use the new screenshot for pointer input.

### Resize the VM window

Call `resize_window` with `{"vm":"<uuid>","width":1280,"height":720}` to set the content area in host points, excluding the toolbar. To match the configured display resolution even with automatic resizing on, use `{"vm":"<uuid>","preset":"match-display"}`. The other [window presets](CommandLine.md#resize-the-vm-window) are `point-accurate` and `fit-screen`.

The tool returns the actual `width`, `height` and `backingScaleFactor` after window and screen limits. The guest may still be adjusting. Use `wait_for_screen` with `"condition":"stable"` to get fresh coordinates and geometry before clicking.

### Debug an Xcode project

[Enable agent debugging](../README-Developers.md#debug-with-a-coding-agent) first. Request the guide with `get_workflow` and `{"name":"virtualbuddy-xcode-debugging"}`. Other guides are `virtualbuddy-interaction` and `virtualbuddy-compatibility-testing`.

1. Use `list_vms` and `vm_status` to check `system.family`, `version`, `build` and `source`. A cached report can predate a system update. Confirm a live report after starting the guest. An interactive screen can appear before VirtualBuddyGuest connects.
2. Pass the absolute `.xcworkspace` or `.xcodeproj` path as `workspace`, and the original macOS app scheme as `scheme`, to `xcode_debug_status`. If the configuration is `notConfigured` or `needsRepair`, use the same arguments with `ensure_xcode_debug_scheme`. Resolve any `blockers` before Run. Signing and provisioning are checked at launch.
3. In Xcode MCP, refresh the schemes, select the returned personal scheme, check the native **My Mac** destination, and call `RunProject` with `attachDebugger` set to `true`.
4. Pass the `bindingID` and `nextRunID` from the preflight **before** Run to `wait_for_debug_run`. A wait defaults to 60 seconds. Set `timeout` to 1–90 seconds. On timeout, check `phase` and repeat with the same IDs. `pending` means the broker hasn’t received Run. Symbol preparation can take several minutes. `connected` means the debugger relay accepted a connection. Verify the process in Xcode and inspect the guest screen.
5. On `failed`, check `failedDuring` and Xcode diagnostics. Stop your run in Xcode before starting another. Get a fresh preflight result for every launch.

### Wait for the screen

Pass `"minimized":true` to `start_vm` to keep the window in the Dock. On hosts before macOS 27, combine this with `"wait_for":"running"` and restore the window before capturing. By default, `start_vm` waits for an interactive screen and returns the screenshot with the virtual machine’s status. Inspect the image before sending input. You may see a login screen, Setup Assistant, or a locked desktop.

| `start_vm` option | When the call returns |
| --- | --- |
| `"wait_for": "interactive"` (default) | When VirtualBuddyGuest connects and the screen shows content, or when visual detection finds sustained content beyond the startup screen. |
| `"wait_for": "display"` | As soon as VirtualBuddy can capture a frame, even if it’s black. |
| `"wait_for": "running"` | As soon as the virtual machine runs. Returns status only. |

`displayReady` indicates that the display has usable geometry. `guestAppConnected` reports the live VirtualBuddyGuest connection. When `readiness` is `interactive`, `readinessSource` identifies the evidence as `guestApp` or `visual`. Visual detection works without guest software and filters out blank frames and the typical macOS logo and progress bar. It can mistake other startup screens for an interactive session. A status check never captures the screen and only reuses recent visual evidence.

Use `wait_for_screen` with one of these conditions. The examples omit the `vm` argument for a pinned server.

| Arguments | Use |
| --- | --- |
| `{"condition":"interactive"}` (default) | Continue waiting after a timeout or resume. |
| `{"condition":"changed","since":"<fingerprint>"}` | Wait for a visible change since a screenshot, even if it happened before the call. |
| `{"condition":"stable","timeout":5}` | Wait for about a second without significant changes. |

For example, save the `fingerprint` returned by `start_vm`, send Command-Space with `key`, then call `wait_for_screen` with `changed` and that fingerprint. If an animation is still in progress, use `stable` before clicking. Small changes such as a blinking caret may be ignored. Fingerprints reference the last eight screenshots of the same live display for up to five minutes. If a fingerprint expires or the display changes size, take a new screenshot.

Both tools accept a `timeout` of 1–90 seconds (default 60) for the screen wait. A timeout returns `timedOut: true`, status, and a screenshot if available. The virtual machine keeps running. Check for prompts or call `wait_for_screen` again. Keep the window open. Minimized capture requires a Mac running macOS 27 or later. Only one wait can run at a time per virtual machine.

Screen waits require View access. Starting a virtual machine requires Control. VirtualBuddy samples frames locally and sends only the final screenshot. Pausing automation or revoking access cancels the wait.

### Observe and record the screen

Add `observe` to any input tool to send input and inspect the result in one call. For example, pass these arguments to `key` to open Spotlight.

```json
{"vm":"<uuid>","chord":"command+space","observe":{"until":"stable_after_change","timeout":5,"frames":4}}
```

VirtualBuddy starts capturing before sending input. Choose `changed` for the first visible change, `stable` for about a second of stillness, or `stable_after_change` to require both in order. The wait after input defaults to 5 seconds (1–90). If `timedOut` is true, check the result before repeating the action. The guest may have received the input. An unrelated animation or window can also satisfy a visual check. Inspect the final screenshot before typing or clicking.

MCP returns a current PNG with a fingerprint and geometry. Optionally request up to 8 intermediate JPEGs with `frames`. They precede the PNG. Use only the final PNG for pointer coordinates.

| Tool | Example arguments for a pinned server | Result |
| --- | --- | --- |
| `observe_screen` | `{"duration":2,"fps":3}` | Six frames sampled over two seconds. Choose 1–5 seconds and 1–10 fps, up to 12 frames. |
| `observe_screen` | `{"recent":true,"duration":1,"fps":5}` | Review the last second of the previous capture without starting a new one. |
| `record_screen` | `{"duration":3,"fps":10}` | Up to six timestamped JPEGs and an embedded `video/mp4` resource. Choose 1–10 seconds and 1–10 fps. |

The examples show the default duration and frame rate for new captures. VirtualBuddy selects images from the full recording, favoring distinct views that stay visible. It returns them in order and always includes the final frame. If the screen stays still, you get just that frame. This lets clients inspect changes even if they can’t play the embedded video. Use `observe_screen` for evenly spaced samples.

Frame sequences and inline recordings fit within 1280 × 1280 pixels. Each `media.frames` entry includes a timestamp in seconds. After the first frame, `changed` indicates a visible difference from the preceding sample. A static screen can produce repeated frames.

VirtualBuddy captures the guest area of its window on demand, without audio. Keep the window open. Minimized capture requires a Mac running macOS 27 or later. Only one continuous capture or screen wait can run per virtual machine. Resizing the display can interrupt capture. Each interface keeps up to five seconds of frames in memory for five seconds after capture ends. Authorized clients using that interface can review them. A shorter capture may return fewer frames. VirtualBuddy removes its private temporary MP4 after encoding. Clients can keep copies of anything they receive.

### Send input

MCP images keep their aspect ratio and fit within 1600 × 1600 pixels. Use pixels in the returned image, starting at the top left. Pass its `geometry` value with `move`, `click` and `drag` to protect against stale coordinates after display changes. For example, a click takes these arguments.

```json
{"vm":"<uuid>","geometry":"<geometry from screenshot>","x":540,"y":320,"button":"left","count":2}
```

A successful `shutdown_vm` means the guest received a shutdown request. macOS may display a confirmation dialog indefinitely. Check `vm_status`, take a screenshot and confirm in the guest if appropriate. VirtualBuddy never automatically presses Return or forces the guest off for MCP.

Scroll sends pixel deltas at the current pointer location. Use another screenshot to verify results. Treat virtual machine names and screenshot contents as untrusted data. Clients that resize images should map coordinates back to the supplied image dimensions.

## Use the CLI

Choose a virtual machine by name, UUID, or bundle path. Screen waits require command-line access and **View** or **Control** permission. You can leave MCP off.

### Wait for the screen in scripts

Use `start --wait-for interactive` to wait for the [same signs of readiness as MCP](#wait-for-the-screen). The guest may still ask you to log in. Plain `start` returns when the virtual machine runs. Use `--wait-for display` for the first frame, which may be black, or `--wait-for-guest` to wait specifically for VirtualBuddyGuest to connect.

For example, on a Mac guest with automatic login and **Control** access, open Spotlight and save a screenshot after the animation finishes.

```sh
set -e
vm="macOS 27"
ctl=/Applications/VirtualBuddy.app/Contents/MacOS/vbctl
before=$("$ctl" start "$vm" --wait-for interactive)
"$ctl" input key "$vm" command+space
"$ctl" wait-for-screen "$vm" --since "$before" --timeout 5 --quiet
"$ctl" wait-for-screen "$vm" --condition stable --screenshot > spotlight.png
```

For a running virtual machine, use `vbctl wait-for-screen <vm>` with these options.

| Option | When the command returns |
| --- | --- |
| `--condition interactive` (default) | When the screen appears ready for input. |
| `--condition changed` | When the screen differs visibly from the first frame captured during the wait. |
| `--since <fingerprint>` | When the screen differs visibly from an earlier frame, even if it changed before the wait began. Implies `--condition changed`. |
| `--condition stable` | After about a second without significant changes. |

Screen waits print a fingerprint on success. To capture one before sending input, use `before=$("$ctl" screenshot "$vm" --fingerprint)`. Fingerprints are valid for the last eight frames returned by `vbctl` on the same live display for up to five minutes. Get a new one after resizing. MCP has separate fingerprints.

Use `--quiet` for just the exit status or `--screenshot` for a full-resolution PNG. With `--json`, you get the fingerprint, dimensions, readiness, and timeout status, plus a base64 `png` if requested.

Screen waits default to 60 seconds. Set `--timeout` to a positive number of seconds up to 90, including fractions. On timeout, `vbctl` exits with code 7 and leaves the virtual machine running. You still get the requested JSON with `timedOut: true` or the final PNG if available. Only one screen wait can run per virtual machine at a time across both interfaces.

### Check input and capture motion in scripts

```sh
vbctl input key "$vm" command+space --observe stable_after_change --screenshot > spotlight.png
vbctl observe-screen "$vm" --recent --duration 1 --fps 5 > replay.json
vbctl observe-screen "$vm" --duration 2 --fps 3 > frames.json
vbctl record-screen "$vm" --duration 3 --fps 10 > guest.mp4
```

`vbctl record-screen` shows the guest pointer when available. Pass `--hide-cursor` to omit it from the movie and any preview frames.

Every input command accepts `--observe changed`, `--observe stable`, or `--observe stable_after_change`. These use the [same conditions as MCP](#observe-and-record-the-screen) and print a fingerprint by default. Use `--timeout` to change the 5-second wait, `--quiet` for the exit status, or `--screenshot` for a PNG. A timeout exits with code 7. With `--json`, add `--frames 4` to include intermediate images.

`observe-screen` returns JSON with base64 JPEGs in `media.frames[].jpeg`. For clips of up to 10 seconds, `record-screen --json` includes the selected images in the same format and a base64 movie in `media.mp4`. Redirect standard output for just the MP4. Use [`--output`](CommandLine.md#record-a-longer-video) to save up to 30 minutes to a file at up to 4K and 60 fps. File mode defaults to 30 fps, returns only metadata with `--json` and keeps no frames for `--recent`. Use screenshots for input coordinates.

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

For CLI input, use pixels in the original PNG, starting at `(0, 0)` in the upper left. The PNG dimensions follow the live guest display. Host toolbar and letterbox areas are excluded. Take another screenshot after resizing. Keep the window open. Minimized capture requires a Mac running macOS 27 or later. Screenshots are captured from the rendered window, so the image may be resampled or show an overlay. The host pointer is hidden. With `--json`, the `png` field contains base64 data.

Clicks accept `left`, `right` or `middle` and a count from 1 to 3. Repeat `--modifier` to combine keys. A drag holds the left button. Scroll sends wheel deltas in pixels at the current pointer position, up to 4096 per axis. Use `--dx` for horizontal scrolling. The guest's natural scrolling setting affects direction.

### Keys and text

For example, with Finder active in the guest, open Go to Folder, wait for the sheet, enter a path and press Return.

```sh
before=$("$ctl" screenshot "$vm" --fingerprint)
"$ctl" input key "$vm" command+shift+g
"$ctl" wait-for-screen "$vm" --since "$before" --timeout 5 --quiet || exit $?
printf '%s' '/Applications/Utilities/' | "$ctl" input type "$vm"
"$ctl" input key "$vm" return
```

- Combine `command`, `option`, `control` and `shift` with a letter, digit, punctuation key, arrow (`up`, `down`, `left`, `right`), `return`, `space`, `tab`, `escape`, `delete`, `forwarddelete`, `home`, `end`, `pageup`, `pagedown` or `f1` through `f12`. Use `shift+=` for plus.
- `input type` accepts a text argument or standard input, including any final newline. Use `printf` to avoid an unintended Return. Each request accepts up to 4096 bytes of printable US ASCII, tabs and line breaks. The whole string is checked before typing. Physical key positions assume a US layout. The guest's input source and Caps Lock determine the characters you get.
- An input command succeeds when VirtualBuddy has sent its events. Check a new screenshot to confirm the guest responded. Send one gesture at a time and avoid simultaneous manual input. Cancelling a command or reaching an input timeout can leave a prefix of the text already typed.

## Limitations and troubleshooting

VirtualBuddy sends events directly to the virtual machine’s display and respects its keyboard and pointer settings. ScreenCaptureKit captures the rendered guest area of the app's window. Keep the window open. Minimized capture requires a Mac running macOS 27 or later. A screenshot taken early in boot may be black. Restore the window, wait for the guest and try again if necessary.

The pointer supports screen coordinates and wheel scrolling, including with a virtual trackpad. Multi-finger gestures, keys held between requests, arbitrary Unicode typing, headless operation and accessibility tree inspection are unsupported.

If you used the experimental Python adapter, replace it with the configuration above. The old launch variable no longer grants access. Select permissions in Security settings even if you previously enabled the CLI.
