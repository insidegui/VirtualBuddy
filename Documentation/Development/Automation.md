# Adding VM automation to VirtualBuddy

The app gives `vbctl` and MCP [one instance of `VMInteractionService`](../../VirtualBuddy/Bootstrap/VirtualBuddyAppDelegate.swift). Implement the VM operation once. Each interface explicitly chooses which operations, arguments and results to expose.

The [reservation coordinator](../../VirtualCore/Source/Virtualization/VMReservationCoordinator.swift) coordinates ownership across commands and boots. Include new CLI operations in `ControlCommand.target` so admission covers work and reply delivery. MCP excludes reserved VMs even for pinned requests. Keep the shorter input, capture and lifecycle locks inside that scope. See [VM reservations](VMReservations.md#where-to-enforce-exclusivity).

## Follow an existing operation

For example, `vbctl observe-screen` and MCP’s `observe_screen` both create a [`ScreenCaptureRequest`](../../AutomationProtocol/ScreenMedia.swift). Its defaults and limits drive the [command-line options](../../VirtualBuddy/CommandLine/vbctl/InputCommands.swift), the [MCP tool schema and parser](../../VirtualBuddyMCP/AutomationTools.swift), and validation in the app. Both handlers call [`capture(_:in:)`](../../VirtualBuddy/Automation/Control/VMInteractionService.swift). That method owns the reservation, checks the live session, records activity and returns the frames. Each handler encodes its own reply.

For a lifecycle change, follow [`pause(_:)` or `start(_:options:discardSavedState:isolateClipboard:waitFor:timeout:includePNG:)`](../../VirtualBuddy/Automation/Control/VMAutomationService+Lifecycle.swift). For a new status field, collect the [host facts](../../VirtualBuddy/Automation/Control/VMAutomationService+Status.swift) once and choose which fields each handler may disclose. For example, both interfaces report `clipboardSharingEnabled`, while only the CLI accepts a per-run isolation option.

## Review each interface separately

| Decision | [Command-line handler](../../VirtualBuddy/Automation/Control/ControlRequestHandler.swift) | [MCP server](../../VirtualBuddy/Automation/Control/MCPControlServer.swift) |
| --- | --- | --- |
| Target | Resolve the reference, including `booted`, and keep the original VM throughout the operation. | Verify the agent and resolve an exact, unique UUID with access. Omit unavailable VMs from listings. |
| Permission | Review `permissionCheck(for:)`. Ordinary management uses command-line access. Screen reads require View. Input and `stop --yes` require Control. | Set `AutomationRequest.Action.permission`. Review the tool annotation and both pinned and unpinned schemas. |
| Results | Preserve script-facing output, detailed errors and exit codes. | Return only approved fields and safe errors. Keep underlying lifecycle errors and VM paths private. |
| Display | Use native pixels. | Use scaled pixels and require current geometry for positioned input. |

Build the [operation context](../../VirtualBuddy/Automation/Control/VMOperationContext.swift) in the host after resolving the target. Recheck authorization after waits and before side effects. Keep capture history scoped to the interface and VM. Review activity recording separately for each caller. For example, MCP records a start, while a CLI start with a screen wait records the wait.

## Verify the change

Exercise both handlers with the same VM in [MCPAutomationTests](../../VirtualBuddyTests/MCPAutomationTests.swift). Check successful requests, denied access, revocation and what each caller can learn from a failure. Check CLI parsing in [ControlProtocolTests](../../VirtualBuddyTests/ControlProtocolTests.swift) and the packaged helper’s tool descriptions and schemas in [MCPStdioTests](../../VirtualBuddyTests/MCPStdioTests.swift). For live operations, verify the result from the other interface too.
