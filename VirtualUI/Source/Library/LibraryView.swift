//
//  LibraryView.swift
//  VirtualBuddy
//
//  Created by Guilherme Rambo on 10/04/22.
//

import SwiftUI
import VirtualCore

public extension String {
    static let vb_libraryWindowID = "library"
}

private extension UserDefaults {
    /// Not using `AppStorage` because this can't update the view.
    var hasSeenFirstLaunchExperience: Bool {
        get { bool(forKey: #function) }
        set {
            set(newValue, forKey: #function)
            synchronize()
        }
    }
}

public struct LibraryView: View {
    @ObservedObject private var settingsContainer = VBSettingsContainer.current

    @EnvironmentObject private var library: VMLibraryController
    @EnvironmentObject private var sessionManager: VirtualMachineSessionUIManager

    @Environment(\.openCocoaWindow)
    private var openCocoaWindow

    @Environment(\.openSettings)
    private var openSettings

    /// Whether the first launch experience has been presented in the current app session.
    /// The defaults flag itself is not read again, but this is set whenever a non-empty library state is shown.
    @State private var canShowFirstLaunchExperience = true

    private var shouldShowFirstLaunchExperienceOnEmptyLibrary: Bool {
        guard #available(macOS 15.0, *) else { return false }
        return canShowFirstLaunchExperience && (!hasSeenFirstLaunchExperience || UserDefaults.standard.bool(forKey: "VBForceFirstLaunchExperience"))
    }

    /// Set on view initialization only so that when the defaults flag is updated, it doesn't cause the first launch experience to disappear.
    private let hasSeenFirstLaunchExperience: Bool

    public init() {
        hasSeenFirstLaunchExperience = UserDefaults.standard.hasSeenFirstLaunchExperience
    }

    public var body: some View {
        libraryContents
            .frame(minWidth: 900, maxWidth: .infinity, minHeight: 600, maxHeight: .infinity)
            .toolbar(content: { toolbarContents })
            .task {
                #if DEBUG
                if UserDefaults.standard.bool(forKey: "VBOpenSettings") {
                    openSettings()
                }
                #endif
            }
    }

    @ToolbarContentBuilder
    private var toolbarContents: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            /// Only there for those who use base images, so that the library looks the same as ever for everyone else.
            if VBBaseImage.isSupportedByHost, !library.baseImages.isEmpty {
                Button {
                    BaseImagePrompts.openBaseImagesWindow(library: library)
                } label: {
                    Image(systemName: "square.stack.3d.up")
                }
                .help("Base images")
            }

            Button {
                openCocoaWindow {
                    VMInstallationWizard(library: library)
                }
            } label: {
                Image(systemName: "plus")
            }
            .help("New virtual machine")
        }
    }

    private var gridSpacing: CGFloat { 16 }
    private var gridItemMinSize: CGFloat { 240 }
    private var gridColumns: [GridItem] {
        [.init(.adaptive(minimum: gridItemMinSize), spacing: gridSpacing)]
    }
    
    @ViewBuilder
    private var libraryContents: some View {
        ZStack {
            BlurHashFullBleedBackground(content: .blurHash(.virtualBuddyBackground))
                .ignoresSafeArea()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .fullBleedBackgroundDimmed(![.loaded, .loading].contains(library.state.id))

            Group {
                switch library.state {
                case .loaded(let machines):
                    grid(machines)
                        .task { canShowFirstLaunchExperience = false }
                case .empty:
                    if shouldShowFirstLaunchExperienceOnEmptyLibrary {
                        FirstLaunchExperienceView {
                            sessionManager.launchInstallWizard(library: library)
                        }
                        .task { UserDefaults.standard.hasSeenFirstLaunchExperience = true }
                    } else {
                        libraryEmptyMessage
                    }
                case .loading:
                    EmptyView()
                case .volumeNotMounted:
                    libraryVolumeNotMountedMessage
                case .directoryMissing:
                    libraryDirectoryMissingMessage
                }
            }
            .transition(.scale(scale: 1.5).combined(with: .opacity))
        }
        .animation(.snappy, value: library.state.id)
    }

    @ViewBuilder
    private func grid(_ machines: [VBVirtualMachine]) -> some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                LazyVGrid(columns: gridColumns, spacing: gridSpacing) {
                    ForEach(machines) { vm in
                        Button {
                            sessionManager.launch(vm, library: library, options: nil)
                        } label: {
                            LibraryItemView(vm: vm, name: vm.name)
                        }
                        .buttonStyle(.vbLibraryItem)
                        .environmentObject(library)
                        .transition(.scale(scale: 0.3).combined(with: .opacity))
                        .id(vm.id)
                    }
                }
                .padding()
                .padding(.top)
            }
            /// Brings a virtual machine that was just duplicated into view.
            .onChange(of: library.recentlyDuplicatedMachineIdentifier) { _, identifier in
                guard let identifier else { return }
                withAnimation { proxy.scrollTo(identifier, anchor: .center) }
            }
        }
        .environment(\.virtualBuddyShowDesktopPictureThumbnails, settingsContainer.settings.showDesktopPictureThumbnails)
    }

    @ViewBuilder
    private var libraryVolumeNotMountedMessage: some View {
        BackportedContentUnavailableView(
            "Library Not Mounted",
            systemImage: "externaldrive.badge.questionmark",
            description: Text("""
            Mount the volume that contains your library, then click Try Again.
            """)
        ) {
            Button("Try Again") {
                library.loadMachines()
            }
            .keyboardShortcut(.defaultAction)

            Button("Open Settings") {
                openSettings()
            }
        }
    }

    @ViewBuilder
    private var libraryDirectoryMissingMessage: some View {
        BackportedContentUnavailableView(
            "Library Missing",
            systemImage: "questionmark.folder",
            description: Text("""
            Check the library location in General settings. If the folder exists, make sure VirtualBuddy has permission to access it.

            If you deleted the folder, you can start a new empty library.
            """)
        ) {
            Button("Open Settings") {
                openSettings()
            }
            .keyboardShortcut(.defaultAction)

            Button("Create Empty Library") {
                library.loadMachines(createLibrary: true)
            }
        }
    }

    @ViewBuilder
    private var libraryEmptyMessage: some View {
        BackportedContentUnavailableView(
            "No Virtual Machines",
            systemImage: "square.grid.2x2",
            description: Text("""
            Create a virtual machine or choose a different library in General settings.
            """)
        ) {
            Button("Create Virtual Machine") {
                sessionManager.launchInstallWizard(library: library)
            }
            .keyboardShortcut(.defaultAction)

            Button("Open Settings") {
                openSettings()
            }
        }
    }
}

fileprivate extension URL {
    var collapsedHomePath: String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

#if DEBUG
#Preview("Populated") {
    LibraryView()
        .environmentObject(VMLibraryController.preview)
        .environmentObject(VirtualMachineSessionUIManager.shared)
}

#Preview("Empty") {
    LibraryView()
        .environmentObject(VMLibraryController.preview(.empty))
        .environmentObject(VirtualMachineSessionUIManager.shared)
}

#Preview("Missing") {
    LibraryView()
        .environmentObject(VMLibraryController.preview(.directoryMissing))
        .environmentObject(VirtualMachineSessionUIManager.shared)
}

#Preview("Ejected") {
    LibraryView()
        .environmentObject(VMLibraryController.preview(.volumeNotMounted))
        .environmentObject(VirtualMachineSessionUIManager.shared)
}
#endif
