# Command-Line Tool

`vbctl` controls VirtualBuddy and its virtual machines from Terminal and from scripts. It can start and stop virtual machines, change the settings of running ones, and use features of the [VirtualBuddyGuest app](../README.md#virtualbuddyguest-app) such as dark mode and [service tunnels](ServiceTunnels.md).

## Turn it on

Command-line access is off until you turn it on.

1. Open **VirtualBuddy → Settings → Security** and click **Unlock…**.
2. Turn on **Allow vbctl to control VirtualBuddy**.
3. Click **Install Command-Line Tool…** to link `vbctl` into a folder in your `PATH`.

VirtualBuddy only installs into folders you can already write to, such as `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin` or `~/bin`, and only when they're in the `PATH` your shell sets up. If there's no such folder, it gives you a `sudo ln -s` command to run instead. You can also run the tool without installing it, from inside the app:

```sh
/Applications/VirtualBuddy.app/Contents/MacOS/vbctl --help
```

The installed link follows the app when you move it: VirtualBuddy points the link at its new location the next time it opens.

For tab completion, add the script that `vbctl --generate-completion-script zsh` prints to your shell's completions. `bash` and `fish` are supported the same way.

## Use it

Wherever a command takes `<vm>`, use the virtual machine's name, UUID or bundle path. Names aren't case-sensitive.

When exactly one VM is booted, you can use `booted` instead. For example, `vbctl status booted` shows its details. VirtualBuddy counts VMs that are starting or paused, too. If no VM is booted or more than one is booted, the command exits with code 4. Use `vbctl list --running` to see which VM to specify.

The alias is case-insensitive and takes precedence over a VM named `booted`. Use that VM's UUID or bundle path to select it explicitly.

```sh
vbctl list                              # every virtual machine and its state
vbctl start Sequoia --wait-for-guest    # start, and wait for VirtualBuddyGuest to connect
vbctl guest appearance Sequoia dark     # switch the guest to dark mode
vbctl tunnel add Sequoia host:8080 guest:3000
vbctl display Sequoia --size 2560x1440
vbctl stop Sequoia --wait
```

VirtualBuddy is opened in the background when it isn't running. Pass `--no-launch` to fail instead.

| Command | What it does |
| --- | --- |
| `list` (`ls`) `[--running]` | Lists the virtual machines in the library. |
| `status [<vm>]` | Shows the app's status, or the details of one virtual machine. |
| `reserve <vm> …` | [Reserve the first available VM](#reserve-a-virtual-machine) in the order given. |
| `reserve --base <base> [--create]` | Reserve an available linked VM. Add `--create` to provision a fresh disposable VM. Requires macOS 27. |
| `renew` | Restart the reservation’s idle timeout. |
| `release [--keep]`, `release --trash <vm-uuid>` | End a reservation. By default VirtualBuddy keeps borrowed VMs and moves disposable VMs to the Trash. |
| `library` | Opens the library window. |
| `open <vm>` | Opens a virtual machine's window without starting it. |
| `start` (`boot`) `<vm>` | Starts a virtual machine, continuing from its saved state if it has one and resuming it if it's paused. Use [`--minimized`](#work-with-a-minimized-vm) to keep the window in the Dock. `--recovery`, `--dfu` and `--install-device` choose how it starts. `--discard-saved-state` deletes the saved state first. [`--no-clipboard`](#keep-the-clipboard-separate) isolates a macOS guest’s clipboard. `--wait-for-guest` waits for VirtualBuddyGuest. Use [`--wait-for interactive`](VMInput.md#wait-for-the-screen-in-scripts) to wait for a usable screen or `--wait-for display` for the first frame. |
| `stop <vm> [--wait] [--yes]` | Asks the guest to shut down. `--wait` waits for guest shutdown. [`--yes`](#shut-down-a-macos-guest) confirms the macOS power dialog and implies `--wait`. |
| `stop <vm> --force` | Stops the VM immediately, which can lose data. Incompatible with `--yes`. |
| `pause <vm>`, `resume <vm>` | Pauses or resumes a virtual machine. |
| `save <vm>` | Saves the virtual machine's state and stops it. |
| `guest status <vm> [--wait]` | Shows whether VirtualBuddyGuest is connected. |
| `guest info <vm>` | Shows what the guest last reported about its system. |
| `guest appearance <vm> [dark\|light\|toggle\|auto]` | Shows or changes the guest's appearance. `auto` follows your Mac. |
| `tunnel list <vm>` | Lists service tunnels, and the ones waiting for review. |
| `tunnel add <vm> <listen> <destination> [--wait]` | Adds a service tunnel. |
| `tunnel enable\|disable\|remove <vm> <tunnel>` | Changes a tunnel, named by the end it listens on (`host:8080`) or the start of its ID. |
| `tunnel decline <vm> <tunnel>` | Declines a tunnel that's waiting for review. |
| `display <vm> [--size <w>x<h>] [--ppi <n>] [--auto-resize on\|off]` | Shows or changes the display. |
| `window <vm> [--size <w>x<h>\|--match-display\|--point-accurate\|--fit-screen\|--minimize\|--restore]` | [Shows or resizes the open VM window](#resize-the-vm-window) in host points, or [minimizes and restores it](#work-with-a-minimized-vm). |
| `screenshot <vm> [--fingerprint]` | Writes a PNG to standard output. Use `--fingerprint` to get just a reference for `--since`. Requires macOS 14.4 or later and [View or Control](VMInput.md). |
| `wait-for-screen <vm> [--condition interactive\|changed\|stable] [--since <fingerprint>] [--screenshot]` | [Waits for an interactive screen, a change, or a stable image](VMInput.md#wait-for-the-screen-in-scripts). Requires macOS 14.4 or later and [View or Control](VMInput.md). |
| `observe-screen <vm> [--duration <seconds>] [--fps <rate>] [--recent]` | Returns up to 12 timestamped JPEGs in JSON. Requires [View or Control](VMInput.md#observe-and-record-the-screen). |
| `record-screen <vm> [--duration <seconds>] [--fps <rate>] [--hide-cursor] [--output <path>]` | Writes a silent MP4 to standard output or [records a longer video to a file](#record-a-longer-video). Requires [View or Control](VMInput.md#observe-and-record-the-screen). |
| `record-screen <vm> --stop` | Asks the active file recording to finish early. Wait for the original command to finish saving. |
| `input key\|type\|move\|click\|drag\|scroll <vm> …` | Sends keyboard or pointer input. Add [`--observe stable_after_change`](VMInput.md#check-input-and-capture-motion-in-scripts) to wait for the result. Requires Control. |
| `mcp [--vm <uuid>] [--no-launch]` | Runs the [local MCP server](VMInput.md#connect-an-mcp-client) over stdio on macOS 15 or later. Has its own access switch. |
| `share list\|add\|remove <vm> [<path>] [--read-only]` | Manages shared folders. |
| `network status\|reconnect <vm>`, `network bridge <vm> <interface>` | Manages the network. |
| `network ip <vm> [--wait] [--mac <address>]` | Prints the [guest’s DHCP IPv4 address](#guest-ip-and-ssh). Add `--wait` to wait for a lease. |
| `network wait-for-ssh <vm> [--port <port>] [--mac <address>]` | Prints the IPv4 address once the guest’s [SSH server responds](#guest-ip-and-ssh). The default port is 22. |
| `usb list <vm>`, `usb attach\|detach <vm> <device>` | Attaches USB devices connected to your Mac. Requires macOS 27. |
| `base list` | Lists the base images in the library. |
| `base create <vm> [--name <name>]` | Creates a base image from a macOS virtual machine that's shut down. Requires macOS 27. |
| `create <name> --base <base> [--start]` | Creates a virtual machine from a base image. Requires macOS 27. |
| `reset <vm>` | Resets a virtual machine to the base image it was created from, deleting everything it changed. |

Changing the display, shared folders, network and USB devices applies to a running virtual machine. `vbctl help <command>` describes each command in full.

### Work with a minimized VM

```sh
vbctl start Sequoia --minimized --wait-for interactive
vbctl window Sequoia --json
vbctl screenshot Sequoia > desktop.png
vbctl window Sequoia --restore
vbctl window Sequoia --minimize
```

Use `--minimized` to start in the Dock or minimize an existing session. Read `minimized` in the JSON result of `vbctl window`. A minimized VM still needs an open window and a graphical session. Keep your Mac awake.

On macOS 27 or later, screen waits, screenshots, observations and recordings work while the VM stays minimized. On older hosts, restore the window for capture. Finish recording before changing the window state or size, then take a fresh screenshot for input.

### Record a longer video

`record-screen` includes the guest pointer by default when the VM makes it available, even with the window minimized. Screenshots taken during recording can also show the pointer. Use `--hide-cursor` to omit it from the recording, including short clips and their preview frames.

With `--output` (or `-o`), choose a new file and a duration of 1–1800 seconds. The default is 3 seconds at 30 fps. Use `--fps` to choose 1–60 frames per second. With `--json`, the result contains `startedAt`, `duration`, `fps`, `width`, `height` and `byteCount`. The video stays out of the JSON.

```sh
vbctl record-screen Sequoia --duration 120 --output run.mp4 --json
vbctl record-screen Sequoia --duration 15 --fps 60 --hide-cursor -o animation.mp4
```

The silent H.264 MP4 uses the guest display size, scaled down if needed to fit 3840 × 2160 pixels (2160 × 3840 in portrait). Dimensions are rounded to even pixels. Capture uses the VM window, so a small window can limit detail. For sharper text, [match the window to the display](#resize-the-vm-window) before recording.

VirtualBuddy adjusts the target bitrate for the resolution, frame rate and requested duration. Longer runs can have less detail to stay within 1 GiB. If the encoder exceeds that limit, the command fails.

The frame rate describes the movie timeline. The recorder repeats frames when the guest is idle or capture falls behind. This can happen more often when the window is minimized. File recordings don't populate `observe-screen --recent`.

**Press Control-C to finish a file recording early and save what you've captured.** Keep the terminal open until `vbctl` finishes saving. With `--output`, a successful save exits with status 0 and `--json` reports the actual duration. Closing the terminal or killing the process can lose the recording.

In scripts, you can start recording in the background and finish early with `--stop` once recording begins. Pass the same reservation to both commands when the VM is reserved.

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

Wait for the recording command to exit successfully before using the file or releasing the VM. The app encodes to private temporary storage. The tool saves the completed movie without replacing an existing file. Allow room for both copies during transfer. Losing access, releasing the reservation, disconnecting or changing the display can interrupt the recording. An interrupted transfer leaves the destination untouched.

Without `--output`, clips are limited to 10 seconds at 1–10 fps (default 10) and fit within 1280 × 1280 pixels. Redirect standard output for an MP4 or add `--json` to include the movie and up to six JPEG previews. MCP’s `record_screen` uses the same limits.

### Resize the VM window

`vbctl window` measures the content area in points on your Mac, excluding the title bar and toolbar. It leaves the VM’s display settings alone. With automatic resizing on, the guest can adjust its resolution as the window changes.

```sh
vbctl window Sequoia --size 1280x720
vbctl window Sequoia --match-display
vbctl window Sequoia --json
```

`--match-display` works like **Window → Pixel Accurate**. For example, a configured resolution of 1920 × 1080 pixels calls for 960 × 540 points on a 2× display, even if the guest currently follows a larger window. Use `--point-accurate` for one host point per configured pixel or `--fit-screen` to fit the configured proportions to the available screen.

Open the VM window first with `vbctl open Sequoia` if needed. To resize it, restore it from the Dock, exit full screen, and dismiss any sheets. The window is centered on its current screen. The result gives the actual size after window and screen limits. With `--json`, read `width`, `height`, and `backingScaleFactor`. Wait for the guest to adjust and take a fresh screenshot before sending pointer input.

### Keep the clipboard separate

For tests that copy, paste or clear the clipboard, start a macOS VM with sharing off. You can still wait for VirtualBuddyGuest, use Service Tunnels and read guest system information.

```sh
vbctl start Sequoia --no-clipboard --wait-for-guest --timeout 90
vbctl status Sequoia --json
```

Check that `machine.clipboardSharingEnabled` is `false`. While running or paused, this field reports the setting for the current session. While stopped, it reports the VM’s configuration. Sharing also requires a connected guest app.

`--wait-for-guest` returns when the app connects. The first system report can arrive a little later. If you need details about this boot, check `reportedAt` in `vbctl guest info Sequoia --json` before relying on them.

`--no-clipboard` blocks the initial copy from your Mac and all later updates in both directions, including after a reconnect. It leaves existing clipboard contents alone. If the VM is already running or paused with sharing enabled, the command fails. Shut down the guest before trying again.

Saving and restoring an isolated session keeps sharing off. You can also restore a previously shared session with `--no-clipboard`. The next fresh boot uses the VM’s settings. To keep sharing off across boots, turn off **Sharing → Share Clipboard** while the VM is shut down. For Linux guests, use that setting instead of the flag.

### Shut down a macOS guest

```sh
vbctl stop "CI Runner" --yes
```

Use `--yes` (or `-y`) only on a trusted macOS VM. It requires a Mac running macOS 14.4 or later, [Control permission](VMInput.md#choose-who-can-do-what), an attached pointer and an unlocked English desktop with the **File** and **Edit** menus visible. Keep the VM window open. It can be behind other windows. On macOS 27 or later, VirtualBuddy also tries to read a minimized window. No SSH connection or VirtualBuddyGuest installation is needed.

VirtualBuddy checks the screen locally, asks the guest to shut down, then looks briefly for a new power dialog with **Shut Down**, **Restart**, **Sleep** and **Cancel**. It clicks **Shut Down** once if the dialog is stable and still matches. A guest app could imitate this dialog. Avoid interacting with the VM or resizing its display during the check.

The command waits up to 120 seconds by default, including the screen checks. The first attempt after opening VirtualBuddy can take longer while text recognition starts. It can return earlier if it can’t verify the dialog. It never forces the VM off or answers save prompts. If it times out (exit code 7), check the VM before retrying. The guest may still be shutting down. Plain `stop` and `stop --wait` never read the display or send input.

### Guest IP and SSH

Use these commands with a running virtual machine on the default NAT network. Neither requires VirtualBuddyGuest, screen access or an open desktop session.

```sh
vbctl network ip Sequoia
vbctl network ip Sequoia --wait --timeout 30 --json
vbctl network wait-for-ssh Sequoia --port 2222
```

`network ip` checks your Mac’s DHCP leases and network routes without contacting the guest. A lease can survive a reboot. To check that SSH is answering, turn on **Remote Login** in the guest or run an SSH server. Both `network ip --wait` and `network wait-for-ssh` wait up to 60 seconds by default. Use `--timeout` to change the total wait, including address discovery.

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

An end of a tunnel is written as the side it's on, followed by a TCP port or the path of a Unix socket. The first end is where the tunnel listens, and the second is the service it connects to.

```sh
vbctl tunnel add Sequoia host:8080 guest:3000        # open the guest's port 3000 at localhost:8080 on your Mac
vbctl tunnel add Sequoia guest:5432 host:5432        # let the guest reach a database on your Mac
vbctl tunnel add Sequoia host:tcp6:8080 guest:tcp6:3000
vbctl tunnel add Sequoia guest:/tmp/agent.sock host:/Users/me/.agent.sock
```

`vbctl` never approves a tunnel. What happens to a tunnel it adds depends on **Settings → Security → Tunnel review**, the same as for a tunnel a virtual machine requests:

- If the tunnel doesn't have to be reviewed, it's added right away.
- If it does, and VirtualBuddyGuest is connected, the tunnel waits in VirtualBuddy for you to review it. `vbctl` exits with code 8, or waits for your decision with `--wait`.
- If it does, and there's nowhere for it to wait, nothing is changed and `vbctl` exits with code 8. Add the tunnel in the virtual machine's settings instead.

Turning a tunnel off and removing it never need a review. Turning one on follows the review level.

### Base images

A base image is a sealed copy of a virtual machine's disk. Virtual machines created from it share that disk and only store what they change, so they're created immediately and take up little space. A base image is referred to the same way as a virtual machine: by its name, its UUID or the path of its bundle.

```sh
vbctl base create Sequoia --name "Sequoia Clean"     # the virtual machine is left as it is
vbctl create "CI Runner" --base "Sequoia Clean" --start
vbctl stop "CI Runner" --wait
vbctl reset "CI Runner"                              # back to how the base image left it
```

Every virtual machine created from a base image starts out with the same accounts, apps and settings, so sign out of iCloud and other services in the guest before creating the base image. `reset` can't be undone: it deletes everything the virtual machine changed, including its saved state.

### Reserve a virtual machine

Use a reservation when two jobs could pick the same VM. Enable command-line access once. Each job chooses its own candidates by name, UUID or bundle path.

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

**Between runs** you can use `vbctl reset "$vm"` on a stopped linked VM. This discards its changes and saved state. The VM keeps its identity and reservation. Reset does not undo writes to shared folders or external services.

**On release** VirtualBuddy leaves borrowed machines alone. For a disposable VM, shut down without saving first. If it’s running or saved, `release` fails and you still own it. Use `release --keep` to leave a normal library VM for inspection. To remove a borrowed VM deliberately, use `release --trash "$vm"` with its exact UUID. Release never forces a shutdown.

**On timeout** the default is one hour of inactivity. Set `reserve --ttl <seconds>` to change it. Owner commands refresh the timeout and keep the reservation alive while they run. For long builds or SSH-only work, call `vbctl renew` periodically. Closing the tool does not release a reservation. On expiry VirtualBuddy keeps borrowed VMs and trashes only verified, stopped, unsaved disposable VMs. A running or saved VM stays in the library even after it later stops.

**While reserved** other scripts can see the state, `reserved`, `reservationExpiresAt` and `baseUUID` in `list` and `status`, without the reservation ID or guest details. MCP cannot see or control the VM. To interrupt a job and keep its VM, choose **Take Over** from the VM’s library context menu or window toolbar. The previous owner’s commands will fail. Reservations coordinate VirtualBuddy clients. They grant no new permissions and cannot prevent direct SSH connections or file access.

**If the reservation journal is unreadable**, VirtualBuddy can’t verify which VMs are available. The JSON output of `list` and `status` marks them as reserved without an expiry and hides guest details. A reservation attempt reports the affected file. Use a compatible version of VirtualBuddy if another build wrote the file. If the file is damaged, stop any jobs using the library before restoring a known good backup. Deleting the journal would discard active reservations.

### Scripts

Add `--json` to any command for output that's meant to be parsed, `--quiet` to leave out progress and confirmations, and `--timeout <seconds>` to limit how long a command waits, up to 86,400 seconds (one day). Without a timeout, commands wait indefinitely unless they specify a default. Errors go to standard error, as JSON with a `code` and a `message` when `--json` is used.

| Exit code | Meaning |
| --- | --- |
| 0 | Success. |
| 1 | The command failed. |
| 3 | Command-line access is off, or VirtualBuddy couldn't be reached. |
| 4 | No match or an ambiguous result, including an unavailable or conflicting guest address. |
| 5 | The virtual machine is in the wrong state for the command. |
| 6 | VirtualBuddyGuest isn't connected, or the feature isn't supported. |
| 7 | Timed out. |
| 8 | A review is needed in VirtualBuddy, or your organization doesn't allow it. |
| 9 | `busy`. No candidate is available, or another job owns the VM. |
| 10 | `reservationLost`. The ID is stale or does not match the VM. Stop the job and acquire a new reservation before continuing. |
| 64 | The command was written incorrectly. |

Commands never wait for a decision in the app. A start that would normally ask something, such as what to do with a saved state that the chosen boot options can't continue from, fails with an explanation of what to pass or where to decide.

## Security

`vbctl` is VirtualBuddy's own executable under another name, and talks to the app over a Unix socket in a folder only your account can open. The socket exists only while command-line access is on. For every connection, the app checks the code signature of the process on the other end and only answers its own executable, and `vbctl` checks the app the same way.

That check establishes what's talking to the app, not what started it. While command-line access is on, anything running as you can run `vbctl`. For that reason:

- The setting is off by default, and changing it requires Touch ID or your account password.
- `vbctl` can't change security settings, approve deep link clients, or approve service tunnels.
- Service tunnels it adds are reviewed at the level you chose.

MCP has its own socket and switch in Security settings. The signed helper can request only approved automation actions. For `vbctl`, screen capture, screen waits and input require [automation permissions](VMInput.md). This includes `stop --yes`. Other management commands keep their existing permissions. Choose **Manage Permissions…** in Security settings or **Automation** in the virtual machine’s settings.

On a managed Mac, your organization can [disable command-line access](ManagedPreferences.md#disable-command-line-access).
