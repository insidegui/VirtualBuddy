import SwiftUI
import VirtualCore

/// Every alert that's part of saving, resuming and recovering virtual machine sessions.
@MainActor
enum SavedSessionPrompts {

    // MARK: Closing and Quitting

    /// The user's preference for closing running virtual machines.
    static var closeBehavior: VMCloseBehavior { VBSettingsContainer.current.settings.closeBehavior }

    /// Introduces saving the state of a virtual machine and asks whether to save it or shut down.
    /// The answer is remembered as the default if the user asks for it.
    /// - Parameter machines: The names of the virtual machines the answer applies to.
    /// - Returns: `nil` if the user cancelled.
    static func chooseCloseAction(machines: [String], quitting: Bool, from window: NSWindow?) async -> SessionCloseChoice? {
        let result: CloseChoiceSheet.Result? = await SheetPresenter.present(from: window) { finish in
            CloseChoiceSheet(machines: machines, isQuitting: quitting, onFinish: finish)
        }

        guard let result else { return nil }

        if result.makeDefault {
            VBSettingsContainer.current.settings.closeBehavior = result.choice == .saveState ? .saveState : .shutDown
        }

        return result.choice
    }

    /// Saving isn't available: the only way to close is to shut down. A slow shutdown is waited for, never forced.
    /// - Parameter reason: Why saving isn't available. `nil` for virtual machines that can't be saved at all, so that saving isn't even mentioned.
    static func confirmShutDownInsteadOfSaving(name: String, reason: String?, quitting: Bool, from window: NSWindow?) async -> Bool {
        let alert = NSAlert()

        if let reason {
            alert.messageText = "Can’t Save “\(name)”"
            alert.informativeText = """
            \(reason)

            VirtualBuddy will wait for the guest to shut down before \(quitting ? "quitting" : "closing the window").
            """
        } else {
            alert.messageText = "Shut down “\(name)”?"
            alert.informativeText = "VirtualBuddy will wait for the guest to shut down before \(quitting ? "quitting" : "closing the window")."
        }

        alert.addButton(withTitle: "Shut Down")
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: window) == .alertFirstButtonReturn
    }

    static func confirmShutDownInsteadOfSaving(names: [(name: String, reason: String?)], from window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        let canMentionSaving = names.contains { $0.reason != nil }

        if canMentionSaving {
            alert.messageText = names.count == 1 ? "Can’t Save “\(names[0].name)”" : "Can’t Save \(names.count) Virtual Machines"
            alert.informativeText = names
                .map { item in item.reason.map { "“\(item.name)”: \($0)" } ?? "“\(item.name)” has to be shut down." }
                .joined(separator: "\n\n")
                + "\n\nVirtualBuddy will wait for shutdown to finish before quitting."
        } else {
            alert.messageText = names.count == 1 ? "Shut down “\(names[0].name)”?" : "Shut down \(names.count) virtual machines?"
            alert.informativeText = "VirtualBuddy will wait for shutdown to finish before quitting."
        }

        alert.addButton(withTitle: "Shut Down")
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: window) == .alertFirstButtonReturn
    }

    enum SaveFailureChoice {
        case retry
        case keepOpen
        case shutDown
    }

    static func presentSaveFailure(name: String, error: Error, quitting: Bool, from window: NSWindow?) async -> SaveFailureChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t Save “\(name)”"
        alert.informativeText = """
        \(error.localizedDescription)

        \(quitting ? "VirtualBuddy hasn’t quit." : "The virtual machine is still open.")
        """
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Keep Open")
        alert.addButton(withTitle: "Shut Down…")

        switch await alert.present(from: window) {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .shutDown
        default: return .keepOpen
        }
    }

    static func confirmShutDown(name: String, from window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Shut down “\(name)”?"
        alert.informativeText = "VirtualBuddy will wait for the guest to shut down. The next time you start the virtual machine, it won’t resume this session."
        alert.addButton(withTitle: "Shut Down")
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: window) == .alertFirstButtonReturn
    }

    static func confirmForceStop(name: String, from window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force stop “\(name)”?"
        alert.informativeText = "This stops the virtual machine immediately. You’ll lose unsaved work. The guest may need to recover from the unexpected shutdown."
        alert.addButton(withTitle: "Force Stop").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: window) == .alertFirstButtonReturn
    }

    static func confirmForceStopAndClose(name: String, from window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Force stop and close “\(name)”?"
        alert.informativeText = "The virtual machine will stop immediately. You’ll lose unsaved work, and the guest may need to repair its disk. Changes already written to disk will remain."
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Force Stop & Close").hasDestructiveAction = true

        return await alert.present(from: window) == .alertSecondButtonReturn
    }

    // MARK: Resuming

    enum RestoreFailureChoice {
        case retry
        case cancel
        case discardAndStart
    }

    static func presentRestoreFailure(name: String, error: Error, from window: NSWindow?) async -> RestoreFailureChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Couldn’t Resume “\(name)”"
        alert.informativeText = "\(error.localizedDescription)\n\nYour saved session hasn’t been changed."
        alert.addButton(withTitle: "Retry")
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Discard Saved Session & Start…").hasDestructiveAction = true

        switch await alert.present(from: window) {
        case .alertFirstButtonReturn: return .retry
        case .alertThirdButtonReturn: return .discardAndStart
        default: return .cancel
        }
    }

    /// The loss that discarding a saved session causes, which must be confirmed every time.
    static let discardExplanation = "You’ll lose this session and any unsaved work. VirtualBuddy keeps the virtual disks. The guest may need to recover from an unexpected shutdown."

    static func confirmDiscard(name: String, startsAfterwards: Bool, from window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Discard the saved session for “\(name)”?"
        alert.informativeText = discardExplanation
        alert.addButton(withTitle: startsAfterwards ? "Discard & Start" : "Discard").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: window) == .alertFirstButtonReturn
    }

    static func presentActiveCopyConflict(name: String, conflicts: [SavedSessionActiveCopyConflict], from window: NSWindow?) async -> SavedSessionActiveCopyConflict? {
        let alert = NSAlert()
        alert.messageText = "Can’t Resume “\(name)” Right Now"
        alert.informativeText = conflicts.map(\.explanation).joined(separator: "\n\n")

        let first = conflicts.first
        if let first {
            alert.addButton(withTitle: "Show “\(first.name)”")
        }
        alert.addButton(withTitle: "Cancel")

        guard await alert.present(from: window) == .alertFirstButtonReturn else { return nil }

        return first
    }

    // MARK: Recovery

    enum RecoveryChoice {
        case discard
        case discardAndStart
        case reinstate
        case retryStop
        case showInFinder
        case cancel
    }

    static func presentRecoveryOptions(name: String, issue: SavedSessionIssue, from window: NSWindow?) async -> RecoveryChoice {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "“\(name)” Needs Attention"
        alert.informativeText = issue.explanation

        var choices = [RecoveryChoice]()

        switch issue {
        case .interruptedAfterResume:
            choices = [.discardAndStart, .reinstate, .showInFinder]
        case .stopFailedAfterSave:
            choices = [.retryStop, .discard]
        case .unavailable:
            choices = [.discardAndStart, .showInFinder]
        }

        for choice in choices {
            let button: NSButton
            switch choice {
            case .discardAndStart: button = alert.addButton(withTitle: "Discard Saved Session & Start…")
            case .discard: button = alert.addButton(withTitle: "Discard Saved Session…")
            case .reinstate: button = alert.addButton(withTitle: "Restore Retained Session…")
            case .retryStop: button = alert.addButton(withTitle: "Retry")
            case .showInFinder: button = alert.addButton(withTitle: "Show in Finder")
            case .cancel: continue
            }
            button.hasDestructiveAction = choice == .discardAndStart || choice == .discard
        }
        alert.addButton(withTitle: "Cancel")

        let response = await alert.present(from: window)
        let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue

        return choices.indices.contains(index) ? choices[index] : .cancel
    }

    static func confirmReinstate(name: String, from window: NSWindow?) async -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Restore the retained session for “\(name)”?"
        alert.informativeText = "Restoring this session returns the virtual disks to the state they were in when you saved it. You’ll lose all changes made since then."
        alert.addButton(withTitle: "Restore & Rewind").hasDestructiveAction = true
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: window) == .alertFirstButtonReturn
    }

    // MARK: Legacy Saved States

    static func presentLegacySavedState(at url: URL) {
        let alert = NSAlert()
        alert.messageText = "Can’t Resume This Saved State"
        alert.informativeText = "An earlier version of VirtualBuddy saved this state without a copy of the virtual disks. Resuming could damage the virtual machine. The saved state file is unchanged."
        alert.addButton(withTitle: "Show in Finder")
        alert.addButton(withTitle: "OK")

        if alert.runModal() == .alertFirstButtonReturn {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }
}

extension NSAlert {
    /// Presents the alert as a sheet on the window if there is one, or as a modal alert otherwise.
    @MainActor
    func present(from window: NSWindow?) async -> NSApplication.ModalResponse {
        if let window, window.isVisible {
            return await beginSheetModal(for: window)
        } else {
            return runModal()
        }
    }
}
