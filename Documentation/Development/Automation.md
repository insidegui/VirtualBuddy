# Adding VM automation to VirtualBuddy

The app gives `vbctl` and MCP [one instance of `VMInteractionService`](../../VirtualBuddy/Bootstrap/VirtualBuddyAppDelegate.swift). Implement the VM operation once. Each interface explicitly chooses which operations, arguments and results to expose.

The [reservation coordinator](../../VirtualCore/Source/Virtualization/VMReservationCoordinator.swift) coordinates ownership across commands and boots. Include new CLI operations in `ControlCommand.target` so admission covers work and reply delivery. MCP excludes reserved VMs even for pinned requests. Keep the shorter input, capture and lifecycle locks inside that scope. See [VM reservations](VMReservations.md#where-to-enforce-exclusivity).

## Follow an existing operation

For example, `vbctl observe-screen` and MCP’s `observe_screen` both create a [`ScreenCaptureRequest`](../../AutomationProtocol/ScreenMedia.swift). Its defaults and limits drive the [command-line options](../../VirtualBuddy/CommandLine/vbctl/InputCommands.swift), the [MCP tool schema and parser](../../VirtualBuddyMCP/AutomationTools.swift), and validation in the app. Both handlers call [`capture(_:in:)`](../../VirtualBuddy/Automation/Control/VMInteractionService.swift). That method owns the reservation, checks the live session, records activity and returns the frames. Each handler encodes its own reply.

For a lifecycle change, follow [`pause(_:)` or `start(_:options:discardSavedState:isolateClipboard:waitFor:timeout:includePNG:)`](../../VirtualBuddy/Automation/Control/VMAutomationService+Lifecycle.swift). For a new status field, collect the [host facts](../../VirtualBuddy/Automation/Control/VMAutomationService+Status.swift) once and choose which fields each handler may disclose. For example, both interfaces report `clipboardSharingEnabled`, while only the CLI accepts a per-run isolation option.

## Start an action from a VM window

On a Mac with macOS 14.4 or later, a built-in action can read the guest display and send input. The user authorizes one run by choosing the action in VirtualBuddy. This works with command-line and MCP access turned off and leaves the VM’s saved permissions unchanged.

1. Implement [`VMUserAction`](../../VirtualBuddy/Automation/Control/VMUserAction.swift) in the app target. In `validate(for:)`, check the action’s requirements, including managed preferences. VirtualBuddy repeats this check before capturing the display and sending input.
2. In `perform(in:until:)`, use the supplied [dialog session](../../VirtualBuddy/Automation/Control/DialogSession.swift) and deadline. Verify the target on a fresh frame before sending input. Keep recognized text within the action and out of logs and error messages.
3. In the [app delegate](../../VirtualBuddy/Bootstrap/VirtualBuddyAppDelegate.swift), give the control a callback for that specific action. Call `startUserAction(_:in:)` synchronously with the window’s session. Keep the returned task so the user can cancel it.

The action ends if the user interacts with the VM or pauses automation. A new boot or a change to the display invalidates the session. To try again, let the user choose the action again.

Keep this entry point out of URL handlers, `vbctl`, and MCP. If an external interface offers the same operation, use its own `VMOperationContext` and require Control for input.

## Review each interface separately

| Decision | [Command-line handler](../../VirtualBuddy/Automation/Control/ControlRequestHandler.swift) | [MCP server](../../VirtualBuddy/Automation/Control/MCPControlServer.swift) |
| --- | --- | --- |
| Target | Resolve the reference, including `booted`, and keep the original VM throughout the operation. | Verify the agent and resolve an exact, unique UUID with access. Omit unavailable VMs from listings. |
| Permission | Review `permissionCheck(for:)`. Ordinary management uses command-line access. Screen reads require View. Input and `stop --yes` require Control. | Set `AutomationRequest.Action.permission`. Review the tool annotation and both pinned and unpinned schemas. |
| Results | Preserve script-facing output, detailed errors and exit codes. | Return only approved fields and safe errors. Keep underlying lifecycle errors and VM paths private. |
| Display | Use native pixels. | Use scaled pixels and require current geometry for positioned input. |

Build the [operation context](../../VirtualBuddy/Automation/Control/VMOperationContext.swift) in the host after resolving the target. Recheck authorization after waits and before side effects. Keep capture history scoped to the interface and VM. Review activity recording separately for each caller. For example, MCP records a start, while a CLI start with a screen wait records the wait.

## Capture a minimized guest

On macOS 27 and later, [DisplayGeometry](../../VirtualBuddy/Automation/Control/VMInteractionService.swift) accepts an attached display in the Dock. The original window, display, frame and minimized state must still match. Changing the window state invalidates pointer geometry and screen history. AppKit can return before a Dock animation completes, so wait for the actual state before replying to the caller.

During testing on macOS 27, a live ScreenCaptureKit stream stopped delivering frames in the Dock even though individual window screenshots continued to update. [ScreenStream](../../VirtualBuddy/Automation/Control/ScreenStream.swift) uses a live stream for ordinary windows and `SCScreenshotManager` for minimized ones. Both sources use the guest crop and exclude child windows. Observations and inline clips sample up to ten times per second into the same bounded JPEG timeline. A minimized session still needs an attached display.

For `vbctl record-screen`, [RecordingCursor](../../VirtualBuddy/Automation/Control/RecordingCursor.swift) controls the guest pointer for the lifetime of the stream. Keep ScreenCaptureKit’s host pointer off. See [Capturing the guest cursor](GuestCursorCapture.md) for the private API checks, stale image workaround and verification steps.

## Save longer recordings

The [file recording command](../CommandLine.md#record-a-longer-video) uses the same View checks, activity indication, capture slot and reservation as short clips. The original connection owns the recording until delivery. On SIGINT, `vbctl` sends one ETX byte on that connection and continues reading the movie. The server accepts this byte only for file recordings. It sets the same finish flag as `--stop` without resolving the VM again. Disconnecting or losing access still cancels the capture.

[ScreenRecording](../../VirtualBuddy/Automation/Control/ScreenRecording.swift) passes the original pixel buffers to AVAssetWriter with explicit sample timing. File mode skips visual analysis, JPEG conversion and replay history. It fits the guest into a landscape or portrait 4K frame with even dimensions. The H.264 target scales with pixel count and the square root of the frame rate, starting at about 7.5 Mbps for 1080p30. The requested duration limits the target to 90% of the 1 GiB budget. Check the actual size during encoding and before transfer because the average bitrate is a target.

The movie clock samples the last complete frame from a live stream. For a minimized window, schedule each screenshot at its presentation time. A single snapshot can take longer than one frame interval, so up to three requests overlap. Consume them in order, recheck access and repeat the last frame for a missed deadline. A capture error must interrupt the recording. Cancel outstanding requests when the recording ends.

Only short clips use `ScreenMedia` and its embedded previews. For file mode the app removes the temporary path, retains an open descriptor and sends metadata followed by bounded chunks over the authenticated socket. The CLI publishes the completed movie without replacing an existing file. Neither endpoint sends a file path to the other. Keep large file transfers out of MCP.

### Minimized recording benchmark

The managed debug build ran on an M1 Max with 32 GB of memory and macOS 27.4. A disposable macOS 27.3 VM ran a local Safari canvas animation. The host window stayed minimized at 960 × 540 points with a 2× backing scale. The guest display was set to each output size. These results measure motion in this workload. The 4K run measures the encoded raster, and the smaller host window can limit actual detail.

| Guest display | Requested fps | Distinct frames in each 10 s run | Mean distinct fps | Longest hold | Mean video bitrate |
| --- | ---: | --- | ---: | ---: | ---: |
| 1920 × 1080 | 30 | 299, 300, 300 | 29.97 | 2 frames | 4.4 Mbps |
| 1920 × 1080 | 60 | 592, 590, 594 | 59.20 | 2 frames | 7.4 Mbps |
| 3840 × 2160 | 30 | 300, 290, 299 | 29.63 | 8 frames | 10.5 Mbps |
| 3840 × 2160 | 60 | 431, 473, 470 | 45.80 | 20 frames | 20.9 Mbps |

To repeat the measurement, increment a counter on every guest `requestAnimationFrame` and paint its low 14 bits as black or white bars alongside a moving marker. Alternate 60 and 30 fps runs using `vbctl record-screen "$vm" --duration 10 --fps "$fps" -o "$file"`. Check the window state before and after. Decode every MP4 frame, sample each bar at its center, and count distinct counter values in each run. Account for wraparound when checking that the counter moves forward. The guest animation advanced at about 60 Hz in these runs.

Every movie contained 300 or 600 frames as requested. The longest hold counts consecutive output frames showing the same counter value, including the first. At 4K60 the longest hold lasted a third of a second. Prefer 1080p for smooth motion at 60 fps on similar hardware. Increasing the movie rate alone cannot guarantee distinct guest updates.

## Verify the change

Exercise both handlers with the same VM in [MCPAutomationTests](../../VirtualBuddyTests/MCPAutomationTests.swift). Check successful requests, denied access, revocation and what each caller can learn from a failure. Check CLI parsing in [ControlProtocolTests](../../VirtualBuddyTests/ControlProtocolTests.swift) and the packaged helper’s tool descriptions and schemas in [MCPStdioTests](../../VirtualBuddyTests/MCPStdioTests.swift). For live operations, verify the result from the other interface too.
