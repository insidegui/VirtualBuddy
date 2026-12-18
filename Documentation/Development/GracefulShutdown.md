# Unattended macOS shutdown with `vbctl stop`

December 18, 2026 · Implementation notes and investigation at `9ed70c5` · [Current CLI](../CommandLine.md) · [DuckDuckGo workflow](DuckDuckGoAutomationResearch.md)

**A host can confirm the macOS power dialog without a person, a guest connection or SSH.** A standalone prototype asked the VM to shut down, recognized the new dialog in the VM’s own window, clicked **Shut Down** once and observed the guest turn itself off. It worked even with the window minimized. This required a live graphical session. I found no Virtualization API that guarantees a prompt-free, orderly shutdown.

**CLI for trusted automation VMs**

```sh
vbctl stop "macOS 27" --yes
```

The `--yes` flag (also `-y`) is the first consumer of the [shared dialog recognizer](#shared-dialog-recognition). Ordinary `stop`, closing a VM and MCP’s `shutdown_vm` do not automatically confirm any dialogs. An application can still block logout. The command should report that it could not finish and leave the decision to the user.

## Why waiting longer doesn’t fix it

[The CLI](../../VirtualBuddy/CommandLine/vbctl/VBCtl.swift) sends a stop request to [the app](../../VirtualBuddy/Automation/Control/ControlRequestHandler.swift). The [lifecycle service](../../VirtualBuddy/Automation/Control/VMAutomationService+Lifecycle.swift) resumes a paused VM so it can respond. [VMController](../../VirtualCore/Source/Virtualization/VMController.swift) and [VMInstance](../../VirtualCore/Source/Virtualization/VMInstance.swift) ultimately call one of two methods.

| Path | What the host knows |
| --- | --- |
| [`requestStop()`](https://developer.apple.com/documentation/virtualization/vzvirtualmachine/requeststop%28%29) | Success means the request was made. The guest decides how to respond. The delegate receives `guestDidStop` when the guest turns itself off. |
| [`stop(completionHandler:)`](https://developer.apple.com/documentation/virtualization/vzvirtualmachine/stop%28completionhandler%3A%29) | The host terminates execution without giving the guest a chance to shut down cleanly. This is `--force`. |

`--wait` observes the controller every 200 ms. It sends no additional input. During [the managed build check](GuestIPDiscovery.md), the macOS 27 guest stayed at the power dialog across 60- and 90-second waits. Choosing **Shut Down** completed shutdown. [Tart’s implementation](https://github.com/openai/tart/blob/main/Sources/tart/Commands/Run.swift#L3242-L3244) and [UTM #5425](https://github.com/utmapp/UTM/issues/5425) describe the same obstacle.

The macOS 27 SDK headers (`VZVirtualMachine.h` and `VZVirtualMachineDelegate.h`) expose no confirmation policy. A local check of the Objective-C methods on `VZVirtualMachine` found no obvious private equivalent either. The Virtualization VM service contains strings related to a power button and a shutdown timeout. Those strings do not establish a way to suppress the guest dialog.

## What worked on a real guest

The test host ran macOS 27.4 (`26D5036g`). Each run used a disposable ASIF overlay on the stopped macOS 27.3 VM’s read-only disk, a copy of its auxiliary storage and a fresh machine identifier. The test VM had a 1600 × 1200 display, an absolute USB pointer and an unlocked English Finder desktop. The source image contained VirtualBuddyGuest, but the prototype had no way to communicate with it. The VM had no network adapter, virtio socket, shared folder or guest installer.

| Experiment | Result |
| --- | --- |
| Plain `requestStop()` | The guest offered **Shut Down**, **Restart**, **Sleep** and **Cancel**. Escape dismissed it. |
| Hold Control–Option–Command through the VM view while calling `requestStop()` | The same dialog appeared with both Mac and USB virtual keyboards. |
| Send those modifiers with virtual key code 127 through the Mac keyboard | No visible response or guest stop during the 28-second observation. |
| Recognize and click **Shut Down**, USB keyboard | `guestDidStop` about 10 seconds after the request, 7 seconds after the click. |
| Repeat with the Mac keyboard | `guestDidStop` after about 13 seconds, 10 seconds after the click. |
| Repeat with the Mac keyboard and the window minimized before the request | Finder frame, then two frames with the new dialog, then `guestDidStop` after about 11 seconds, 8 seconds after the click. The window stayed minimized. |

The three successful runs used public APIs. None reported `didStopWithError` or invoked force stop. The times exclude boot and initial capture and recognition. In the minimized trial, the first capture and recognition cycle began 12 seconds after boot started and returned around the 70-second mark. The signed app also needed most of a minute on its first pass. The default wait is 120 seconds, with a fresh baseline check after a slow first pass. [Apple’s physical keyboard shortcut](https://support.apple.com/en-us/102650) applies to particular keyboards. The experiments give us no basis to rely on it through a VM view.

The prototype captured only its own window using `SCShareableContent.currentProcess`, a desktop-independent window filter and `SCScreenshotManager`. Vision recognized the labels locally. It required one of each, centered and in the expected vertical order, in two frames at least 250 ms apart with a stable target. It converted the **Shut Down** text bounds to view coordinates and sent one mouse move, down and up directly to `VZVirtualMachineView`. No global host events, screenshots on disk or fixed click positions were needed.

**Minimized is different from headless.** AppKit reported `isMiniaturized == true` and `isVisible == false`. The display, view and window remained attached. Ordinary captures through [DisplayGeometry](../../VirtualBuddy/Automation/Control/VMInteractionService.swift) and [VMDisplayCapture](../../VirtualBuddy/Automation/Control/VMDisplayCapture.swift) reject this state. Shutdown opts into minimized capture on macOS 27 and later and checks that the window stays in the same state. The prototype used its own window. Long periods in the Dock and a locked host still need verification.

## Implementation

### Shared dialog recognition

The app hosts an internal [dialog observation session](../../VirtualBuddy/Automation/Control/DialogSession.swift). A feature should be able to ask “Is this dialog present?” or “Did it appear after my request?” without knowing how to capture a frame, run Vision or compare samples. Only the calling feature decides whether to act and what constitutes success.

For example, shutdown needs to locate a specific button in a newly presented power dialog. A future diagnostic could identify a save sheet that is already blocking logout and report that the guest needs attention without retaining the document name or clicking anything. Both should use the same capture, recognition and tracking code.

| Component | Responsibility |
| --- | --- |
| [`VMInteractionService`](../../VirtualBuddy/Automation/Control/VMInteractionService.swift) | Own the live observation. Reuse its per-VM reservations, access checks, activity indicators, [window capture](../../VirtualBuddy/Automation/Control/VMDisplayCapture.swift) and `DisplayGeometry`. Associate each sample with the running instance, display geometry, capture sequence and monotonic time. |
| [Text recognition](../../VirtualBuddy/Automation/Control/ScreenTextRecognition.swift) | Run Vision locally off the main actor on a fresh frame. Return candidate labels, confidence and rectangles to the matcher. Convert Vision’s coordinates once to normalized, top-left guest display coordinates, accounting for any crop and scale. Keep this adapter independent of dialogs so other screen analysis can reuse it. |
| [`DialogDefinition<Role>`](../../VirtualBuddy/Automation/Control/DialogRecognition.swift) | Describe one known dialog in Swift. Group localized label alternatives, required and optional elements, relative layout and confidence thresholds into tested variants. Use typed roles for elements a caller needs to locate. Definitions contain no actions or permission grants. |
| `DialogMatcher` | Evaluate one definition against one frame’s observations with a deterministic function. Return `absent`, `inconclusive(reason)` or a unique `DialogMatch<Role>` containing the variant, element bounds and frame identity. A partial match, conflicting variants, duplicate targets or an unreadable frame cannot establish absence. |
| `DialogTracker` | Compare results across distinct captures. A presence check accepts an existing dialog. An appearance check requires a conclusive `absent` baseline and samples captured after the triggering request. Both require agreement on variant and element positions over a minimum interval. Ignore duplicate or out-of-order samples and reset the stability interval on a mismatch. |

Keep the matcher and tracker independent of AppKit, Vision and the VM lifecycle. A new dialog normally adds one definition and fixtures. Its caller supplies the observation mode, deadline and any action policy. Start with built-in definitions. Defer external templates, arbitrary text searches and general-purpose CLI or MCP actions until a concrete use case warrants them.

### Observation and input boundaries

- **Keep recognition opt-in.** [`ScreenObservation`](../../VirtualBuddy/Automation/Control/ScreenObservation.swift) already provides inexpensive change and stability checks. Leave ordinary screenshots, recordings and screen waits on that path. Tile hashes can help schedule recognition, but a stable screen alone cannot establish a match. Run at most one recognition pass at a time per VM and discard late results.
- **Keep observations private.** Use the service’s in-memory frame path. Share one recognition pass among definitions evaluating the same frame. Discard pixels and recognized text after evaluation. Keep only the structured result for the current operation. Exclude private samples from screenshot history, recording previews, logs and protocol replies.
- **Separate observation from input.** A read-only caller needs [View permission](../VMInput.md). A workflow that can send input must acquire Control and reserve input and observation together before it starts. Coordinate with existing CLI and MCP work through the same service. End the observation if the running instance or display geometry changes. Release reservations on every exit, including revocation, Pause Automation, cancellation and client disconnect.
- **Revalidate before delivery.** For an authorized action, the service must capture a fresh frame, match the same definition and variant again, and verify the requested role still occupies the same region. Recheck the live target, permissions, deadline and any intervening user input. Convert that fresh role’s bounds to guest pixels and use [`VMInputDelivery`](../../VirtualBuddy/Automation/Control/VMInputDelivery.swift) for view mapping. Never accept a cached match as permission or expose a reusable click target.

### First consumer — macOS shutdown

[PowerDialog](../../VirtualBuddy/Automation/Control/MacShutdown.swift) handles the English power dialog. At 3840 × 2160 Vision grouped **File** and **Edit** into one observation. The matcher accepts adjacent menu titles on a single line. For large displays the request crops the menu and the center of the frame before recognition. Independent window capture must scale to fit the requested dimensions. An unscaled image from a smaller window placed the dialog at one third of the frame width instead of the center. The matcher rejected it. With scaling enabled the minimized 4K overlay shut down seven seconds after the click.

1. **Define the power dialog.** The first supported layout is English. Require exactly one each of `.shutDown`, `.restart`, `.sleep` and `.cancel` in a centered vertical stack in that order. Keep those roles and layout rules in the power dialog definition. Only the shutdown workflow selects `.shutDown`.
2. **Make confirmation explicit.** Version 5 of the [control protocol](../../VirtualBuddy/Automation/Control/ControlProtocol.swift) introduced the opt-in flag so an older app cannot silently ignore it. The CLI and app both treat `--yes` as a wait and reject its combination with `--force`. One monotonic deadline covers preflight, capture, recognition, input and shutdown.
3. **Check access and establish a baseline.** Require a macOS 14.4 or later host, macOS guest, command-line access and Control. [`ControlRequestHandler.permissionCheck(for:)`](../../VirtualBuddy/Automation/Control/ControlRequestHandler.swift) supplies the listener’s Control check for `--yes`. Ordinary CLI stop only requires command-line access. The [operation context](../../VirtualBuddy/Automation/Control/VMOperationContext.swift) keeps the observation and click bound to the original VM and caller. After any authorized resume, require a running instance, attached view, working pointer and a recognized, unlocked desktop with the power dialog absent. Reject pre-existing dialogs and inconclusive baselines. Allow minimized capture only for this operation on tested hosts while the window stays minimized. Never bring it to the front.
4. **Send one request.** Subscribe to the current instance’s stop outcome before calling the existing shutdown path. If the guest shuts down on its own, finish without input. Otherwise use the tracker’s new-appearance mode. Require two fresh post-request matches at least 250 ms apart. Allow at most ten seconds from the request through the final verification so an unrelated later prompt cannot qualify.
5. **Confirm once.** Ask the service to revalidate and click the `.shutDown` role once. Abort on ambiguity or interruption. Never send blind Return, retry the click, respond to save, authentication or other-user prompts, or escalate to force.
6. **Report the actual outcome.** Wait for the same instance to report `guestDidStop` and finish teardown. Distinguish a missing dialog from a click followed by a guest that has yet to stop. Preserve timeout exit code 7 and say whether input was sent. Cancellation prevents further input but cannot retract a delivered request or click.

**Observe the same run.** The former predicate, `!controller.state.isActive`, also accepted a saved session and `.stopped(error)`. A concurrent force stop can produce `.stopped(nil)`. Both `--wait` and `--yes` use [`ShutdownTarget`](../../VirtualBuddy/Automation/Control/VMAutomationService+Lifecycle.swift) to track a [`VMRun`](../../VirtualCore/Source/Virtualization/VMInstance.swift) through delegate cleanup. An error, save, force stop or replacement cannot satisfy the wait.

**Safety limit.** A guest application can draw a convincing copy of a system dialog. Pixels cannot authenticate its owner or rule out a change between the last capture and the click. Restrict the feature to explicitly authorized, trusted automation sessions. If the requirement is zero risk of clicking another control, use a cooperative guest path.

## When no display is available

For [DuckDuckGo’s disposable VM hook](https://github.com/duckduckgo/apple-browsers/pull/8809), keep the slot lock through shutdown. If an orderly OS halt is sufficient, the runner already has SSH. It can [verify the guest](GuestIPDiscovery.md#how-duckduckgo-would-use-it) with its pinned host key and expected MAC, then invoke a narrowly authorized, noninteractive `/sbin/shutdown -h now` **inside that guest**. [Apple’s Terminal guide](https://support.apple.com/en-mide/guide/terminal/apd7d247a89-3560-4c3b-a471-3e66ff607040/mac) describes remote administration over SSH. [Tart maintainers](https://github.com/openai/tart/discussions/574) recommend a similar approach. This needs guest privileges and can lose unsaved GUI work. Keep SSH credentials and that choice with the runner.

An SSH banner only establishes readiness. A dropped connection cannot establish shutdown. Observe the same VM from the host before releasing or resetting the slot. Today a runner can poll `vbctl status <uuid> --json` with a deadline and quarantine the slot on uncertainty. A future wait-only operation could observe the instance’s termination reason without sending another power request.

VirtualBuddyGuest could eventually handle a narrowly scoped shutdown request over its existing connection. It would need to be running and authorized. [Apple’s archived loginwindow guidance](https://developer.apple.com/library/archive/documentation/MacOSX/Conceptual/BPSystemStartup/Chapters/Lifecycle.html) warns that direct `kAEShutDown` events can lose unsaved work. Validate the chosen guest mechanism against document prompts before treating it as equivalent to a user choosing **Shut Down**.

## Managed build verification

On December 18, 2026 the signed managed beta ran the command against the macOS 27.3 VM with an automatically resized 1832 × 1660 display. The first attempt with the initial 60-second budget timed out with the dialog open and sent no click. A repeat against that existing dialog returned `invalidState` (exit 5). After dismissing the test dialog, a warm run shut down the guest in about 12 seconds.

After raising the default to 120 seconds and refreshing a slow initial sample, a fresh app launch followed by `vbctl stop "macOS 27" --yes --json` completed in 31 seconds. An independent `status` check reported `stopped`. The guest app was connected during this test. The offline overlay trials above establish the separate evidence about guest communication.

### A timeout with the dialog visible

On the same guest at 800 × 904 in dark mode, `stop --yes` returned exit 7 after the ten-second dialog check. With language correction disabled, Vision repeatedly read **Sleep** as **Sieep** with confidence 1.0. The other three labels matched. Each frame was incomplete, so the tracker never established a stable match. Rendering the same guest resolution in a larger window could hide the problem.

On the same frame, enabling English language correction returned **Sleep** as the top candidate. [ScreenTextRecognition](../../VirtualBuddy/Automation/Control/ScreenTextRecognition.swift) now enables correction and the matcher still requires all four exact labels. The managed build rejected a pre-existing dialog, then completed two shutdowns at a fixed 800 × 904 in about 11 and 20 seconds. With automatic resizing enabled, shutdown took 22 seconds at 1468 × 1660 and 20 seconds at 800 × 904. Each run ended in `stopped`.

## Regression checks

- **Prove reuse before wiring up input.** Alongside [`ScreenObservationTests`](../../VirtualBuddyTests/ScreenObservationTests.swift), run the same matcher and tracker against the power dialog and a synthetic read-only sheet with a horizontal layout. Inject text observations and timestamps. Verify that an existing sheet satisfies a presence check, that only a fresh transition satisfies an appearance check, and that an inconclusive baseline never counts as absence. Neither test needs a VM, Vision or input permission.
- **Test the adapters separately.** Use sanitized images to check Vision output and [coordinate mapping](../../VirtualBuddyTests/VMInputTests.swift) across crops, resolutions and flipped views. Simulate delayed recognition, stale frames, moved controls and permission changes between match and delivery. Assert zero input when revalidation fails, exactly one click for a confirmed target and no private samples in history.
- Reproduce through a signed managed build with a VM that has never had VirtualBuddyGuest installed. Include foreground, obscured and long-minimized windows, different scales, light and dark appearances, supported locales and multiple host and guest releases. Verify that the host’s frontmost app and pointer position stay unchanged.
- Exercise stale and blank frames, partial or duplicate labels, pre-existing dialogs, a locked guest, unsaved documents and another logged-in user. Expect no click outside the initial power dialog and no automatic force stop.
- Race cancellation, revocation, Pause Automation, competing input, resize, VM replacement, save, error and force stop. Verify no late click and no false success. Repeat with two VMs and check the other stays untouched.
