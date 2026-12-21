# Exclusive VM reservations for automation

Implementation notes · [CLI usage](../CommandLine.md#reserve-a-virtual-machine) · [Shared automation architecture](Automation.md) · [DuckDuckGo workflow](DuckDuckGoAutomationResearch.md)

**The caller chooses the candidates. VirtualBuddy atomically reserves one VM for the run.** A job can borrow an existing machine or ask VirtualBuddy to create a disposable one from a base image.

Use existing command-line access. There is no pool to register in Settings, separate permission to grant, or configuration profile to maintain. A reservation coordinates access across commands, reboots and resets. It grants no additional authority.

## Choose a VM

| Command | Selection | Default on release |
| --- | --- | --- |
| `vbctl reserve vm-1 vm-2 --json` | First available VM in the caller’s order. One argument requests that specific VM. | Keep the VM and its changes. |
| `vbctl reserve --base "Browser Testing" --json` | Any available existing VM linked to that base. | Keep the VM and its changes. |
| `vbctl reserve --base "Browser Testing" --create --json` | Always provision a new linked VM, even if an existing one is free. | Move only the VM created by this reservation to the Trash. |

Accept the usual names, UUIDs and paths. Require either an explicit list or one base. Reject `--create` without a base. Never broaden the search beyond the caller’s selection. Resolve ambiguous references before claiming anything. Deduplicate candidates by VM identity.

- Return a stopped VM. Skip occupied machines, including running, paused, reserved or transitioning VMs and bundles undergoing conflicting work. Leave saved sessions alone and exclude them from automatic selection. A caller can explicitly name a saved VM to continue it with normal `start` semantics. Surface recovery errors without discarding state.
- A base match establishes lineage. An existing VM can still contain changes. Only an explicit `vbctl reset` discards those changes. For a guaranteed fresh guest, use `--create`. No reservation requires a particular network layout, shared folder policy, guest app, clipboard setting or USB configuration.
- Explicit selection works independently of base images, including for standalone VMs. Linked creation and reset use the existing [base image requirements](../CommandLine.md#base-images) on macOS 27 or later. A reservation does not guarantee the host has capacity to boot another VM.
- Return a distinct `busy` result when candidates exist but none are available. Use the existing missing, ambiguous, invalid-state and unsupported errors where applicable. A missing base or an empty set of linked VMs must never trigger implicit creation.

## Use the reservation

Return `reservationID`, `vmUUID`, `name`, optional `baseUUID`, `created` and `expiresAt` in the acquisition JSON. Let a script export `VBCTL_RESERVATION` once in the job’s environment. An explicit `--reservation <id>` takes precedence for callers coordinating several runs. Existing VM commands keep their usual arguments. The host checks that the target matches the reservation. No client-managed lock or ticket file is required.

This example shows the successful path for a trusted, unlocked English macOS guest with Control permission for [`stop --yes`](GracefulShutdown.md). The runner owns failure handling and evidence collection.

```sh
set -eu
claim=$(vbctl reserve --base "Browser Testing" --create --json)
vm=$(printf '%s' "$claim" | plutil -extract vmUUID raw -o - -)
VBCTL_RESERVATION=$(printf '%s' "$claim" | plutil -extract reservationID raw -o - -)
export VBCTL_RESERVATION

for revision in base change
do
    vbctl start "$vm" --no-clipboard
    endpoint=$(vbctl network wait-for-ssh "$vm" --timeout 90 --json)
    # Verify the SSH host key and guest MAC, run this revision and export evidence.
    # Close SSH sessions and background helpers before shutdown.
    vbctl stop "$vm" --yes --timeout 120
    if [ "$revision" = base ]
    then
        vbctl reset "$vm"
    fi
done

vbctl release
unset VBCTL_RESERVATION
```

Replacing the acquisition command with `vbctl reserve vm-1 vm-2 --json` borrows a VM. Only keep the explicit reset in that example if the caller intends to discard that VM’s changes and knows it is linked. For a stateful job, skip reset entirely. Clipboard isolation and SSH readiness remain independent options.

New guests follow the existing [automation defaults](../VMInput.md#choose-who-can-do-what). A runner without Control can still reserve, boot and use SSH. It can request shutdown inside the guest and wait for `vbctl status` to report a stopped VM before releasing it. On a failed proof or blocked shutdown, use `vbctl release --keep` to preserve the machine for diagnosis.

### Finish a run

| Action | Existing VM | VM created with `--create` |
| --- | --- | --- |
| `vbctl reset "$vm"` | Reset a stopped linked VM to its verified base. | Same. The reservation survives and the VM remains disposable. |
| `vbctl release` | Give up ownership without changing power, configuration or disks. | Trash the stopped guest. If it is still running, return an error and retain ownership so the caller can stop it or keep it. |
| `vbctl release --keep` | Same as ordinary release. | Cancel automatic disposal and leave a regular library VM for inspection or reuse. |
| `vbctl release --trash "$vm"` | Explicitly request removal of this exact stopped VM by UUID. | Same result as ordinary release. |

Default release never resets or removes a borrowed VM. Require the exact claimed UUID for explicit removal, even when selection used a name. Never force a shutdown as part of release. A failed job can keep its VM for investigation. A failed removal must be reported and leave a retry or keep path. Only report successful disposal after the library confirms it.

## Create a disposable VM on demand

Implement `--create` as **one host operation**. Running `vbctl create` and then `vbctl reserve` as separate commands leaves a gap in which a second caller can use the new VM.

1. Resolve the requested base once and record its UUID and directory identity. Allocate a fresh reservation ID and unique destination under the current library. Claim that destination before yielding, and protect the base from removal during provisioning. Independent requests for the same base can create different VMs.
2. Reuse [`LinkedVMProvisioner`](../../VirtualCore/Source/BaseImages/LinkedVMProvisioner.swift). It prepares a hidden bundle, generates a fresh UUID, machine identifier and MAC addresses, and links the boot disk to the base. The overlay appears on first start. Keep the existing move that refuses to replace an existing destination.
3. Split preparation and publication or add a pre-publication callback. Bind the prepared UUID and directory identity to the reservation before the final move. Record that **this reservation created this bundle**. Transfer the claim to the published identity without a gap, call [`didCreateVirtualMachine`](../../VirtualCore/Source/Virtualization/VMLibraryController.swift) once and apply normal creation-time automation defaults. Never copy the source VM’s grants. Return after the new VM is addressable by UUID.
4. On disposal, require a stopped VM without a saved session, drain pending writes, close the associated session and recheck the creation record, VM directory, UUID and linked base. Use the library’s [`moveToTrash`](../../VirtualCore/Source/Virtualization/VMLibraryController.swift) for that bundle only. Leave the base and siblings intact. A name prefix, path or base match alone never proves ownership. If identity changed, leave the bundle untouched and report the conflict.
5. Clean up incomplete work owned by a failed provisioning attempt. Generate a request UUID inside `vbctl` before sending the request. If the connection drops after publication, use that UUID to recover the original result or its final disposition on retry. A retry of the same request must never allocate a second VM.

## Where to enforce exclusivity

[`VMReservationCoordinator`](../../VirtualCore/Source/Virtualization/VMReservationCoordinator.swift) handles selection, refresh, takeover, and cleanup. [`VMReservationStore`](../../VirtualCore/Source/Virtualization/VMReservationStore.swift) keeps the per-library journal under Application Support. An advisory lock serializes journal updates. Per-bundle shared locks permit concurrent operations, and handoff requires exclusive access. The controller holds a separate lock on the metadata directory while executing so other builds can detect a live guest. Use the request’s task-local operation token only inside the admitted work. Reset drains the previous generation first.

[`ReservationCommands`](../../VirtualBuddy/CommandLine/vbctl/ReservationCommands.swift) defines the CLI. [`VMInteractionService+Reservations`](../../VirtualBuddy/Automation/Control/VMInteractionService+Reservations.swift) resolves the exact owner target and handles candidate selection for the app.

Follow [the automation architecture](Automation.md). Keep the implementation shared, with a thin CLI adapter and independent MCP policy.

| Layer | Responsibility |
| --- | --- |
| VirtualCore | Give [`VMLibraryController`](../../VirtualCore/Source/Virtualization/VMLibraryController.swift) one reservation coordinator. Own selection, expiry, identity checks and creation records here so operations without a window or controller participate. Integrate [base image creation and reset](../../VirtualCore/Source/BaseImages/VMLibraryController+BaseImages.swift) and library mutations. |
| App services | Expose reserve, renew and release through the existing [`VMInteractionService`](../../VirtualBuddy/Bootstrap/VirtualBuddyAppDelegate.swift). Bind the resolved target and current ownership to [`VMOperationContext`](../../VirtualBuddy/Automation/Control/VMOperationContext.swift). Keep lifecycle work in [the lifecycle service](../../VirtualBuddy/Automation/Control/VMAutomationService+Lifecycle.swift). Report availability and base UUID through [shared status](../../VirtualBuddy/Automation/Control/VMAutomationService+Status.swift). |
| CLI | Add optional reservation data to [`ControlRequest`](../../VirtualBuddy/Automation/Control/ControlProtocol.swift), bump the protocol version and handle the new commands in [`vbctl`](../../VirtualBuddy/CommandLine/vbctl/VBCtl.swift). Centralize target checks in [`ControlRequestHandler`](../../VirtualBuddy/Automation/Control/ControlRequestHandler.swift), including direct paths such as force-stop, save, reset, shares, tunnels, network and USB. Propagate ownership through every [guest network snapshot and retry](../../VirtualBuddy/CommandLine/vbctl/GuestNetworkDiscovery.swift). |
| MCP | While held, exclude the VM from other clients’ [discovery and direct requests](../../VirtualBuddy/Automation/Control/MCPControlServer.swift), including pinned clients. Restore normal visibility after release. Leave reservation management, reset and disposal out of MCP Control. A later owner handoff to a pinned helper must independently satisfy agent and VM access checks. |
| Other entry points | Check the same coordinator for [deep links](../../VirtualBuddy/Automation/DeepLinkHandler.swift), [Xcode launches](../../VirtualBuddy/CommandLine/DebugBroker.swift), [file opens and auto-boot](../../VirtualUI/Source/Session/VirtualMachineSessionUIManager.swift), configuration edits, duplication, rename and trash. Show a temporary reserved indicator. Let the person at the Mac take over, invalidating the claim and canceling automatic disposal before accepting local changes. |

Ordinary commands on unreserved VMs continue to work unchanged. During a claim, let other CLI callers see basic availability and expiry. Reject competing operations and guest inspection with `busy`. Keep the reservation ID out of listings, activity history, logs and MCP replies. Apply the existing [View and Control rules](../VMInput.md#choose-who-can-do-what), managed restrictions and tunnel approvals for the owner too. A reservation cannot bypass a pause or revocation.

### Prevent races without extra user steps

- **Identify the run independently of the process.** [The socket listener](../../VirtualBuddy/Automation/Control/LocalControlListener.swift) handles one request per connection. Generate a fresh opaque ID for each claim. The ID coordinates cooperating processes running under the same user. Supplying a stale ID or a different VM must fail with `reservationLost`, even if the target has since become free. Never retry an operation as unreserved.
- **Claim before waiting.** Select and mark an available VM in one serialized step before the first suspension. Check outstanding unreserved work too. The [controller lease](../../VirtualCore/Source/SavedSession/SavedSessionConcurrency.swift) serializes individual operations. A reset with no controller can run off the main actor while another request creates a controller. Hold the library claim across that entire interval. Keep slow VM work outside the selection step.
- **Check identity automatically.** Bind the claim to [`AutomationIdentity`](../../VirtualCore/Source/Security/AutomationAccess.swift) and the resolved base ID when linked. Use the [directory identity](../../VirtualCore/Source/Models/Configuration/ApprovedVMSetting.swift) to distinguish copies and replacements. Resolve the owner’s returned UUID exactly, even if another VM has that UUID as its name. Check competing requests after resolving aliases, including `booted`. For reset, verify the expected base again in [the reset worker](../../VirtualCore/Source/BaseImages/LinkedVMResetter.swift) before modifying files.
- **Finish old work before handoff.** Recheck ownership and authorization after waits, inside the controller lease and before sending results. Bind live work to the current [`VMRun`](../../VirtualCore/Source/Virtualization/VMInstance.swift). On reset, release, expiry or takeover, stop admitting old operations, cancel waits and drain pending input, media replies and file work. Clear that VM’s [screen history and geometry](../../VirtualBuddy/Automation/Control/VMInteractionService.swift) for both interfaces. Advance an internal generation at reset so queued work cannot reach the next boot.

When a reset acquires the controller lease, check the duplication marker again before touching the bundle. A copy can set that marker while waiting for the same lease. If it did, fail the reset and release the lease so the copy can finish.

## Expiry and interrupted runs

Use a finite, renewable lease. Start with a one-hour idle timeout, adjustable with `reserve --ttl` in seconds. Refresh on owner activity and keep accepted operations alive while in progress. Support `vbctl renew` for long builds or SSH-only phases. A single CLI connection closing is expected and leaves the reservation in place. Use a monotonic clock while running and persist the expiry for restart recovery.

Keep a small host-side record outside the VM with the claim, target, generation, expiry, creation origin and any pending cleanup. Recover it before accepting commands after restart. Serialize changes across app instances sharing a library. Persist creation intent before publication, and clear disposal authority durably before acknowledging `--keep` or takeover. Make retries of reset, release and cleanup idempotent.

- **Borrowed VM.** On expiry, drop ownership after outstanding work finishes. Leave the VM and its data alone. A running VM still fails automatic selection.
- **Disposable VM.** If stopped, unsaved and still verified as created by this claim, finish normal disposal automatically. If running, paused, saved or no longer identifiable, preserve it, cancel automatic removal and report the retained VM. Never schedule a surprise deletion when a retained VM later stops.
- **Interrupted filesystem operation.** Reconcile the recorded operation against the actual bundle. Retry only cleanup that is still attributable to this reservation. Surface a specific error for ambiguous results. Healthy VMs remain available and normal expiry needs no manual review. The timer and incoming reservation requests both honor the same retry delay per generation, doubling from one second up to one minute.
- **Unreadable journal.** Only a missing file counts as an empty journal. Cache decoding failures for the current file version, deny access and leave the file and any backups intact. Recheck ownership when the file changes.

## DuckDuckGo integration

Replace the [alias lock](https://github.com/duckduckgo/apple-browsers/blob/e75b1da358ddbde2a3e073adac4b367a18e6d07d/.agents/skills/verify-macos-browser/scripts/verify.sh#L329-L358) with explicit candidates when stable identities matter. Map the selected UUID to the SSH alias. For [fresh runs](https://github.com/duckduckgo/apple-browsers/pull/8809), use `--base … --create` and discover the address and MAC on each boot. Keep [SSH authentication and guest verification](GuestIPDiscovery.md#how-duckduckgo-would-use-it) in the runner. No plist editing, cloning script or polling the library is required.

Acquire once around [both revisions](https://github.com/duckduckgo/apple-browsers/blob/e75b1da358ddbde2a3e073adac4b367a18e6d07d/.agents/skills/verify-macos-browser/scripts/base.py#L219-L225). Export evidence before each reset or disposal. A reset preserves machine identity and settings. It cannot undo writes to a shared folder or external service. Keep the build lock and coordinate the migration with [other consumers](https://github.com/duckduckgo/apple-browsers/pull/8805#discussion_r4775937473). VirtualBuddy cannot stop an independent SSH client from using a known address.

## Verification

The [library tests](../../VirtualCoreTests/BaseImageLibraryTests.swift) exercise competing library instances, renewal with a simulated clock, saved sessions, cancellation during takeover, concurrent creation, publication retries, reset and replacement bundles. [Handler tests](../../VirtualBuddyTests/MCPAutomationTests.swift) cover the owner’s exact UUID, aliases, busy callers, reply delivery, permission checks and pinned and unpinned discovery. Keep the tests below in the release checklist.

The macOS 27.3 pilot used a base created from a stopped macOS guest. Three concurrent requests for two linked VMs produced two different winners and one `busy` response. A guest marker written under `/Users/Shared` disappeared after an explicit reset under the same reservation. A stopped disposable went to the Trash on expiry. A running guest survived expiry, remained in the library after shutdown and could be borrowed again. The host denied the SSH probe, so only DHCP discovery was verified. The power dialog appeared but `stop --yes` timed out with and without a reservation. The pilot verified the button location on the guest screen and used explicit input to shut down.

When testing disposal, check the host process after receiving the reply. ReplayKit retained the last captured AppKit window in the pilot. A closed window must detach its content and release the hosting controllers, VM session and VM controller. Verify these with debug assertions enabled.

### Release checklist

1. **Selection and ownership.** Race three callers for two candidates, including overlapping lists and base selectors. Verify two distinct winners, one busy result, no implicit reset and no new permissions. Test stale IDs, aliases, revoked access, competing MCP and debug requests, and a controller created during reset.
2. **On-demand provisioning and release.** Check [provisioning](../../VirtualCoreTests/BaseImageTests.swift) and reservation behavior for two concurrent creations, distinct VM and hardware identities, a destination collision, interrupted publication, lost replies, automatic Trash, explicit removal, `--keep` and a swapped bundle. Prove the base and any pre-existing siblings are untouched.
3. **Failure and integration tests.** Exercise [CLI parsing](../../VirtualBuddyTests/ControlProtocolTests.swift), [socket cancellation](../../VirtualBuddyTests/ControlServerTests.swift), [network retries](../../VirtualBuddyTests/GuestNetworkTests.swift), [both handlers](../../VirtualBuddyTests/MCPAutomationTests.swift) and [pinned and unpinned MCP](../../VirtualBuddyTests/MCPStdioTests.swift). Use a fake clock for renewal, expiry and restart. Verify that no old input, capture, cleanup or stale release can affect a new owner.
4. **Live pilot.** Borrow two test VMs and verify both keep their data on release. Then provision a third from their base on demand, write a guest marker, reset under the same claim and verify the marker disappears. Release it and confirm only the disposable bundle went to the Trash. Repeat with `--keep`, a blocked shutdown and a terminated runner. Measure time to SSH and cleanup against the existing workflow.
