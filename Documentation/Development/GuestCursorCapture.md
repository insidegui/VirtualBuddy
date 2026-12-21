# Capturing the guest cursor

`vbctl record-screen` includes the guest pointer by default in file recordings, short clips and their previews. `--hide-cursor` suppresses it. [RecordingCursor](../../VirtualBuddy/Automation/Control/RecordingCursor.swift) uses Virtualization.framework’s private renderer inside the VM window, which also works in the Dock. It needs no guest helper or separate video compositing.

## Where the cursor lives

The public SDK and the documentation for [VZVirtualMachineView](https://developer.apple.com/documentation/virtualization/vzvirtualmachineview) and [VZGraphicsDisplay](https://developer.apple.com/documentation/virtualization/vzgraphicsdisplay) expose no guest cursor image or position. [ScreenCaptureKit’s showsCursor](https://developer.apple.com/documentation/screencapturekit/scstreamconfiguration/showscursor) controls the host pointer. [VMInputDelivery](../../VirtualBuddy/Automation/Control/VMInputDelivery.swift) delivers events directly to the VM view, so the host pointer can be somewhere else entirely.

On macOS 27.4 (26D5036g, Apple silicon), the VM view had a direct `_VZFramebufferView` subview. To reproduce the analysis, inspect the Objective-C methods and ivars on that class and follow `presenter:didUpdateCursor:` through `updateCursor` and `layoutCursorView` in the framework.

| Private member | Observed behavior |
| --- | --- |
| `cursor` | Returns an optional `NSCursor` with the image and hot spot scaled to view coordinates. The `_unscaledCursor` ivar holds the guest-sized version. |
| `_currentCursorPosition` | Tracks the hot spot in guest pixels from the top left, even while minimized. This is a C++ `std::optional<CGPoint>` ivar. I found no Objective-C position getter on this view. |
| `showsCursor` / `setShowsCursor:` | Enables the framework’s own `NSImageView` inside the framebuffer. The framework handles scaling, hot spot offsets and the flipped Y axis. Disabling it removes the image view. |

For example, the guest arrow at (640, 480) had a 56 × 80 image and a (10, 10) hot spot. At half scale in a 1,512 × 830 point view, the framework placed the 28 × 40 image at (315, 555). Using its renderer avoids depending on the C++ memory layout.

## Recording lifetime

[VMInteractionService](../../VirtualBuddy/Automation/Control/VMInteractionService.swift) installs the renderer after validating the stream and before starting capture. Only command-line recordings request a cursor setting. MCP, observations and input feedback leave the renderer alone. [VMDisplayCapture](../../VirtualBuddy/Automation/Control/VMDisplayCapture.swift) keeps ScreenCaptureKit’s host pointer disabled.

Check the private class and the Objective-C method signatures before accessing either property. If the framework changes, skip the override and continue capturing the window. Save the original value of `showsCursor` and observe it during recording so changes in the framework’s pointer mode cannot silently undo the requested setting.

When the guest hides its cursor, `cursor` can become nil while the framebuffer still displays its last image. Observing `cursor` lets us switch `showsCursor` off to remove that stale image and back on when a cursor returns. This also works when recording begins with the cursor hidden. The observer reads the latest state on the main actor after the framework finishes its update.

On every exit, including cancellation and authorization failure, remove the observers and restore the original setting. Queued updates must ignore a finished recording. The setting affects the actual view, so a concurrent screenshot may include the pointer. A screen wait cannot start during recording because it shares the capture slot.

## Verification

Tested with the managed build on an M1 Max running macOS 27.4 and a macOS 27.3 guest at 3,024 × 1,660. Use `vbctl window "$vm" --json` to confirm the window state before and after each recording. Repeat with the window visible and minimized.

1. Open a Finder search field. Run `vbctl record-screen "$vm" --duration 6 -o "$file"` and use `vbctl input move` to move between the field and the desktop. Decode the MP4 and check for an I-beam and arrow at the expected positions. Repeat with `--hide-cursor` and verify both are absent.
2. Open Spotlight, move the pointer outside it and start recording. Dismiss Spotlight with Escape. Check that the old arrow disappears. Move over the Finder search field and back to the desktop to verify recovery. Also try starting the recording during the hidden interval.
3. Check short clips with standard output and `--json`, including the JPEG previews. Interrupt a file recording with Control-C and check the partial movie. Take a screenshot after capture to verify that the override ended.

Both the live stream at 60 fps and minimized snapshots at 30 fps captured the expected shape changes. In both window states, Escape cleared the old image and Control-C saved a playable partial movie. A screenshot taken during a recording included the pointer, and a screenshot taken afterward did not.

After dismissing Spotlight, moving across an empty desktop sometimes left the pointer hidden until it entered a text field. Wait for a cursor image from the framework. Reusing the last image or inferring visibility from input alone can bring back the stale arrow.

The [regression tests](../../VirtualBuddyTests/RecordingCursorTests.swift) use a stand-in view with observable properties. Recheck on real VMs after host updates. Other host releases, Linux guests and relative pointer modes remain unverified.
