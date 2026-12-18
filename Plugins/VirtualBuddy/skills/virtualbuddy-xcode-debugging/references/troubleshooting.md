# Debugging blockers

- permissionRequired means the developer must review automation, Control, developer features or project folders in VirtualBuddy settings.
- If the guest is connected but lacks debugging support, update VirtualBuddyGuest from the guest disk. A missing debugServerAvailable field means an older guest will check at launch. A false value requires Apple’s Command Line Tools or Xcode in the guest.
- pending means the broker has not received Run. Check build errors, Run pre-actions and the active scheme. Never count a local launch as a guest test.
- During checkingProvisioning, look for a registration prompt in VirtualBuddy. Device registration and use of team credentials require the developer. Verify Debug signing and get-task-allow for the app and embedded targets.
- preparingSymbols may take minutes on the first run. Reuse the same run IDs for bounded waits. For waitingForDebugger check the Xcode debugger and console. On failed, inspect failedDuring and Xcode diagnostics. On ended, investigate an early exit before rerunning.
