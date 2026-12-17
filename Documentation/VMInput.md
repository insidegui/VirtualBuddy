# Experimental VM input and screenshots

A script or MCP client can see and operate a running VM from the host Mac. The guest needs neither VirtualBuddyGuest nor Device Control (Accessibility) permission. The VM window can stay behind other apps. A live window is required, and screenshots require macOS 14.4 or later on the host.

## Try it from Terminal

1. [Build VirtualBuddy](../README.md#building-from-source) and [turn on command-line access](CommandLine.md#turn-it-on) in that build.
2. Quit VirtualBuddy. Launch that same build with `VB_AUTOMATION_VM` set to one VM's name, UUID or absolute bundle path. The environment variable must be set on the app process. For a build in Applications, use the following commands, substituting the actual path and VM name.

```sh
app=/Applications/VirtualBuddy.app
vm="macOS 27"
ctl="$app/Contents/MacOS/vbctl"
open -g --env "VB_AUTOMATION_VM=$vm" "$app"
"$ctl" start "$vm"
```

Alternatively, set `VB_AUTOMATION_VM` in the Run action of your local Xcode scheme. Start the VM and wait for the guest UI you want to control. To end the experiment, quit VirtualBuddy and launch it normally without the variable.

**Use a test VM and a trusted client.** Anyone running commands as your Mac user can invoke `vbctl` while command-line access is enabled. The launch variable selects a target for this experiment. A process that can launch the app can also set that variable. The client can see the VM window, operate any logged-in account and access anything the guest can reach, including shared folders. [Command-line security settings](CommandLine.md#security) still apply.

## Work in screenshot coordinates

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

Use pixels in the original PNG, starting at `(0, 0)` in the upper left. The PNG dimensions follow the live guest display. Host toolbar and letterbox areas are excluded. Take another screenshot after resizing. Keep the window open and unminimized. Screenshots are captured from the rendered window, so the image may be resampled or show an overlay. The host pointer is hidden. With `--json`, the `png` field contains base64 data.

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

## Connect an MCP client

[Scripts/vm_control.py](../Scripts/vm_control.py) runs a local stdio server for one VM. With `uv` installed, configure your MCP client to run the following command, using absolute paths. The script declares its Python and MCP SDK dependencies. The first run may download them.

```sh
uv run /path/to/VirtualBuddy/Scripts/vm_control.py "macOS 27" --vbctl /Applications/VirtualBuddy.app/Contents/MacOS/vbctl
```

Use the same VM reference and build as above. The server expects VirtualBuddy and the VM to be running. It exposes only `screenshot`, `key`, `type_text`, `move`, `click`, `drag` and `scroll`. The screenshot result is an MCP image. The adapter passes text on standard input and never invokes a shell. Clients that scale images for their models must map coordinates back to the original PNG dimensions.

## What the experiment established

On a macOS 27.4 host and macOS 27.3 guest with a Mac keyboard and trackpad configuration, the existing `VZVirtualMachineView` forwarded synthetic AppKit events even with another host app in front. VirtualBuddy calls the view's responder methods directly. It respects the session's keyboard and pointer toggles and never posts events to the host event stream. ScreenCaptureKit captures the current process's VM window.

A temporary foreground app in the guest confirmed key transitions, modifier releases, button identity, drag coordinates and wheel deltas at 3024 × 1660. With VirtualBuddyGuest quit, a separate MCP test navigated Finder and selected three icons by dragging at a fixed 1600 × 1200 resolution. The guest recorder and SSH were only test instruments.

Two details mattered in the live test.

- AppKit initially gave right and middle clicks button number zero. Setting the button number in the underlying Core Graphics event and converting back to AppKit preserved both the button and window position. The virtual keyboard and pointer also delivered reports out of order when sent back to back. Holding the modifiers for 35 ms on each side of a click produced the expected flags on 12 consecutive clicks after a save and resume. This timing is empirical. The framework provides no guest acknowledgment.
- A trial of the private `VZGraphicsDisplay` screenshot method during startup returned a virtualization error, and Apple's VM process crashed at the time of the request. The implementation uses ScreenCaptureKit exclusively. A window capture very early in boot can return a black frame.

The trackpad configuration also supplies a screen-coordinate pointer. The experiment covers pointer actions and wheel scrolling. It does not synthesize multi-finger touches, pinch or rotation, hold inputs across requests, type arbitrary Unicode or expose an accessibility tree. Other host versions, Linux guests and operation before login remain unverified.
