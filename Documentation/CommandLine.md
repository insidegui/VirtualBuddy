# Command-line tool

Use `vbctl` in Terminal or a script to start and stop virtual machines (VMs), change settings while a VM is running, and use [VirtualBuddyGuest](../README.md#virtualbuddyguest-app) features such as Dark Mode and [service tunnels](ServiceTunnels.md).

## Turn it on

Command-line access is off by default. Once you turn it on, any process running under your account can use `vbctl`.

1. Choose **VirtualBuddy > Settings**, click **Security**, then click **Unlock Settings**. Use Touch ID or enter your password.
2. Turn on **Allow vbctl to control VirtualBuddy**.
3. Click **Install Command-Line Tool** to create a link to `vbctl` in your shell’s `PATH`.

VirtualBuddy looks for a writable folder in your `PATH`, such as `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, or `~/bin`. If it can’t find one, it gives you a command to run in Terminal with an administrator password. You can also run `vbctl` directly from the app bundle:

```sh
/Applications/VirtualBuddy.app/Contents/MacOS/vbctl --help
```

If you move VirtualBuddy, it updates the symbolic link the next time you open the app, pointing at its new location.

For tab completion, add the output of `vbctl --generate-completion-script zsh` to your shell’s completions. For Bash or Fish, replace `zsh` with `bash` or `fish`.

## Use it

Replace `<vm>` with a name, UUID, or bundle path. Names are case-insensitive.

The special `booted` argument can be used to refer to the VM that’s currently booted when only a single VM is running, paused, or starting.

Example: `vbctl status booted`. If there’s no match or more than one, the command exits with code 4. Run `vbctl list --running` to choose a VM.

```sh
vbctl list                              # every virtual machine and its state
vbctl start Sequoia --wait-for-guest    # start, and wait for VirtualBuddyGuest to connect
vbctl guest appearance Sequoia dark     # switch the guest to dark mode
vbctl tunnel add Sequoia host:8080 guest:3000
vbctl display Sequoia --size 2560x1440
vbctl stop Sequoia --wait
```

If VirtualBuddy is not running, `vbctl` opens it in the background. Use `--no-launch` to have the command fail instead.

| Command                                                      | What it does                                                 |
|--------------------------------------------------------------|--------------------------------------------------------------|
| `list` (`ls`) `[--running]`                                  | Lists the virtual machines in the library.                   |
| `status [<vm>]`                                              | Shows the app’s status or details about one VM.              |
| `library`                                                    | Opens the library window.                                    |
| `open <vm>`                                                  | Opens a virtual machine’s window without starting it.        |
| `start` (`boot`) `<vm>`                                      | Starts the VM or resumes a saved or paused session. See [startup options](#startup-options). |
| `stop <vm> [--wait] [--yes]`                                 | Requests shutdown. Add `--wait` to wait for it to finish. [`--yes`](#shut-down-a-macos-guest) confirms the macOS shutdown dialog and implies `--wait`. |
| `stop <vm> --force`                                          | Stops the VM immediately. You may lose data. You can’t combine this with `--yes`. |
| `pause <vm>`, `resume <vm>`                                  | Pauses or resumes a virtual machine.                         |
| `save <vm>`                                                  | Saves the virtual machine’s state and stops it.              |
| `guest status <vm> [--wait]`                                 | Shows whether VirtualBuddyGuest is connected.                |
| `guest info <vm>`                                            | Shows what the guest last reported about its system.         |
| `guest appearance <vm> [dark\|light\|toggle\|auto]`          | Shows or changes the guest's appearance. `auto` follows your Mac. |
| `tunnel list <vm>`                                           | Lists service tunnels, including requests awaiting review.   |
| `tunnel add <vm> <listen> <destination> [--wait]`            | Adds a service tunnel.                                       |
| `tunnel enable\|disable\|remove <vm> <tunnel>`               | Identifies the tunnel by its listening address (`host:8080`) or the start of its ID and changes or removes it. |
| `tunnel decline <vm> <tunnel>`                               | Declines a tunnel that’s waiting for review.                 |
| `display <vm> [--size <w>x<h>] [--ppi <n>] [--auto-resize on\|off]` | Shows or changes the display.                                |
| `window <vm> [--size <w>x<h>\|--match-display\|--point-accurate\|--fit-screen\|--minimize\|--restore]` | [Shows or resizes the open VM window](#resize-the-window) in host points, or [minimizes and restores it](#work-with-a-minimized-vm). |
| `screenshot <vm> [--fingerprint]`                            | Writes a PNG to standard output. Use `--fingerprint` to get just a reference for `--since`. Requires macOS 14.4 or later and [View or Control](VMInput.md). |
| `wait-for-screen <vm> [--condition interactive\|changed\|stable] [--since <fingerprint>] [--screenshot]` | [Waits for an interactive screen, a change, or a stable image](#wait-for-the-screen-in-scripts). Requires macOS 14.4 or later and [View or Control](VMInput.md). |
| `observe-screen <vm> [--duration <seconds>] [--fps <rate>] [--recent]` | Returns up to 12 timestamped JPEGs in JSON. Requires [View or Control](VMInput.md#choose-who-can-do-what). |
| `record-screen <vm> [--duration <seconds>] [--fps <rate>] [--hide-cursor] [--output <path>]` | Writes a silent MP4 to standard output or [records a longer video to a file](#record-a-longer-video). Requires [View or Control](VMInput.md#choose-who-can-do-what). |
| `record-screen <vm> --stop`                                  | Asks the active file recording to finish early. Wait for the original command to finish saving. |
| `input key\|type\|move\|click\|drag\|scroll <vm> …`          | Sends keyboard or pointer input. Add [`--observe stable_after_change`](#check-input-and-capture-motion-in-scripts) to wait for the result. Requires Control. |
| `mcp [--vm <uuid>] [--no-launch]`                            | Runs the [local MCP server](VMInput.md#connect-an-mcp-client) over stdio. Requires macOS 15 or later and **Allow MCP access**. |
| `share list\|add\|remove <vm> [<path>] [--read-only]`        | Manages shared folders.                                      |
| `network status\|reconnect <vm>`, `network bridge <vm> <interface>` | Manages the network.                                         |
| `network ip <vm> [--wait] [--mac <address>]`                 | Prints the [guest’s DHCP IPv4 address](#guest-ip-and-ssh). Add `--wait` to wait for a lease. |
| `network wait-for-ssh <vm> [--port <port>] [--mac <address>]` | Prints the IPv4 address once the guest’s [SSH server responds](#guest-ip-and-ssh). The default port is 22. |
| `usb list <vm>`, `usb attach\|detach <vm> <device>`          | Lists, connects, or disconnects USB devices on your Mac. Requires macOS 27 or later. |
| `base list`                                                  | Lists the base images in the library.                        |
| `base create <vm> [--name <name>]`                           | Creates a base image from a macOS virtual machine that’s shut down. Requires macOS 27 or later. |
| `create <name> --base <base> [--start]`                      | Creates a virtual machine from a base image. Requires macOS 27 or later. |
| `reset <vm>`                                                 | Restores the base image and permanently discards the VM’s boot disk changes and saved session. |
| `reserve <vm> …`                                             | [Reserves the first available VM](#reserve-a-virtual-machine) in the order given. |
| `reserve --base <base> [--create]`                           | Borrows a linked VM. With `--create`, makes a new disposable VM. Requires macOS 27 or later. |
| `renew`                                                      | Restarts the reservation’s idle timer.                       |
| `release [--keep]`, `release --trash <vm-uuid>`              | Ends a reservation. By default, VirtualBuddy keeps borrowed VMs and moves disposable VMs to the Trash. |

Run `vbctl help <command>` to get detailed usage information.

### Startup options

Use `--recovery`, `--dfu`, or `--install-device` to choose how the guest starts. If a saved session prevents you from using a startup option, you can delete it with `--discard-saved-state`. **You’ll lose any unsaved work in that session.**

Add [`--minimized`](#work-with-a-minimized-vm) to start in the Dock or [`--no-clipboard`](#keep-the-clipboard-separate) to keep a macOS guest’s Clipboard separate. For scripts, choose what to wait for.

- `--wait-for-guest` waits for VirtualBuddyGuest to connect.
- `--wait-for display` returns when the first frame is available.
- [`--wait-for interactive`](#wait-for-the-screen-in-scripts) waits for a usable screen.

### Work with a minimized VM

```sh
vbctl start Sequoia --minimized --wait-for interactive
vbctl window Sequoia --json
vbctl screenshot Sequoia > desktop.png
vbctl window Sequoia --restore
vbctl window Sequoia --minimize
```

Use `--minimized` to start in the Dock or minimize an existing session. Check `minimized` in the JSON output of `vbctl window`. Keep your Mac awake and the VM window open in a graphical session.

If your Mac runs macOS 27 or later, you can wait for screen changes, take screenshots, observe the guest, and record video while the window is minimized. In earlier versions of macOS, restore the window first. Finish recording before changing the window’s size or state.

### Record a longer video

By default, `record-screen` includes the guest pointer when available, even in a minimized window. Screenshots taken during recording may also show it. Add `--hide-cursor` to hide the pointer in recordings and clip previews.

Use `--output` (or `-o`) to save a recording to a new file. Choose a duration of 1 to 1,800 seconds and use `--fps` to set a rate of 1 to 60 frames per second (fps). The default is 3 seconds at 30 fps. With `--json`, you get `startedAt`, `duration`, `fps`, `width`, `height`, and `byteCount`. The video is still saved separately.

```sh
vbctl record-screen Sequoia --duration 120 --output run.mp4 --json
vbctl record-screen Sequoia --duration 15 --fps 60 --hide-cursor -o animation.mp4
```

VirtualBuddy records a silent H.264 movie at the guest’s resolution, scaled down to fit 3840 × 2160 pixels (2160 × 3840 in portrait) and rounded to even dimensions. A small window can limit detail. For sharper text, [match the window to the display](#resize-the-window) before recording.

Longer recordings may use lower quality compression as VirtualBuddy tries to keep video recordings to under 1 GB. The command exits with a failure code if the encoder exceeds that limit. This feature is meant to be used by automation scripts or agents when using a virtual machine for testing apps. To get high-quality screen recordings for marketing or other purposes, use native screen recording running in the guest.

The file’s frame rate can exceed the rate of capture. VirtualBuddy repeats frames when the guest is idle or capture falls behind, which often happens when the window is minimized. File recordings don’t appear in `observe-screen --recent`.

**To stop early and save the recording, press Control-C.** Keep Terminal open until `vbctl` finishes saving. Closing the window or stopping the process can corrupt the recording or lose it completely. A successful save exits with status 0. With `--json`, the result includes the actual duration that was recorded.

In a script, start recording in the background and wait for `recordingToFile` to become `true` before using `--stop`. If you reserved the VM, use the same reservation for both commands.

```sh
vbctl record-screen Sequoia --duration 1800 -o proof.mp4 &
recorder=$!
while [ "$(vbctl status Sequoia --json | plutil -extract recordingToFile raw -o - -)" != true ]; do
    kill -0 "$recorder" 2>/dev/null || { wait "$recorder"; exit 1; }
    sleep 0.2
done
# Run your workload here.
vbctl record-screen Sequoia --stop
wait "$recorder"
```

Wait for the original command to finish successfully before using the file or releasing the VM. You’ll need space for the temporary movie and the final copy. VirtualBuddy won’t replace an existing file.

Losing access, releasing the reservation, disconnecting, or changing the display can interrupt the recording. If the transfer stops early, the destination stays untouched.

Without `--output`, clips are limited to 10 seconds at 1–10 fps (default 10) and fit within 1280 × 1280 pixels. Redirect standard output for an MP4 or add `--json` to include the movie and up to six JPEG previews. The `record_screen` tool in VirtualBuddy MCP uses the same limits.

### Resize the window

`vbctl window` measures the content area in points on your Mac, excluding the title bar and toolbar. It leaves the VM’s display settings alone. With automatic resizing on, the guest can adjust its resolution as the window changes.

```sh
vbctl window Sequoia --size 1280x720
vbctl window Sequoia --match-display
vbctl window Sequoia --json
```

`--match-display` works like **Window > Pixel Accurate**. For example, a configured resolution of 1920 × 1080 pixels calls for 960 × 540 points on a 2× display, even if the guest currently follows a larger window. Use `--point-accurate` for one host point per configured pixel or `--fit-screen` to fit the configured proportions to the available space on screen.

If necessary, run `vbctl open <vm>`. Restore the window from the Dock, exit full screen, and dismiss any sheets before resizing. VirtualBuddy centers the window on its current screen and reports the actual size after applying window and screen limits. With `--json`, check `width`, `height`, and `backingScaleFactor`. The guest may take a moment to adjust when Automatically Configure Display is enabled.

### Keep the Clipboard separate

If you need to run tests that use the Clipboard, you can start a macOS guest with Clipboard sharing turned off for that session. All other VirtualBuddyGuest features continue to work normally, but Clipboard contents are not synced between the host and guest, or between the guest and other guests.

```sh
vbctl start Sequoia --no-clipboard --wait-for-guest --timeout 90
vbctl status Sequoia --json
```

Check that `machine.clipboardSharingEnabled` is `false`. While running or paused, this field reports the setting for the current session. While stopped, it reports the VM’s saved configuration.

`--wait-for-guest` returns when the app connects. The first system report can arrive a little later. If you need details about this boot, check `reportedAt` in `vbctl guest info Sequoia --json` before relying on them.

`--no-clipboard` blocks the initial copy from your Mac and all later updates in both directions, including after a reconnect. It leaves existing Clipboard contents alone. If the VM is already running or paused with sharing enabled, the command fails. Shut down the guest before trying again.

When you save and resume this session, sharing stays off. You can also use `--no-clipboard` to resume a session that previously shared the Clipboard. The next fresh start uses the VM’s settings. To keep sharing off, shut down the VM and deselect **Share Clipboard** in **Sharing**.

### Shut down a macOS guest

```sh
vbctl stop "CI Runner" --yes
```

Use `--yes` (or `-y`) to have VirtualBuddy automatically acknowledge the macOS shutdown dialog in the guest. This feature relies on recognizing the contents of the guest’s display using computer vision and is currently only supported when macOS is set to the English language in the guest. Your Mac needs macOS 14.4 or later, and the VM needs [Control permission](VMInput.md#choose-who-can-do-what).

VirtualBuddy checks the screen locally, requests shutdown, then looks briefly for a new dialog with **Shut Down**, **Restart**, **Sleep**, and **Cancel**. If the dialog stays stable and still matches, VirtualBuddy clicks **Shut Down** once. Avoid interacting with the VM or resizing the display during this process.

The default timeout is 120 seconds, including screen checks. Text recognition may take longer the first time as the host prepares Vision models. If VirtualBuddy can’t verify the dialog, the command may return early. It won’t force the VM to shutdown or answer save prompts. After a timeout (exit code 7), check the VM before retrying. It may still be shutting down.

Plain `stop` and `stop --wait` only send a shutdown request to the guest OS that typically has to be confirmed manually by clicking the dialog that appears.

### Guest IP and SSH

Use the following commands with a running virtual machine on the default NAT network:

```sh
vbctl network ip Sequoia
vbctl network ip Sequoia --wait --timeout 30 --json
vbctl network wait-for-ssh Sequoia --port 2222
```

`network ip` checks your Mac’s DHCP leases and network routes to find the IP address corresponding to the guest. To check that SSH is answering, turn on **Remote Login** in the guest’s **System Settings > General > Sharing** or run an SSH server yourself. SSH can be enabled by default for new macOS 27 guests during initial setup.

Both `network ip --wait` and `network wait-for-ssh` wait up to 60 seconds by default. Use `--timeout` to change the total wait, including address discovery.

For example, if you’ve already verified the guest’s host key under the SSH alias `sequoia`, you can keep using that alias when its address changes.

```sh
vbctl start Sequoia --quiet || exit $?
ip=$(vbctl network wait-for-ssh Sequoia) || exit $?
ssh -o HostName="$ip" -o HostKeyAlias=sequoia -o StrictHostKeyChecking=yes sequoia
```

The SSH check reads the server’s SSH-2 identification line and disconnects before authentication. This can appear in the guest’s SSH log. Use your SSH client to verify the host key and log in. Clones may share keys, so check the guest’s identity before making destructive changes.

With `--json`, the result includes `uuid`, `macAddress`, `address`, `source` (`dhcp`), `leaseExpiresAt` and `observedAt`. The SSH command also returns `port` and `sshIdentificationReceived`. Without `--json`, both print just the IPv4 address, even with `--quiet`.

- If you have several NAT adapters, use `vbctl network status <vm>` to choose one and pass its MAC address with `--mac`.
- Discovery needs a current IPv4 lease associated with that MAC. Bridged networks, static addresses, IPv6-only guests and some Linux DHCP client identifiers are unsupported.
- Conflicting addresses, overlapping routes or a different MAC in the Mac’s ARP cache can prevent discovery. If the SSH connection is denied, check the calling app’s local network permissions and sandbox.

### Service tunnels

Give the listening address first, then the service address. Start each address with `host:` or `guest:` and add a TCP port or the path to a Unix socket.

```sh
vbctl tunnel add Sequoia host:8080 guest:3000        # open the guest's port 3000 at localhost:8080 on your Mac
vbctl tunnel add Sequoia guest:5432 host:5432        # let the guest reach a database on your Mac
vbctl tunnel add Sequoia host:tcp6:8080 guest:tcp6:3000
vbctl tunnel add Sequoia guest:/tmp/agent.sock host:/Users/me/.agent.sock
```

The `vbctl` command can request a tunnel. With the default settings, only you can approve it in the app’s UI. VirtualBuddy applies your [tunnel review settings](ServiceTunnels.md#choose-how-much-is-reviewed) to new tunnels and to tunnels you turn back on.

If the tunnel needs no review, VirtualBuddy adds it immediately. If it needs approval and VirtualBuddyGuest is connected, the request appears in VirtualBuddy. The command exits with code 8 unless you add `--wait` to wait for a decision.

If VirtualBuddy can’t queue the request, `vbctl` exits with code 8 without making changes. Add the tunnel in the VM’s settings. You can always turn a tunnel off or remove it without review.

### Base images

VMs created from the same base image share a read-only copy of the boot disk and store their changes in a separate image. Specify an image by name, UUID, or bundle path.

```sh
vbctl base create Sequoia --name "Sequoia Clean"     # the virtual machine is left as it is
vbctl create "CI Runner" --base "Sequoia Clean" --start
vbctl stop "CI Runner" --wait
vbctl reset "CI Runner"                              # back to how the base image left it
```

Every VM starts with the same accounts, apps, and settings. **You can’t undo `reset`.** It deletes changes to the VM’s boot disk and discards any saved session.

### Reserve a virtual machine

If two jobs could pick the same VM, have each job reserve one before starting.

- `vbctl reserve Sequoia Sonoma --json` takes the first available VM in that order. Use a single reference to request one specific VM, including one with a saved state.
- `vbctl reserve --base "Sequoia Clean" --json` borrows an available VM already linked to the given base. It keeps any changes left by earlier runs. Automatic selection skips saved sessions.
- `vbctl reserve --base "Sequoia Clean" --create --json` always creates a stopped VM with its own identity and MAC addresses. It shares the base disk. Export anything you need before releasing it.

The result includes `reservationID`, `vmUUID`, `name`, `created`, `expiresAt` and, for a linked VM, `baseUUID`. Pass the returned VM UUID to each command. Export `VBCTL_RESERVATION` in the job’s environment or pass `--reservation <id>` to override it for one command. Keep the ID out of logs.

This example uses a trusted, unlocked macOS guest with Remote Login and [Control permission](VMInput.md#choose-who-can-do-what) for [`stop --yes`](#shut-down-a-macos-guest). The exit trap keeps the VM if a step fails.

```sh
set -eu
claim=$(vbctl reserve --base "Sequoia Clean" --create --json)
vm=$(printf '%s' "$claim" | plutil -extract vmUUID raw -o - -)
VBCTL_RESERVATION=$(printf '%s' "$claim" | plutil -extract reservationID raw -o - -)
export VBCTL_RESERVATION
trap 'vbctl release --keep' EXIT

vbctl start "$vm" --no-clipboard
vbctl network wait-for-ssh "$vm" --timeout 90
# Verify the guest, run the workload and copy out results.
vbctl stop "$vm" --yes
vbctl release
trap - EXIT
unset VBCTL_RESERVATION
```

To repeat a test, stop the linked VM and run `vbctl reset "$vm"`. The VM keeps its identity and reservation. The reset discards boot disk changes and any saved session. Writes to shared folders or external services remain.

#### Release a reservation

`vbctl release` keeps borrowed VMs. To move one to the Trash, specify its exact UUID with `release --trash "$vm"`.

Shut down a disposable VM without saving before releasing it. If it’s running or has a saved session, `release` fails and the reservation stays yours. To keep the VM in the library for inspection, use `release --keep`.

Reservations expire after an hour of inactivity unless you set `reserve --ttl <seconds>`. Each owner command resets the timer and keeps the reservation active while it runs. For long builds or SSH-only jobs, run `vbctl renew` periodically. Closing the tool leaves the reservation active.

When a reservation expires, VirtualBuddy keeps borrowed VMs. It moves a disposable VM to the Trash only if it can verify the VM is stopped and has no saved session. A running or saved VM stays in the library even if it stops later.

#### Check or take over a reservation

Other scripts can read the VM’s state, `reserved`, `reservationExpiresAt`, and `baseUUID` in `list` and `status`. They can’t read the reservation ID or guest details. MCP can’t see or control a reserved VM. Reservations coordinate VirtualBuddy clients without granting permissions or blocking direct SSH connections or file access.

To interrupt a job and keep the VM, Control-click it in the library and choose **Take Over**, or click **Take Over** in the toolbar. The previous owner’s commands will fail.

### Scripts

Use `--json` for structured output and `--quiet` to omit progress and confirmations. Errors go to standard error. With `--json`, each error includes a `code` and a `message`.

Set `--timeout <seconds>` to limit how long a command waits, up to 86,400 seconds (one day). Without a timeout, commands wait indefinitely unless they specify a default.

| Exit code | Meaning |
| --- | --- |
| 0 | Success. |
| 1 | The command failed. |
| 3 | Command-line access is off, or VirtualBuddy couldn’t be reached. |
| 4 | No match or an ambiguous result, including an unavailable or conflicting guest address. |
| 5 | The virtual machine is in the wrong state for the command. |
| 6 | VirtualBuddyGuest isn’t connected, or the feature isn’t supported. |
| 7 | Timed out. |
| 8 | A review is needed in VirtualBuddy, or your organization doesn’t allow it. |
| 9 | `busy`. No candidate is available, or another job owns the VM. |
| 10 | `reservationLost`. The ID is stale or does not match the VM. Stop the job and acquire a new reservation before continuing. |
| 64 | The command was written incorrectly. |

If a startup option conflicts with a saved session, the command fails and explains how to proceed. It won’t wait for you to respond to a dialog.

#### Wait for the screen in scripts

Screen waits require [View or Control permission](VMInput.md#choose-who-can-do-what).

Use `start --wait-for interactive` to wait until the screen appears ready for input. The guest may still ask you to log in. Plain `start` returns when the virtual machine runs. Use `--wait-for display` for the first frame, which may be black, or `--wait-for-guest` to wait specifically for VirtualBuddyGuest to connect.

This script opens Spotlight and saves a screenshot after the animation finishes. It assumes a macOS guest with automatic login and **Control** permission.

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

Screen waits print a fingerprint on success. To capture one before sending input, use `before=$("$ctl" screenshot "$vm" --fingerprint)`. Fingerprints are valid for the last eight frames returned by `vbctl` on the same live display for up to five minutes. Resizing the display invalidates fingerprints.

Use `--quiet` for just the exit status or `--screenshot` for a full-resolution PNG. With `--json`, you get the fingerprint, dimensions, readiness, and timeout status, plus a Base64 `png` if requested.

Screen waits default to 60 seconds. Set `--timeout` to a positive number of seconds up to 90, including fractions. On timeout, `vbctl` exits with code 7 and leaves the virtual machine running. You still get the requested JSON with `timedOut: true` or the final PNG if available. Only one screen wait can run per virtual machine at a time across `vbctl` and MCP clients.

#### Check input and capture motion in scripts

```sh
vbctl input key "$vm" command+space --observe stable_after_change --screenshot > spotlight.png
vbctl observe-screen "$vm" --recent --duration 1 --fps 5 > replay.json
vbctl observe-screen "$vm" --duration 2 --fps 3 > frames.json
vbctl record-screen "$vm" --duration 3 --fps 10 > guest.mp4
```

`vbctl record-screen` shows the guest pointer when available. Pass `--hide-cursor` to omit it from the movie and any preview frames.

Every input command accepts `--observe changed`, `--observe stable`, or `--observe stable_after_change`. These options wait for a visible change, about a second without significant changes, or both in that order. Use `--timeout` to change the 5-second wait, `--quiet` for the exit status, or `--screenshot` for a PNG. A timeout exits with code 7. With `--json`, add `--frames <number>` to include intermediate images.

`observe-screen` returns JSON with Base64 JPEGs in `media.frames[].jpeg`. For clips of up to 10 seconds, `record-screen --json` includes the selected images in the same format and a Base64 movie in `media.mp4`. Redirect standard output for just the MP4. Use [`--output`](#record-a-longer-video) to save up to 30 minutes to a file at up to 4K and 60 fps. File mode defaults to 30 fps, returns only metadata with `--json` and keeps no frames for `--recent`.

#### Keys and text

With the Finder active in the guest, this script opens Go to Folder, waits for the dialog, enters a path, then presses Return.

```sh
before=$("$ctl" screenshot "$vm" --fingerprint)
"$ctl" input key "$vm" command+shift+g
"$ctl" wait-for-screen "$vm" --since "$before" --timeout 5 --quiet || exit $?
printf '%s' '/Applications/Utilities/' | "$ctl" input type "$vm"
"$ctl" input key "$vm" return
```

- Combine `command`, `option`, `control` and `shift` with a letter, digit, punctuation key, arrow (`up`, `down`, `left`, `right`), `return`, `space`, `tab`, `escape`, `delete`, `forwarddelete`, `home`, `end`, `pageup`, `pagedown` or `f1` through `f12`. Use `shift+=` for plus.
- `input type` accepts a text argument or standard input, including any final newline. Use `printf` to avoid an unintended Return. Each request accepts up to 4096 bytes of printable US ASCII, tabs and line breaks. The whole string is checked before typing. Physical key positions assume a US layout. The guest’s input source and Caps Lock determine the characters you get.

A successful input command means VirtualBuddy sent the events. Check a fresh screenshot to confirm the result. Send one gesture at a time and avoid simultaneous manual input. If you cancel a command or it times out, the guest may already have received part of the text.

## Security

`vbctl` runs the VirtualBuddy executable under another name. It connects to the app over a Unix socket in a folder only your account can open. The socket exists only while command-line access is on. Each side of the socket connection uses an audit token provided by the operating system to verify that the other process has VirtualBuddy’s code signature.

Any process running as your user account on your Mac can run `vbctl`. Enable command-line access only if needed. For agents, prefer using the VirtualBuddy MCP server, which offers better controls over which processes can invoke its tools. Editing these settings in VirtualBuddy requires Touch ID or your password.

For `vbctl`, [automation permissions](VMInput.md) apply to screen capture, screen waits, and input, including `stop --yes`. Other management commands are independent of those permissions. Click **Manage Permissions** in Security settings or open **Automation** in the VM’s settings.

On a managed Mac, your organization can [disable command-line access](ManagedPreferences.md#disable-command-line-access).
