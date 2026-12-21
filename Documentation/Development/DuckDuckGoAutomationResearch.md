# VirtualBuddy in DuckDuckGo’s macOS browser verification workflow

Research notes · December 18, 2026 · [DuckDuckGo source at 8b85d38](https://github.com/duckduckgo/apple-browsers/tree/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser) · VirtualBuddy `mcp-phase2` at `64bb5ae`

**The biggest immediate win is a clean, reachable VM for each run.** DuckDuckGo’s [open proposal for disposable VMs](https://github.com/duckduckgo/apple-browsers/pull/8809) predates VirtualBuddy’s shared base images. Pilot two dedicated VMs created once from a base image and reset between ordinary browser runs. Keep DuckDuckGo’s proofs and SSH transport. Use MCP to diagnose failed launches, explore hard-to-reach UI and reproduce bugs with Xcode. Keep a persistent VM for tests that depend on a registered device, sign-in or system approvals.

This review compares the public guide, scripts, PRs and review comments with the VirtualBuddy implementation. The proposed integration has not been run against DuckDuckGo’s signed builds.

## How DuckDuckGo verifies a change

DuckDuckGo’s [setup guide][setup] describes an Apple silicon Mac running macOS 27.2.1 with matching guests. The engineer keeps working while the VM window is minimized. The host must stay awake. The guide allows for two concurrent macOS VMs, with a stopped `vm-default` template and two working copies, `vm-1` and `vm-2`. The runner treats the latter two names as **SSH aliases**. It does not currently ask VirtualBuddy which machines are available.

1. **Reserve and clean.** [The runner][reserve] locks one alias, tests noninteractive SSH, clears app data, defaults, caches, Downloads and the pasteboard, writes `reset.json` and copies its `ax` helper. It keeps the keychain and VPN groups. Builds are serialized on the host even when two VMs are available.
2. **Build and deploy.** The host pins flags and builds the worktree, normally using the Developer ID–signed CI configuration. [Deployment][deploy] streams a tar archive over SSH to preserve framework symlinks, installs at `/Applications/DuckDuckGo - verify.app` and checks the executable and debug library hashes. The harness checks the running process and source again with `doctor`.
3. **Act and check independently.** A Python proof might send a shortcut, count tabs through Accessibility (AX), read the page URL and assert a telemetry event. DuckDuckGo’s “pixels” are analytics events from PixelKit. Screenshots cannot establish that one fired. The harness also forwards the browser’s automation port to the host and [serves local test pages through a reverse SSH tunnel][fixture].
4. **Collect evidence and release.** [The harness][finish] captures final state, video, logs and telemetry, restores conditions, stops services and releases the lock. [The report][skill] distinguishes a failed assertion from an inconclusive run. Even a passing proof exits with code 2 if cleanup or evidence collection reports problems.
5. **For a fix, compare two revisions.** [`prove --base`][base] runs the same proof on the base commit and the change, with a fresh reservation for each. Automatic selection prefers the first VM again. A different macOS version or different measured conditions makes the comparison inconclusive. In [PR #8502](https://github.com/duckduckgo/apple-browsers/pull/8502), the same action closed Settings on the base and left it open with two tabs after the fix.

There is a second consumer. [Personal Information Removal (PIR) checks][pir] reuse the browser runner’s reservation and cleanup, send credentials through SSH stdin and retrieve snapshots and logs. Their `observe` and `upgrade` commands stay local because they need data to survive across commands. A policy that always resets on release would prevent that use case.

## What went wrong in practice

In January, [DuckDuckGo #3098](https://github.com/duckduckgo/apple-browsers/pull/3098) described manually copying the app into a VirtualBuddy guest on macOS 15.1 or earlier to check Safari import permissions. The [automated VM workflow](https://github.com/duckduckgo/apple-browsers/pull/8324) landed on November 19. I found no standalone DuckDuckGo issue for the skill. The evidence below comes from public PRs and reviews. VirtualBuddy Discussions cited here are independent user reports.

| Evidence | What happened and what remains |
| --- | --- |
| [SSH names #8441](https://github.com/duckduckgo/apple-browsers/pull/8441) · [Self-test #8800](https://github.com/duckduckgo/apple-browsers/pull/8800) | Following the old guide produced an alias the runner couldn’t use. A screen saver could interrupt a run despite a passing self-test. Both were fixed. The [current checks][selftest] still need an SSH login, an unlocked GUI, power settings, grants and a real app launch. |
| [Onboarding #8332](https://github.com/duckduckgo/apple-browsers/pull/8332) · [Safe targeting #8365](https://github.com/duckduckgo/apple-browsers/pull/8365) · [Tab gestures #9296](https://github.com/duckduckgo/apple-browsers/pull/9296) | Keys could go nowhere after launch and clicks could land in another window. The [AX driver][ax] now checks the front app, focus, ambiguity, visibility and covering windows. It already supports right-click and drag. A raw pointer fallback after a refusal could reintroduce false passes. |
| [Reset #8364](https://github.com/duckduckgo/apple-browsers/pull/8364) · [Real cleanup failure #9146](https://github.com/duckduckgo/apple-browsers/pull/9146) · [Relaunch #9145](https://github.com/duckduckgo/apple-browsers/pull/9145) | Selective cleanup grew as state leaked between runs. One passing check on `vm-2` still reported failed app-data cleanup. Relaunch support also had to clean up orphaned log streams. |
| [Developer ID #8593](https://github.com/duckduckgo/apple-browsers/pull/8593) · [VPN review](https://github.com/duckduckgo/apple-browsers/pull/9117#discussion_r4891473680) · [Fix #9154](https://github.com/duckduckgo/apple-browsers/pull/9154) | Ordinary builds no longer need device registration. VPN tests need a team-signed Debug build, a registered guest and manual setup. A failed proof could leave an on-demand VPN active and spoil later runs. Cleanup now uses the app’s own UI and reports failure. |
| [Recording #8651](https://github.com/duckduckgo/apple-browsers/pull/8651) · [PIR cleanup review](https://github.com/duckduckgo/apple-browsers/pull/8805#discussion_r4775937456) | Raw Retina recordings reached 160–220 MB per minute and risked upload timeouts. DuckDuckGo added compression. Review also caught an SSH timeout path that could strand the tunnel and VM lock. Evidence collection and cleanup must survive a guest failure. |
| [Translation #8631](https://github.com/duckduckgo/apple-browsers/pull/8631) · [Missing coverage #8641](https://github.com/duckduckgo/apple-browsers/pull/8641) | A VM couldn’t reach production Duck.ai through the host VPN. One test used an internal instance, another left the server-side outcome unverified. A working host-to-guest connection says nothing about guest internet access. |

### The proposed disposable VM workflow

[DuckDuckGo #8809](https://github.com/duckduckgo/apple-browsers/pull/8809) proposed an opt-in `VERIFY_VM_HOOK` on December 3. **It was still open at review time.** The hook runs `up` after taking the slot lock and `down` before releasing it. The [example script][clone] calls `vbctl` for status, startup and forced stop. The rest of its work shows what the author needed beyond that CLI.

- Copy a stopped bundle with APFS cloning, edit two internal plists for the MAC and UUID, then poll until the library notices.
- Parse the host’s DHCP leases, reject stale results, probe port 22, write an SSH include and check the guest MAC after login.
- Force-stop the disposable copy because graceful shutdown stalled in testing, then trash the bundle and SSH include. The PR reports about 10–15 seconds from copy to SSH login.

The timing matters. [VirtualBuddy discussion #838](https://github.com/insidegui/VirtualBuddy/discussions/838) led to [shared base images](https://github.com/insidegui/VirtualBuddy/pull/839), released in [2.3 beta 3 on December 16](https://github.com/insidegui/VirtualBuddy/releases/tag/2.3-b3). The new [MCP and screen automation work](https://github.com/insidegui/VirtualBuddy/pull/849) came later. There is no evidence here that DuckDuckGo evaluated either change.

## How the new automation fits

Use [`vbctl`][cli] from the runner for VM management and the [MCP tools][tools] for agent-led investigation. The CLI can create and reset linked VMs. MCP limits lifecycle operations to start, pause, resume and graceful shutdown. The pilot below can use the released beta. Screen automation and MCP require a build with #849.

| Task | What VirtualBuddy can do | What to keep in DuckDuckGo’s runner |
| --- | --- | --- |
| Prepare the guest | With macOS 27 or later on both sides, [first-boot provisioning][provision] can create the user and enable automatic login and Remote Login, subject to management policy. | Install SSH keys, check power and lock settings, and run `selftest`. The existing workflow grants `sshd-keygen-wrapper` Accessibility and Screen Recording so rebuilt helpers work over SSH. |
| Select and boot | `list_vms` and `vm_status` expose approved UUIDs, state, display readiness and, when available, live or cached OS details. `start_vm` defaults to an interactive screen. Use `wait_for: "running"` for a status-only start. CLI `start` defaults to running. | Test SSH, verify the intended guest and live OS, then check the desktop and app. A login screen can count as interactive. `--wait-for-guest` waits specifically for VirtualBuddyGuest. Neither signal proves that SSH or the browser is ready. |
| Investigate a blocked launch | With View and an open VM window, use `screenshot` or `wait_for_screen` even if SSH or the guest helper failed. Look for a lock screen, installer or foreground dialog. | Leave keychain, sign-in, privacy and extension decisions to a person. Keep sensitive screenshots out of published artifacts. An unattended run can report the blocker without touching the engineer’s desktop. |
| Explore visual behavior | With Control, try `move` with `observe` on the [unconfirmed hover effect in #8908](https://github.com/duckduckgo/apple-browsers/pull/8908). Try `scroll` for the [Settings rows below the window in #9332](https://github.com/duckduckgo/apple-browsers/pull/9332). Use coordinates and geometry from the latest MCP screenshot. | Recheck AX or another independent signal and capture the actual result. A changed frame might be unrelated. [#8699](https://github.com/duckduckgo/apple-browsers/pull/8699) needed OCR and two 8,000-character pastes. `type_text` is limited to 4,096 bytes of US-layout text per call and typing does not exercise paste. |
| Compare and record | CLI `display` can fix resolution, density and auto-resize. With VirtualBuddyGuest, `guest appearance` can set light or dark. `observe_screen` and `record_screen` can capture transient behavior. | Measure the browser window in points and read conditions back on both runs. Both [DuckDuckGo’s appearance switch](https://github.com/duckduckgo/apple-browsers/pull/8360) and [VirtualBuddyGuest](../../VirtualWormhole/README.md#guest-appearance) rely on the same SkyLight functions. MCP clips are limited to 10 seconds. For longer runs, `vbctl record-screen --output` saves up to 30 minutes of silent video at 30 fps by default. It supports up to 60 fps and 4K within a 1 GiB limit. |

**Minimized capture works on macOS 27 and later.** Start the linked guest with `vbctl start "$vm" --minimized --no-clipboard`. [Host input](../../VirtualBuddy/Automation/Control/VMInputDelivery.swift) goes directly to the VM view. [Capture](../../VirtualBuddy/Automation/Control/VMDisplayCapture.swift) still needs an open window and a graphical session. A [file recording](../CommandLine.md#record-a-longer-video) can cover the guest-side workflow while the window stays minimized. Finish recording before a screen wait, another observation, a window change or `stop --yes`. An agent should never drive the same VM concurrently with the proof.

**Compare the right versions.** DuckDuckGo recommends matching host and guest after an IPSW restore failure. [Error 10007 also occurred with matching versions](https://github.com/insidegui/VirtualBuddy/discussions/591), so the error alone cannot establish the cause. Self-test checks the host and guest major version. A [before/after verdict][verdict] compares the two guests’ product versions. Record the live build too, using `sw_vers` over SSH when the guest app is absent or the report is cached.

**Xcode debugging is a separate development workflow.** On a dedicated debug guest, use [the Xcode integration](../../README-Developers.md#debug-with-a-coding-agent) to preflight a project with `xcode_debug_status`, create a personal scheme with `ensure_xcode_debug_scheme`, run via Xcode MCP and correlate the debugger connection with `wait_for_debug_run`. This helps investigate a failing revision across OS builds without SSH. DuckDuckGo deliberately leaves Xcode and Command Line Tools out of verification guests. [Debug deployment](../XcodeDebuggingSecurity.md#preserving-the-apps-signing-identity) requires VirtualBuddyGuest, guest developer tools and a debuggable build, and installs under Application Support. [Their VPN test](https://github.com/duckduckgo/apple-browsers/pull/9117) depends on a stable path in `/Applications`. MCP has no general guest command, file transfer, AX query or log-stream tool.

## Pilot with existing features

1. **Create once.** On a macOS 27 host with 2.3 beta 3 or later, use a shut-down, signed-out test template with a managed boot disk and no saved session. Use [`vbctl base create` and `vbctl create … --base`][images] to make two new test VMs. Preserve the original slots during evaluation. Record each new VM’s UUID, path and MAC against its SSH alias. Verify the SSH host identity, including whether the template copied host keys. A new MAC alone cannot authenticate a guest.
2. **Reset under the existing lock.** In the proposed hook’s `up` phase, check `machine.uuid`, `path`, `baseImage` and `state` in `vbctl status <vm> --json` against the runner’s record for that alias. Only reset a known disposable, stopped, linked VM. Run `vbctl reset <vm>`, then `vbctl start <vm>` and wait with a deadline for authenticated SSH.
3. **Check the guest before clearing data.** Compare the guest’s active MAC with `vbctl network status <vm> --json` before letting the harness empty Downloads. Retain DuckDuckGo’s reset checks and manifest. On DuckDuckGo’s main branch, cold startup needs a runner change or a wrapper with equivalent locking. Both [unattended selection][skill] and [self-test][selftest] currently probe SSH before reserving a VM.
4. **Finish under the same lock.** Collect evidence and stop streams first. In `down`, request `vbctl stop <vm> --wait --timeout 60` and confirm the stopped state. macOS may wait indefinitely for confirmation in the guest. With the new build, try [`vbctl stop <vm> --yes`](GracefulShutdown.md) on a trusted English-language test slot with Control permission. Its default timeout includes the first text recognition pass. On timeout, mark the slot unavailable for recovery. MCP’s `shutdown_vm` only requests shutdown. Avoid automatic force-stop on an unknown or persistent machine.

[Creation](../../VirtualCore/Source/BaseImages/LinkedVMProvisioner.swift) assigns distinct VM UUIDs, machine identifiers and network addresses, addressing the [duplicate MAC problem](https://github.com/insidegui/VirtualBuddy/discussions/351). [Reset](../../VirtualCore/Source/BaseImages/LinkedVMResetter.swift) discards the overlay and saved state and restores boot configuration while retaining the VM identity and settings. This avoids editing plists, polling for a copied bundle and approving a new machine on each run. It leaves two entries in the library, unlike #8809’s throwaway copies. External resources and host settings survive. Guest changes made after sealing, including sign-ins and grants, are lost. Verify grants after reset and keep VPN setup separate.

**Keep the permissions separate.** When enabled, ordinary CLI management, including reset, is available to any process running as the user. View and Control only gate its screen and input operations. [Managed preferences](../ManagedPreferences.md#disable-command-line-access) can restrict these interfaces.

For optional agent access, approve the intended [MCP client](../VMInput.md#approve-an-agent) before unattended use. Some clients require a prompt on each connection. Grant [View][access] for diagnosis and Control for interaction or lifecycle. Pin a client with `vbctl mcp --vm <uuid>` to reduce targeting errors. The filter grants no access and reserves no VM. Finder copies need fresh approval even with a default for new VMs.

## What VirtualBuddy should address next

### 1. Make guest connections predictable and isolate the clipboard

**Implementation update.** For NAT guests using DHCP, [`vbctl network ip` and `vbctl network wait-for-ssh`](../CommandLine.md#guest-ip-and-ssh) now replace manual address discovery and the port check. The [integration example](GuestIPDiscovery.md#how-duckduckgo-would-use-it) keeps host key verification and authentication in OpenSSH and checks the guest MAC before cleanup. This works without VirtualBuddyGuest or clipboard sharing.

An alternative is worth testing. With VirtualBuddyGuest running at login, [Service Tunnels](../ServiceTunnels.md) can forward distinct host loopback ports to guest SSH, for example `host:2201 → guest:22` and `host:2202 → guest:22`. Point the two SSH aliases at those ports on `127.0.0.1`. This could remove DHCP parsing and preserve the existing SSH, SCP and port forwarding commands. Review each tunnel, check reconnects and measure large app transfers. Remote Login is still required. The [guide][setup] reports that Claude Code’s sandbox blocked local network SSH. Verify loopback policy separately.

**Keep paste tests local to each runner.** DuckDuckGo deliberately empties the guest pasteboard and tests real paste operations. By default, VirtualBuddyGuest [initializes it from the host](../../VirtualWormhole/README.md#guest-communication) and the [host coordinator](../../VirtualWormhole/Source/GuestFeatures.swift) can write edits to the Mac and relay them to peers. Turn off **Sharing → Share Clipboard** on each runner or use [`vbctl start "$vm" --no-clipboard --wait-for-guest`](../CommandLine.md#keep-the-clipboard-separate) when testing the tunnel setup. Check that `vbctl status "$vm" --json` reports `machine.clipboardSharingEnabled` as `false` before running the proof. This blocks the initial snapshot and subsequent updates in both directions while retaining tunnels and system reports.

### 2. Give a run exclusive use of a disposable VM

[VM reservations](../CommandLine.md#reserve-a-virtual-machine) provide three ways to select a VM using existing command-line access. The runner supplies the candidates on each call.

- Use `vbctl reserve vm-1 vm-2 --json` for stable machines. If these are only SSH aliases, pass their mapped VirtualBuddy UUIDs. Use `vbctl reserve --base "Browser Testing" --json` when any available VM linked to that image will do. Both forms keep the VM and its changes on release.
- For [DuckDuckGo #8809](https://github.com/duckduckgo/apple-browsers/pull/8809), use `vbctl reserve --base "Browser Testing" --create --json` to get a fresh linked VM with its own UUID and MAC. Discover the endpoint on each boot. After collecting evidence and shutting down, `vbctl release` moves that VM to the Trash. Use `--keep` to investigate a failure.

For `prove --base`, hold one reservation around both revisions and explicitly reset the linked VM in between. Keep destructive operations outside ordinary MCP Control. DuckDuckGo’s [PIR review](https://github.com/duckduckgo/apple-browsers/pull/8805#discussion_r4775937473) shows how independent lock directories could let two tools select one VM. Keep the existing lock until all consumers of those guests migrate together.

### 3. Make unattended failures diagnosable

The CLI now supports minimized startup, capture and [longer file recordings](../CommandLine.md#record-a-longer-video). The caller can poll `recordingToFile`, finish early and check the recorder’s exit status before exporting evidence. Long movies stay out of MCP replies. Keep the Mac awake and test minimized capture separately from full [headless operation](https://github.com/insidegui/VirtualBuddy/discussions/296). An opt-in host idle-sleep assertion during a reservation remains a possible improvement.

### 4. Reduce the permissions needed inside the guest

If SSH permissions remain a barrier, evaluate an opt-in VirtualBuddyGuest service for installing a signed app, launching it with specific arguments and collecting its logs and exit status. Preserve symlinks, return hashes and keep credentials out of logs. Require separate authorization for deployment. AX inspection would still require consent in the guest. Keep the existing AX driver until a replacement passes DuckDuckGo’s refusal tests. These needs do not justify granting an arbitrary guest shell to every MCP client with Control.

## How to evaluate the pilot

- Run DuckDuckGo’s [self-test][selftest] on each slot after repeated resets, including the refusal tests and offline fixture. Compare time to authenticated SSH with #8809’s reported range and track time to the first verified app window separately.
- Run two proofs with distinct clipboard markers while the host user copies text. Check all three pasteboards and repeat after a guest reconnect. Confirm a third request for the same two machines reports busy. Repeat a `--base` comparison with the VM minimized.
- Interrupt a run during transfer and again during cleanup. Check the next run for old listeners, locks and state. A blocked shutdown must preserve evidence and leave the other VM alone. Run `selftest --vpn` separately on the persistent guest.

[setup]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/VM-SETUP.md
[skill]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/SKILL.md
[reserve]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/verify.sh#L278-L358
[deploy]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/verify.sh#L457-L501
[fixture]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/harness.py#L569-L619
[finish]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/harness.py#L946-L988
[base]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/base.py#L191-L235
[verdict]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/base.py#L72-L92
[pir]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.claude/skills/ddg-check-pir/vm.md
[selftest]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/selftest.py#L311-L382
[ax]: https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/scripts/ax.swift#L108-L218
[clone]: https://github.com/duckduckgo/apple-browsers/blob/6f6706fc57dac21cfceae03afe2e73e54c499f9f/.agents/skills/verify-macos-browser/scripts/vm-clone.sh
[cli]: ../CommandLine.md
[images]: ../CommandLine.md#base-images
[access]: ../VMInput.md#choose-who-can-do-what
[tools]: ../VMInput.md#connect-an-mcp-client
[provision]: https://developer.apple.com/documentation/virtualization/vzmacguestprovisioningoptions
