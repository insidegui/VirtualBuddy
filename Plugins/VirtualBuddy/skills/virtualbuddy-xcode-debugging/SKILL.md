---
name: virtualbuddy-xcode-debugging
description: Reproduce, debug, and verify macOS app bugs in VirtualBuddy using the host Xcode project and Xcode MCP.
---

# Debug an app in VirtualBuddy

1. Use XcodeListWorkspaces and XcodeListSchemes to identify the project or workspace path and original app scheme. Record the active scheme and destination. Use XcodeListTargets and GetTargetBuildSettings if necessary to identify an arm64 macOS app with a compatible deployment target.
2. Choose an approved machine with Control using list_vms. Match system.version and build. Cached reports and machine names are hints. Start or resume it and confirm the live OS with vm_status. Visual readiness can precede the guest connection. If guestAppConnected is false, inspect for a login prompt and recheck vm_status before setup.
3. Call xcode_debug_status with the absolute workspace or project path and original scheme. For notConfigured or needsRepair, call ensure_xcode_debug_scheme with the same arguments. Resolve blockers before Run. Never edit the generated scheme, grant permissions, or register devices yourself.
4. Refresh XcodeListSchemes. Match the returned personal scheme in the requested container. If needed, close and reopen only the workspace you opened through Xcode MCP. Switch with XcodeSwitchScheme, using the disambiguated name if necessary. Verify the native macOS **My Mac** destination after switching. VirtualBuddy routes the Run action to the guest.
5. Keep bindingID and nextRunID from the latest ready result before each launch. Call RunProject with attachDebugger=true. Call wait_for_debug_run with those IDs. Confirm connected and use InvokeDebuggerCommand to check the remote process and GetConsoleOutput for logs. If a launch times out, check the same run before retrying. See [Troubleshooting](references/troubleshooting.md).
6. Reproduce the reported behavior using VirtualBuddy input and screenshots. Record the baseline, edit the host source, stop your run with StopProject, then repeat from preflight for a fresh run ID. Verify the same steps on the same guest. Report OS build and evidence, including any checks that could not run. Restore the previous scheme and destination if still yours to change.
