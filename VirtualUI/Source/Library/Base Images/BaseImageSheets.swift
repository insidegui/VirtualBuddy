import SwiftUI
import VirtualCore

/// Says what a base image is while asking for the name of the one that's about to be created from a virtual machine.
struct CreateBaseImageSheet: View {
    var virtualMachineName: String
    /// What's wrong with a name, or `nil` when a base image can be created with it.
    var validate: (String) -> String?
    /// Finishes with the name of the base image, or `nil` if the user cancelled.
    var onFinish: (String?) -> Void

    @State private var name: String

    init(virtualMachineName: String, suggestedName: String, validate: @escaping (String) -> String?, onFinish: @escaping (String?) -> Void) {
        self.virtualMachineName = virtualMachineName
        self.validate = validate
        self.onFinish = onFinish
        self._name = State(initialValue: suggestedName)
    }

    private var validationError: String? { validate(name.trimmedName) }

    var body: some View {
        PromptSheetLayout(
            symbol: "square.stack.3d.up.fill",
            title: "Create Base Image",
            subtitle: "From “\(virtualMachineName)”",
            confirmTitle: "Create Base Image",
            isConfirmDisabled: validationError != nil,
            onCancel: { onFinish(nil) },
            onConfirm: { onFinish(name.trimmedName) }
        ) {
            BaseImageNameField(title: "Base Image Name", name: $name, validationError: validationError)

            VStack(alignment: .leading, spacing: 12) {
                BaseImageSheetPoint(
                    symbol: "square.on.square",
                    text: "Virtual machines created from the base image share its disk and only store what they change."
                )
                BaseImageSheetPoint(
                    symbol: "checkmark.circle",
                    text: "The original virtual machine is left exactly as it is."
                )
                BaseImageSheetPoint(
                    symbol: "person.crop.circle.badge.exclamationmark",
                    text: "They all start out with the accounts, apps and settings this one has now. Sign out of iCloud and other services in the guest first."
                )
            }
        }
    }
}

/// Asks for the name of a virtual machine that's about to be created from a base image, and for the base image when there's more than one.
struct NewLinkedVirtualMachineSheet: View {
    struct Output {
        var baseImage: VBBaseImage
        var name: String
    }

    /// The base images to choose from. With a single one, there's nothing to choose.
    var baseImages: [VBBaseImage]
    /// A name that's available for a virtual machine created from the base image.
    var suggestName: (VBBaseImage) -> String
    /// What's wrong with a name, or `nil` when a virtual machine can be created with it.
    var validate: (String) -> String?
    /// Finishes with what the user chose, or `nil` if they cancelled.
    var onFinish: (Output?) -> Void

    @State private var selection: VBBaseImage.ID
    @State private var name: String
    /// A suggested name follows the selected base image until the user writes a name of their own.
    @State private var isNameSuggested = true

    init(
        baseImages: [VBBaseImage],
        suggestName: @escaping (VBBaseImage) -> String,
        validate: @escaping (String) -> String?,
        onFinish: @escaping (Output?) -> Void
    ) {
        precondition(!baseImages.isEmpty, "There has to be a base image to create a virtual machine from")

        self.baseImages = baseImages
        self.suggestName = suggestName
        self.validate = validate
        self.onFinish = onFinish
        self._selection = State(initialValue: baseImages[0].id)
        self._name = State(initialValue: suggestName(baseImages[0]))
    }

    private var selectedBaseImage: VBBaseImage { baseImages.first { $0.id == selection } ?? baseImages[0] }

    private var validationError: String? { validate(name.trimmedName) }

    private var subtitle: String {
        baseImages.count == 1
            ? "Created from the base image “\(selectedBaseImage.name)”."
            : "Created from a base image, without copying its disk."
    }

    var body: some View {
        PromptSheetLayout(
            symbol: "plus.square.on.square",
            title: "New Virtual Machine",
            subtitle: subtitle,
            confirmTitle: "Create",
            isConfirmDisabled: validationError != nil,
            onCancel: { onFinish(nil) },
            onConfirm: { onFinish(Output(baseImage: selectedBaseImage, name: name.trimmedName)) }
        ) {
            if baseImages.count > 1 {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Base Image")
                        .font(.headline)

                    Picker("Base Image", selection: $selection) {
                        ForEach(baseImages) { baseImage in
                            Text(baseImage.name).tag(baseImage.id)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.large)
                }
                .onChange(of: selection) {
                    guard isNameSuggested else { return }
                    name = suggestName(selectedBaseImage)
                }
            }

            BaseImageNameField(title: "Virtual Machine Name", name: $name, validationError: validationError)
                .onChange(of: name) { _, newName in
                    if newName != suggestName(selectedBaseImage) { isNameSuggested = false }
                }

            Text("It shares the disk of the base image and only stores what it changes. Its accounts, apps and settings start out the same as the base image’s.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

// MARK: - Components

private struct BaseImageNameField: View {
    var title: String
    @Binding var name: String
    var validationError: String?

    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .font(.headline)

            TextField(title, text: $name)
                .textFieldStyle(.roundedBorder)
                .controlSize(.large)
                .focused($isFocused)

            ZStack(alignment: .topLeading) {
                /// The sheet keeps the size it's presented with, so there's always room for a message.
                Text(verbatim: " ")
                    .hidden()
                    .accessibilityHidden(true)

                if let validationError {
                    Text(validationError)
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .help(validationError)
                }
            }
            .font(.caption)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onAppear { isFocused = true }
    }
}

private struct BaseImageSheetPoint: View {
    var symbol: String
    var text: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol)
                .foregroundStyle(Color.accentColor)
                .frame(width: 22)

            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.callout)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private extension String {
    var trimmedName: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

#if DEBUG
#Preview("Create Base Image") {
    CreateBaseImageSheet(virtualMachineName: "macOS Development", suggestedName: "macOS Development", validate: { _ in nil }) { _ in }
}

#Preview("Create Base Image - Name Taken") {
    CreateBaseImageSheet(
        virtualMachineName: "macOS Development",
        suggestedName: "macOS Development",
        validate: { _ in "There’s already a base image with this name." }
    ) { _ in }
}

#Preview("New Virtual Machine") {
    NewLinkedVirtualMachineSheet(baseImages: [.preview], suggestName: { $0.name }, validate: { _ in nil }) { _ in }
}

#Preview("New Virtual Machine - Choice of Base Image") {
    NewLinkedVirtualMachineSheet(
        baseImages: [.preview, .previewBaseImage(named: "macOS 27 with Xcode")],
        suggestName: { $0.name },
        validate: { _ in nil }
    ) { _ in }
}
#endif
