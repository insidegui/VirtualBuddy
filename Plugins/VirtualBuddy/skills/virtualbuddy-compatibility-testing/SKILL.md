---
name: virtualbuddy-compatibility-testing
description: Compare application behavior across macOS versions and builds in VirtualBuddy and collect reproducible evidence.
---

# Verify across macOS versions

Choose approved machines with list_vms. Confirm each requested version against a live system report after startup. Record the UUID, OS build, app revision and relevant initial state. Report missing coverage explicitly.

Use the Xcode debugging workflow for source projects. Keep one active run at a time per destination. Stop your own run before switching schemes. Repeat the same input sequence and checks with equivalent window size and app state. Verify the original failure before editing and repeat the checks after rebuilding. Include a known working OS when requested.

For each build report the observed outcome, supporting screenshots or debugger evidence, and any blockers. Separate a failed launch or missing permission from a reproduced app defect.
