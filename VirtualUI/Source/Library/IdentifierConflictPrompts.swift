import SwiftUI
import VirtualCore

/// Every alert about virtual machines that can't be told apart because they have the same identifier,
/// which happens when a bundle is copied outside of VirtualBuddy.
@MainActor
enum IdentifierConflictPrompts {

    /// Explains the conflict a virtual machine in the library has and offers to fix it by giving that virtual machine a new identifier.
    static func resolveConflict(for vm: VBVirtualMachine, in library: VMLibraryController) async {
        let others = library.identifierConflicts(for: vm)

        /// The conflict may have been fixed from the other virtual machine since the user was shown the warning.
        guard !others.isEmpty else { return }

        let text = IdentifierConflictText(vm: vm, others: others)

        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = text.resolveTitle
        alert.informativeText = text.resolveMessage
        alert.addButton(withTitle: "Give New Identifier")
        alert.addButton(withTitle: "Cancel")

        guard await alert.present(from: NSApp?.keyWindow) == .alertFirstButtonReturn else { return }

        do {
            try library.assignNewIdentifier(to: vm)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Asks whether a virtual machine that's being opened from outside the library can be given a new identifier,
    /// which it needs in order to be told apart from the ones already in the library.
    static func confirmAddingCopy(_ vm: VBVirtualMachine, conflictingWith existing: [VBVirtualMachine]) async -> Bool {
        let text = IdentifierConflictText(vm: vm, others: existing)

        let alert = NSAlert()
        alert.messageText = text.addCopyTitle
        alert.informativeText = text.addCopyMessage
        alert.addButton(withTitle: "Add and Open")
        alert.addButton(withTitle: "Cancel")

        return await alert.present(from: NSApp?.keyWindow) == .alertFirstButtonReturn
    }

}

/// What's said about a virtual machine that has the same identifier as others.
struct IdentifierConflictText {
    /// The virtual machine that gets a new identifier.
    let subject: String
    /// The virtual machines that keep the identifier.
    let others: String
    let isSingleOther: Bool

    init(vm: VBVirtualMachine, others: [VBVirtualMachine]) {
        /// Copies often keep the name of the original, in which case only where they're stored tells them apart.
        let needsLocation = others.contains { $0.name == vm.name }

        self.subject = vm.conflictLabel(includingLocation: needsLocation)
        self.others = others
            .map { $0.conflictLabel(includingLocation: needsLocation && $0.name == vm.name) }
            .formatted(.list(type: .and))
        self.isSingleOther = others.count == 1
    }

    private static let cause = "This happens when a virtual machine is copied in Finder instead of duplicated in VirtualBuddy."

    // MARK: Fixing a Conflict in the Library

    var resolveTitle: String { "VirtualBuddy Can’t Tell These Virtual Machines Apart" }

    var resolveMessage: String {
        """
        \(subject) and \(others) have the same internal identifier. \(Self.cause)

        Until this is fixed, features that look for a specific virtual machine, such as Xcode debugging and vbctl, can’t tell which one you mean.

        To fix it, VirtualBuddy can give \(subject) a new identifier. Nothing inside the virtual machine changes.

        Xcode schemes and scripts you’ve already set up will stop using \(subject). To have them keep using it, cancel and do this from \(isSingleOther ? "the other virtual machine" : "the other virtual machines") instead.
        """
    }

    /// Shown where the warning is, before the user asks for the explanation.
    var warningSummary: String {
        "VirtualBuddy can’t tell this virtual machine apart from \(others). Click to fix."
    }

    /// For features that were asked to find one virtual machine and found several.
    var ambiguityError: String {
        "VirtualBuddy can’t tell \(subject) and \(others) apart, because they have the same internal identifier. To fix this, click the warning on one of them in the VirtualBuddy library, then try again."
    }

    // MARK: Opening a Copy

    var addCopyTitle: String { "Add This Virtual Machine as a Separate One?" }

    var addCopyMessage: String {
        """
        \(subject) has the same internal identifier as \(others), which \(isSingleOther ? "is" : "are") already in your library. \(Self.cause)

        To open it, VirtualBuddy needs to give it a new identifier so that it can be told apart. Nothing inside the virtual machine changes, and \(others) \(isSingleOther ? "is" : "are") not affected.
        """
    }
}

private extension VBVirtualMachine {
    /// How the virtual machine is referred to in text about a conflict.
    func conflictLabel(includingLocation: Bool) -> String {
        guard includingLocation else { return "“\(name)”" }

        let location = (bundleURL.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath

        return "“\(name)” in \(location)"
    }
}
