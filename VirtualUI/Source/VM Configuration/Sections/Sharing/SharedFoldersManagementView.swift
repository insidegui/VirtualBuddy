//
//  SharedFoldersManagementView.swift
//  VirtualUI
//
//  Created by Guilherme Rambo on 19/07/22.
//

import SwiftUI
import VirtualCore
import ManagedPreferencesUI

struct SharedFoldersManagementView: View {
    
    @Binding var configuration: VBMacConfiguration
    @Environment(\.vmConfigurationContext) private var context

    @ManagedValue(for: .disableSharedFolders, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var sharedFoldersDisabled: Bool

    @ManagedValue(for: .disableGuestApp, schema: VirtualBuddyManagedPreferences.schema, default: false)
    private var guestAppDisabled: Bool

    @Environment(\.resolvedRestoreImage)
    private var resolvedRestoreImage
    
    @StateObject private var availabilityProvider: SharedFoldersAvailabilityProvider
    
    init(configuration: Binding<VBMacConfiguration>) {
        self._configuration = configuration
        self._availabilityProvider = .init(wrappedValue: SharedFoldersAvailabilityProvider(configuration.wrappedValue))
        self._showTip = .init(wrappedValue: !configuration.sharedFolders.isEmpty)
    }
    
    @State private var isShowingError = false
    @State private var errorMessage = "Error"
    @State private var selection = Set<VBSharedFolder.ID>()
    @State private var selectionBeingRemoved: Set<VBSharedFolder.ID>?
    @State private var isShowingRemovalConfirmation = false
    @State private var isShowingHelpPopover = false

    private var fileSharingStatus: ResolvedFeatureStatus? {
        guard configuration.systemType == .mac else { return nil }
        return resolvedRestoreImage?.feature(id: CatalogFeatureID.fileSharing)?.status
    }

    private var fileSharingUnsupported: Bool { fileSharingStatus?.isUnsupported == true }
    private var fileSharingHelp: String? {
        fileSharingUnsupported ? (fileSharingStatus?.supportMessage ?? "Not supported.") : nil
    }

    /// Whether the guest's system type and OS version can run VirtualBuddyGuest.
    private var guestAppSupport: GuestAppSupport {
        guard resolvedRestoreImage?.feature(id: CatalogFeatureID.guestApp)?.status.isUnsupported != true else { return .unsupported }
        return configuration.guestAppSupport(for: resolvedRestoreImage?.version)
    }

    private var rosettaStatus: ResolvedFeatureStatus? {
        guard configuration.systemType == .linux else { return nil }
        return resolvedRestoreImage?.feature(id: CatalogFeatureID.rosettaSharing)?.status
    }

    private var rosettaUnsupported: Bool { rosettaStatus?.isUnsupported == true }
    private var rosettaHelp: String? {
        rosettaUnsupported ? (rosettaStatus?.supportMessage ?? "Not supported.") : nil
    }

    @ViewBuilder
    private var sharedFoldersList: some View {
        GroupedList {
            List(selection: $selection) {
                ForEach($configuration.sharedFolders) { $folder in
                    SharedFolderListItem(folder: $folder)
                        .contextMenu { folderMenu(for: $folder) }
                        .tag(folder.id)
                }
            }
        } headerAccessory: {
            headerAccessory
        } footerAccessory: {
            EmptyView()
        } emptyOverlay: {
            emptyOverlay
        } addButton: { label in
            Button {
                addFolder()
            } label: {
                label.groupedListButtonLabel()
            }
            .help("Add shared folder")
        } removeButton: { label in
            Button {
                confirmRemoval()
            } label: {
                label.groupedListButtonLabel()
            }
            .help("Remove selection from shared folders")
            .disabled(selection.isEmpty)
        }
    }
    
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Group {
                if let fileSharingHelp {
                    sharedFoldersList
                        .help(fileSharingHelp)
                } else {
                    sharedFoldersList
                }
            }
            .disabled(fileSharingUnsupported || sharedFoldersDisabled)

            if sharedFoldersDisabled {
                ManagedRestrictionBannerView(title: "Shared folders are disabled by your organization.")
            }

            if configuration.systemType == .mac, fileSharingUnsupported {
                Text(VBMacConfiguration.fileSharingNotice)
                    .font(.caption)
                    .foregroundColor(.yellow)
            }

            if guestAppSupport != .unsupported, !fileSharingUnsupported, !sharedFoldersDisabled {
                guestAppNote
            }

            if context != .live, guestAppSupport == .full {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Share Clipboard", isOn: $configuration.clipboardSharingEnabled)
                    Text("Allow VirtualBuddyGuest to share the Clipboard with your Mac and other guests that have sharing turned on.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if context != .live, configuration.systemType == .linux {
                Group {
                    let rosettaToggleBind = if VBMacConfiguration.rosettaSupported && !rosettaUnsupported {
                        $configuration.rosettaSharingEnabled
                    } else {
                        Binding.constant(false)
                    }

                    if let rosettaHelp {
                        Toggle("Share Rosetta for Linux", isOn: rosettaToggleBind)
                            .disabled(true)
                            .help(rosettaHelp)
                    } else {
                        Toggle("Share Rosetta for Linux", isOn: rosettaToggleBind)
                            .disabled(!VBMacConfiguration.rosettaSupported || rosettaUnsupported)
                    }
                }
                .onChange(of: rosettaUnsupported) { _, isUnsupported in
                    if isUnsupported {
                        configuration.rosettaSharingEnabled = false
                    }
                }
                .onAppear {
                    if rosettaUnsupported {
                        configuration.rosettaSharingEnabled = false
                    }
                }

                Toggle("Share Clipboard", isOn: $configuration.clipboardSharingEnabled)
                    .help("Share the clipboard between your Mac and the virtual machine. Requires a compatible clipboard agent in the guest.")

                if !rosettaUnsupported, let rosettaSharingNotice = VBMacConfiguration.rosettaSharingNotice() {
                    Text(try! AttributedString(markdown: rosettaSharingNotice))
                        .font(.caption)
                        .foregroundColor(.yellow)
                }
            }
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { note in
            availabilityProvider.refreshAvailabilityIfNeeded(with: note)
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { note in
            availabilityProvider.refreshAvailabilityIfNeeded(with: note)
        }
        .onChange(of: configuration) { _, newValue in
            availabilityProvider.configuration = newValue
            availabilityProvider.refreshAvailability()
        }
        .onChange(of: configuration.sharedFolders.count) { _, newValue in
            if newValue > 0 {
                withAnimation(.spring()) {
                    showTip = true
                }
            }
        }
        .alert("Unable to Add Shared Folder", isPresented: $isShowingError) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(errorMessage)
        }
        .confirmationDialog("Remove Folders", isPresented: $isShowingRemovalConfirmation, titleVisibility: .visible, presenting: selectionBeingRemoved) { folders in
            Button(role: .cancel) {
                isShowingRemovalConfirmation = false
            } label: {
                Text("Cancel")
            }

            Button(role: .destructive) {
                guard let selectionBeingRemoved else {
                    assertionFailure("How did we get here without a selection?")
                    return
                }

                remove(selectionBeingRemoved)
            } label: {
                Text(removalConfirmationTitle(with: folders))
            }
        } message: { folders in
            Text(removalConfirmationMessage(with: folders))
        }
    }
    
    @ViewBuilder
    private var emptyOverlay: some View {
        if configuration.sharedFolders.isEmpty {
            Text("No shared folders.")
            Button("Add Shared Folder") {
                addFolder()
            }
            .buttonStyle(.link)
        }
    }

    @State private var showTip = false
    
    @ViewBuilder
    private var headerAccessory: some View {
        HStack {
            Text("Shared Folders")
                .frame(maxWidth: .infinity, alignment: .leading)

            if showTip {
                Button {
                    isShowingHelpPopover.toggle()
                } label: {
                    Image(systemName: "questionmark.circle.fill")
                }
                .buttonStyle(.borderless)
                .transition(.opacity)
                .popover(isPresented: $isShowingHelpPopover) {
                    mountTip
                }
                .help("Shared folders help")
            }
        }
    }
    
    @ViewBuilder
    private var mountTip: some View {
        let tooltipCommon = """
        To make your shared folders available in the virtual machine,
        run the following command in Terminal (Applications > Utilities > Terminal):

        ```
        mkdir -p ~/Desktop/VirtualBuddyShared && mount -t virtiofs VirtualBuddyShared ~/Desktop/VirtualBuddyShared
        ```

        A folder named "VirtualBuddyShared" will show up on the Desktop.
        """

        let rosettaVm = context != .live && VBMacConfiguration.rosettaSupported && configuration.systemType == .linux

        let tooltipRosetta = if rosettaVm {
            """


            To make Rosetta binaries available in the Linux virtual machine,
            run the following command in the Linux guest's Terminal:

            ```
            mount -t virtiofs Rosetta /mnt
            ```

            The Rosetta binaries will be ready in `/mnt`. Follow [this instruction](https://developer.apple.com/documentation/virtualization/running_intel_binaries_in_linux_vms_with_rosetta#3978489) to allow x86-64 binaries to be run on the Linux guest.
            """
        } else {
            ""
        }
        let tooltipRosettaInstall = if rosettaVm && !VBMacConfiguration.rosettaInstalled() {
                """


                Rosetta cannot be used unless installed on the host.
                To install Rosetta, run the following command in host's Terminal:

                ```
                softwareupdate --install-rosetta
                ```
                """
        } else {
            ""
        }

        let tooltipTexts = [tooltipCommon, tooltipRosetta, tooltipRosettaInstall].joined()

        let tooltipAttributedText = try! AttributedString(
            markdown: tooltipTexts,
            options: AttributedString.MarkdownParsingOptions(interpretedSyntax:.inlineOnlyPreservingWhitespace)
        )
        Text(tooltipAttributedText)
        .textSelection(.enabled)
        .foregroundColor(.white)
        .padding()
        .multilineTextAlignment(.leading)
    }

    @ViewBuilder
    private var guestAppNote: some View {
        if configuration.guestAdditionsEnabled {
            Text("VirtualBuddyGuest is required for mounting shared folders automatically in the virtual machine.")
                .font(.caption)
                .foregroundStyle(.secondary)
        } else {
            VStack(alignment: .leading, spacing: 8) {
                Label("VirtualBuddyGuest is required for mounting shared folders automatically, but it’s not enabled for this virtual machine.", systemImage: "exclamationmark.triangle.fill")
                    .foregroundColor(.yellow)

                if context != .live, !guestAppDisabled {
                    Button("Enable VirtualBuddyGuest") {
                        configuration.guestAdditionsEnabled = true
                    }
                    .controlSize(.small)
                }
            }
        }
    }

    @ViewBuilder
    private func folderMenu(for folder: Binding<VBSharedFolder>) -> some View {
        Group {
            Toggle("Enabled", isOn: folder.isEnabled)
            
            Toggle("Read Only", isOn: folder.isReadOnly)

            Divider()

            Button("Reveal In Finder") {
                NSWorkspace.shared.selectFile(folder.wrappedValue.url.path, inFileViewerRootedAtPath: folder.wrappedValue.url.deletingLastPathComponent().path)
            }
        }
        .disabled(!availabilityProvider.isFolderAvailable(folder.wrappedValue))

        Button("Remove") {
            confirmRemoval(for: [folder.wrappedValue.id])
        }
    }

    private func addFolder() {
        guard let newFolderURL = NSOpenPanel.run(accepting: [.folder], defaultDirectoryKey: "sharedFolders") else {
            return
        }

        do {
            try configuration.addSharedFolder(with: newFolderURL)
        } catch {
            errorMessage = error.localizedDescription
            isShowingError = true
        }
    }

    private func confirmRemoval(for folders: Set<VBSharedFolder.ID>? = nil) {
        let targetFolders = folders ?? selection

        guard !targetFolders.isEmpty else { return }
        selectionBeingRemoved = targetFolders
        isShowingRemovalConfirmation = true
    }

    private func remove(_ identifiers: Set<VBSharedFolder.ID>) {
        configuration.removeSharedFolders(with: identifiers)
    }

    private func removalConfirmationTitle(with selection: Set<VBSharedFolder.ID>) -> String {
        guard selection.count == 1, let singleID = selection.first, let folder = configuration.sharedFolders.first(where: { $0.id == singleID }) else {
            return "Remove \(selection.count) Folders"
        }

        return "Remove \"\(folder.shortNameForDialogs)\""
    }

    private func removalConfirmationMessage(with selection: Set<VBSharedFolder.ID>) -> String {
        guard selection.count == 1, let singleID = selection.first, let folder = configuration.sharedFolders.first(where: { $0.id == singleID }) else {
            return "Are you sure you'd like to remove \(selection.count) shared folders?"
        }

        return "Are you sure you'd like to remove \"\(folder.shortNameForDialogs)\" from the shared folders?"
    }
}

private final class SharedFoldersAvailabilityProvider: ObservableObject {
    
    var configuration: VBMacConfiguration
    
    init(_ configuration: VBMacConfiguration) {
        self.configuration = configuration
        refreshAvailability()
    }
    
    @Published private(set) var folderAvailability: [VBSharedFolder.ID: Bool] = [:]
    
    func isFolderAvailable(_ folder: VBSharedFolder) -> Bool {
        folderAvailability[folder.id] ?? false
    }
    
    func refreshAvailability() {
        for folder in configuration.sharedFolders {
            folderAvailability[folder.id] = folder.isAvailable
        }
    }
    
    func refreshAvailabilityIfNeeded(with notification: Notification) {
        guard let volumeURL = notification.userInfo?["NSWorkspaceVolumeURLKey"] as? URL else { return }
        guard configuration.hasSharedFolders(inVolume: volumeURL) else { return }
        
        refreshAvailability()
    }
    
}

#if DEBUG
struct SharedFoldersManagementView_Previews: PreviewProvider {
    static var previews: some View {
        SharingConfigurationView_Previews.previews
    }
}
#endif
