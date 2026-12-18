# Guest IP discovery and SSH readiness in `vbctl`

December 18, 2026 · VirtualBuddy `mcp-phase2` at `64bb5ae` · Proposed commands, pending implementation

**Start with IPv4 on VirtualBuddy’s default NAT network.** Get the adapter MAC from the running VM, match it to a current macOS DHCP lease, then optionally wait for an SSH server identification line. This fits [DuckDuckGo’s verification workflow](DuckDuckGoAutomationResearch.md) without VirtualBuddyGuest, a visible window, shared clipboard, guest development tools or a privileged host helper.

The three checks answer different questions. Keeping them separate is especially important when several VMs were cloned from one image.

| Proposed command or check | Evidence on success | What can still go wrong |
| --- | --- | --- |
| `vbctl network ip <vm>` | One unexpired DHCP binding for the selected adapter. Sends no packets to the guest. | The lease can outlive the guest or come from a previous boot. |
| `vbctl network wait-for-ssh <vm> --timeout 60` | The selected address answered with an SSH-2 identification line and the VM and binding still match. | The server could belong to a different machine. Login may fail. |
| OpenSSH with a trusted host key and `BatchMode=yes` | A successful remote command proves the configured account can log in. | Clones may share host keys. Check the guest MAC before clearing data. A GUI session may still be locked. |

## How DuckDuckGo would use it

The [current setup](https://github.com/duckduckgo/apple-browsers/blob/8b85d38dc575b8f128ced60e4b18d7f2673c4436/.agents/skills/verify-macos-browser/VM-SETUP.md#3-ssh-from-your-mac) asks developers to read the address inside the guest and hard-code it in an SSH alias. The [disposable VM proposal](https://github.com/duckduckgo/apple-browsers/blob/6f6706fc57dac21cfceae03afe2e73e54c499f9f/.agents/skills/verify-macos-browser/scripts/vm-clone.sh#L15-L87) instead parses leases, tries TCP port 22, writes an SSH include and checks `en0` over SSH. Replace the lease parsing and TCP loop. Keep the slot lock, SSH configuration and final MAC check.

This example assumes the runner holds the lock for `$slot` (the SSH alias), knows its `$vm_uuid` and has already verified the host key under `$key_alias`. It uses DuckDuckGo’s single-adapter macOS convention of `en0`.

```sh
set -eu
vbctl start "$vm_uuid" --quiet
result=$(vbctl network wait-for-ssh "$vm_uuid" --timeout 60 --json)
ip=$(printf '%s' "$result" | plutil -extract address raw -o - -)
mac=$(printf '%s' "$result" | plutil -extract macAddress raw -o - -)
interface=$(ssh -o HostName="$ip" -o HostKeyAlias="$key_alias" \
    -o BatchMode=yes -o StrictHostKeyChecking=yes \
    -o ControlPath=none -o ConnectTimeout=5 "$slot" /sbin/ifconfig en0)
printf '%s\n' "$interface" | awk -v expected="$mac" '
    $1 == "ether" && tolower($2) == tolower(expected) { matched = 1 }
    END { exit !matched }
' || { echo "Unexpected guest MAC for $slot" >&2; exit 1; }
```

[OpenSSH](https://man.openbsd.org/ssh_config#HostKeyAlias) can check a stable name even when the address changes. Disabling [connection sharing](https://man.openbsd.org/ssh_config#ControlPath) forces a fresh connection. Pass the same options to all SSH, SCP and forwarding calls or maintain the runner’s per-slot include. A one-off `HostName` override lasts for one invocation. Checking the MAC helps catch accidental crossovers between slots. For security against impersonation, provision unique trusted host keys per slot.

Remote Login or another SSH server must already be enabled. VirtualBuddy’s [macOS 27 provisioning](../../VirtualCore/Source/Virtualization/Helpers/MacOSVirtualMachineConfigurationHelper.swift) can enable Remote Login at first boot subject to policy. The operator still provisions keys and account access. The CLI should never edit SSH configuration, accept an unknown key or handle credentials.

## How to resolve one address

1. **Capture the live adapter.** Apple’s [network device](https://developer.apple.com/documentation/virtualization/vznetworkdevice) exposes its attachment. The [NAT attachment](https://developer.apple.com/documentation/virtualization/vznatnetworkdeviceattachment) has no guest address accessor. VirtualBuddy [sets the MAC](../../VirtualCore/Source/Virtualization/Helpers/VirtualMachineConfigurationHelper.swift) and [retains it by device index](../../VirtualCore/Source/Virtualization/VMNetworkAttachmentHelper.swift). Use that runtime configuration and check the corresponding live attachment. A saved configuration can describe a stopped VM or a disconnected device.
2. **Require a running VM and one attached NAT adapter.** When several qualify, require `--mac` to select one. Reject duplicate live MACs, including duplicates within one VM. [Unattended startup](../../VirtualCore/Source/Virtualization/VMController.swift) checks conflicts, but manual startup can override them. [VirtualBuddy discussion #351](https://github.com/insidegui/VirtualBuddy/discussions/351) describes the resulting address collision.
3. **Read a bounded snapshot of `/var/db/dhcpd_leases` as the current user.** Apple’s [bootpd manual](https://github.com/apple-oss-distributions/bootp/blob/main/bootpd.tproj/bootpd.8) explains why expired bindings persist. Its [server implementation](https://github.com/apple-oss-distributions/bootp/blob/main/bootpd.tproj/dhcpd.c) compares expiry against wall-clock seconds. Isolate the on-disk format behind a replaceable reader. Reopen the path on retry. A [missing file at boot](https://github.com/openai/tart/issues/253) can be transient. Report permission denial immediately.
4. **Parse complete records.** Require `hw_address=1,…` with six one- or two-digit hex octets, a numeric unicast `ip_address` and a valid future `lease` time (hex Unix seconds in the observed file). Compare the six bytes. Ignore names and arbitrary client identifiers. Detect malformed or partial snapshots and retry during a wait. Never choose by file order. Collapse identical bindings, reject conflicting unexpired mappings in either direction and never probe a list of guesses.
5. **Check the host route.** The lease file is shared across networks. Before connecting, use `getifaddrs` and the routing table to check that the candidate is directly reachable on a single active virtual bridge. Exclude host-owned, loopback, link-local, multicast, network and broadcast addresses. Avoid fixed values such as `bridge100` or `192.168.64.0/24`. Bind the probe to the [selected interface](https://developer.apple.com/documentation/network/nwparameters/requiredinterface) and decline ambiguous routes. This guards against stale leases and overlapping VPNs. The public NAT API supplies no authoritative mapping to a particular bridge.
6. **Revalidate before returning.** Reread the binding and verify the VM UUID, running instance and attached adapter after the probe. If the address changed, discard the result and retry. If the VM stopped, paused or was replaced, fail. An unexpired lease may legitimately survive a reset. Requiring a file change or a new lease after each boot would miss that case.

## Where the code belongs

- **App.** Add a read-only network snapshot request to the signed [control protocol](../../VirtualBuddy/Automation/Control/ControlProtocol.swift) and bump its version. In [ControlRequestHandler](../../VirtualBuddy/Automation/Control/ControlRequestHandler.swift), resolve the reference once and return the UUID, a new opaque token per `VMInstance`, adapter index, MAC, kind and attachment state. Require `.running` explicitly because `liveController` also accepts paused VMs. Recheck by UUID and token on retries and before success. Keep `network status` usable offline.
- **CLI.** Register both commands under [Network](../../VirtualBuddy/CommandLine/vbctl/VBCtl.swift). Reuse [ControlClient](../../VirtualBuddy/CommandLine/vbctl/ControlClient.swift) for snapshots. Run lease I/O and the explicit TCP probe in the CLI process, off the main actor. Respect the caller’s sandbox and [local network privacy](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy). A denial should identify the blocked operation. Leave screen permissions, MCP and `--wait-for-guest` unchanged.
- **Wait.** Let `network ip --wait` stop at a lease. Let `wait-for-ssh` include discovery and default to port 22 with an optional `--port`. Propose a 60-second default for both waits, overridable with the existing `--timeout` validation. Use one `ContinuousClock` deadline across control requests, retries, TCP and reads. Cap each attempt at two seconds or the remaining budget. On refusal, silence or a changed binding, repeat discovery with a delay growing from 250 ms to one second. Cancel the connection on timeout, cancellation or completion.
- **Probe.** Use `NWConnection` with the numeric IPv4 address. TCP `.ready` starts the read. Accumulate fragmented lines, allow up to 8 KiB total input and require a complete `SSH-2.0-<software>` line with optional comments and CRLF within 255 bytes. Reject NUL, incomplete and malformed identification. Follow [RFC 4253 §4.2](https://www.rfc-editor.org/rfc/rfc4253.html#section-4.2). Close without sending credentials or performing key exchange. This targets servers such as OpenSSH that send identification immediately. A pre-authentication disconnect may appear in guest logs.
- **Output.** Print just the IPv4 address on success. For `--json`, include `uuid`, `macAddress`, `address`, `source`, `leaseExpiresAt`, `observedAt` and, for SSH, `port` and `sshIdentificationReceived`. Keep unrelated leases and raw server text private. Reuse [existing exit codes](../CommandLine.md#scripts) and JSON errors on stderr. Distinguish no binding or ambiguity (4), wrong VM state (5), unsupported networking (6), timeout (7) and read or probe access failures (1). Include the last failed stage on timeout, such as DHCP, route, TCP refusal or SSH identification.

## Coverage and alternatives

| Situation | Recommended handling |
| --- | --- |
| Bridged guest, static IP, IPv6 only, or host reservation in `/etc/bootptab` | Outside the initial dynamic IPv4 resolver. A bridged guest typically uses external DHCP. A reservation alone cannot establish liveness. [Tart’s resolver](https://github.com/openai/tart/blob/main/docs/faq.md) is a useful precedent. |
| Linux DHCP client uses a DUID | A valid lease can lack a usable MAC. [vfkit #242](https://github.com/crc-org/vfkit/issues/242) and [softnet #75](https://github.com/openai/softnet/issues/75) show this failure. Explain the limitation when discovery times out. |
| ARP cache | Optional corroboration if a matching interface and entry are visible. Reject an observed conflict. A cold cache can be empty. [Apple DTS and the reporter](https://developer.apple.com/forums/thread/822025?page=2) found macOS 27 can hide IPv4 entries from bundled apps without Network Topology Observation. Avoid making this permission a prerequisite. |
| Predictable addresses for managed fleets | [Apple DTS suggests](https://developer.apple.com/forums/thread/822025) a custom [vmnet attachment](https://developer.apple.com/documentation/virtualization/vzvmnetnetworkdeviceattachment) with [DHCP reservations](https://developer.apple.com/documentation/vmnet/vmnet_network_configuration_add_dhcp_reservation%28_%3A_%3A_%3A%29) before network activation. This changes network setup, requires macOS 26+ and [networking entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.vm.networking) coverage across [build configurations](../../VirtualBuddy/Config/AppTarget.xcconfig). It cannot retrofit the existing NAT attachment. |

## Evidence and remaining validation

On macOS 27.4, a temporary unprivileged Swift reader parsed 271 host lease records for 269 distinct MACs. **All 271 had expired.** 97 records used unpadded octets. Expiries were ordered in neither direction. Ten synthetic checks covered normalization, expiry, malformed and truncated records, DUIDs and duplicate matches.

A separate Swift `NWConnection` prototype passed 11 loopback cases, including a split identification after a preamble, the 255-byte boundary, malformed input, HTTP, early close and a silent listener. It sent no application bytes.

The shell example passed six checks with mock commands. Only a matching MAC succeeded. It stopped on a mismatch, absent MAC, SSH failure, timeout or missing JSON fields. No guest was started or contacted.

**First live experiment.** Use two disposable NAT guests without VirtualBuddyGuest. Compare the selected IP and MAC with each guest’s own interface before and after a reset. Record time to lease, SSH identification and authenticated login separately. Verify bridge selection and interface binding from the signed CLI on macOS 14 and 27, including a VPN and an agent-launched shell. Check Remote Login off, a minimized VM, pause or restart during a wait, a changed lease and duplicate MACs. A stale or ambiguous result must never authorize cleanup.
