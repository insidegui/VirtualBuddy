import SwiftUI
import VirtualCore

/// Everything that's presented about base images and the virtual machines created from them.
@MainActor
public enum BaseImagePrompts {

    private static let windowID = "base-images"

    /// Opens the window that lists the base images in the library, or brings it to the front.
    public static func openBaseImagesWindow(library: VMLibraryController) {
        OpenCocoaWindowAction.default(id: windowID) {
            BaseImagesView()
                .environmentObject(library)
        }
    }

    /// Asks what to call a base image created from the virtual machine, then creates it.
    static func createBaseImage(from vm: VBVirtualMachine, in library: VMLibraryController) async {
        /// What made the virtual machine eligible may have changed since the command was offered.
        if let issue = library.baseImageCreationIssue(for: vm) {
            NSAlert(error: BaseImageError.notEligible(issue)).runModal()
            return
        }

        let name: String? = await SheetPresenter.present(from: NSApp?.keyWindow) { finish in
            CreateBaseImageSheet(
                virtualMachineName: vm.name,
                suggestedName: availableName(basedOn: vm.name) { try library.urlForNewBaseImage(named: $0) },
                validate: { name in issue { try library.urlForNewBaseImage(named: name) } },
                onFinish: finish
            )
        }

        guard let name else { return }

        do {
            try await library.createBaseImage(from: vm, named: name)

            /// Shows the user where the base image went, which is also where virtual machines are created from it.
            openBaseImagesWindow(library: library)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    /// Asks what to call a virtual machine created from one of the base images, then creates it.
    /// - Returns: The new virtual machine, or `nil` if the user cancelled or it couldn't be created.
    @discardableResult
    static func createVirtualMachine(from baseImages: [VBBaseImage], in library: VMLibraryController) async -> VBVirtualMachine? {
        guard !baseImages.isEmpty else { return nil }

        let output: NewLinkedVirtualMachineSheet.Output? = await SheetPresenter.present(from: NSApp?.keyWindow) { finish in
            NewLinkedVirtualMachineSheet(
                baseImages: baseImages,
                suggestName: { baseImage in availableName(basedOn: baseImage.name) { try library.urlForNewVirtualMachine(named: $0) } },
                validate: { name in issue { try library.urlForNewVirtualMachine(named: name) } },
                onFinish: finish
            )
        }

        guard let output else { return nil }

        do {
            return try await library.createVirtualMachine(from: output.baseImage, named: output.name)
        } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    /// Makes sure the user means to discard what a virtual machine has changed since it was created, then resets it to its base image.
    static func resetToBaseImage(_ vm: VBVirtualMachine, in library: VMLibraryController) async {
        guard let reference = vm.baseImageReference else { return }

        let baseImageName = library.baseImage(for: vm)?.name ?? reference.name
        let savedState = vm.savedSession == nil ? "" : ", including its saved state"

        let confirmed = await NSAlert.runConfirmationAlert(
            title: "Reset “\(vm.name)”?",
            message: "Everything it has changed since it was created from the base image “\(baseImageName)” will be deleted\(savedState). This can’t be undone.",
            continueButtonTitle: "Reset",
            continueButtonIsDestructive: true
        )

        guard confirmed else { return }

        do {
            try await library.resetToBaseImage(vm)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    static func moveToTrash(_ baseImage: VBBaseImage, in library: VMLibraryController) async {
        do {
            try await library.moveToTrash(baseImage)
        } catch {
            NSAlert(error: error).runModal()
        }
    }

    // MARK: - Names

    /// What's wrong with a name according to the check, or `nil` if it passes.
    ///
    /// The message goes on a single line under the field the name is typed in, so it's kept to what's wrong.
    private static func issue(_ check: () throws -> Void) -> String? {
        do {
            try check()
            return nil
        } catch BaseImageError.nameInUse {
            return "There’s already a base image with this name."
        } catch is VBVirtualMachine.BundleAlreadyExistsError {
            return "Another virtual machine is already using this name."
        } catch {
            return error.localizedDescription
        }
    }

    /// The name itself when it's available, otherwise the first of "Name 2", "Name 3" and so on that is.
    private static func availableName(basedOn name: String, check: (String) throws -> Void) -> String {
        guard issue({ try check(name) }) != nil else { return name }

        return (2...99)
            .lazy
            .map { "\(name) \($0)" }
            .first { candidate in issue { try check(candidate) } == nil } ?? name
    }

}
