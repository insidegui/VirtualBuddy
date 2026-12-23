//
//  GeneralSettingsView.swift
//  VirtualBuddy
//
//  Created by Guilherme Rambo on 20/06/25.
//

import SwiftUI
import VirtualCore
import BuddyUI

struct GeneralSettingsView: View {
    @Binding var settings: VBSettings
    @Binding var enableAutomaticUpdates: Bool
    @State private var alert = AlertContent()

    var body: some View {
        SettingsPane {
            SettingsRow("Library location:") {
                FileSystemPathFormControl(
                    url: settings.libraryURL,
                    contentTypes: [.folder],
                    defaultDirectoryKey: "library",
                    setURL: setLibraryURL
                )
                SettingsCaption("Virtual machines and downloads are saved here.")
            }

            SettingsRow("Other locations:") {
                Toggle("Show virtual machines from other locations", isOn: $settings.showExternalVirtualMachinesInLibrary)
                SettingsCaption("VirtualBuddy adds them to the library without moving files.")
            }

            SettingsDivider()

            SettingsRow("When closing a virtual machine:") {
                Picker("When closing a running virtual machine", selection: $settings.closeBehavior) {
                    ForEach(VMCloseBehavior.allCases) { behavior in
                        Text(behavior.title)
                            .tag(behavior)
                    }
                }
                .labelsHidden()
                .fixedSize()
                SettingsCaption("“Save state” lets you resume macOS virtual machines later.")
            }

            SettingsDivider()

            SettingsRow("App updates:") {
                Toggle("Automatically check for updates", isOn: $enableAutomaticUpdates)
            }
            SettingsRow("Beta updates:") {
                if settings.updateChannel == .beta {
                    Button("Turn Off Beta Updates", action: confirmDisableBeta)
                } else {
                    Button("Join Beta…", action: confirmJoinBeta)
                }
            }
        }
        .alert($alert)
    }

    private func setLibraryURL(_ url: URL) {
        if let errorMessage = url.performWriteTest() {
            alert = AlertContent(errorMessage)
        } else {
            settings.libraryURL = url
        }
    }

    private func confirmDisableBeta() {
        if AppUpdateChannel.defaultChannel(for: .current) == .beta {
            /// If beta is disabled while running a beta release, user needs to reinstall release build manually.
            confirmDisableBetaNeedsReinstall()
        } else {
            /// If beta is disabled while running a non-beta release, no further action is needed.
            settings.updateChannel = .release
        }
    }

    /// Shown when user disables beta while running a beta release, which requires reinstalling a release version
    /// in order to effectivelly get out of the beta train.
    private func confirmDisableBetaNeedsReinstall() {
        let alert = NSAlert()
        alert.messageText = "Return to the latest release of VirtualBuddy?"
        alert.informativeText = "To leave the beta, download the latest release from GitHub and replace your installed copy of VirtualBuddy."
        alert.addButton(withTitle: "Open GitHub")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        settings.updateChannel = .release

        guard let url = URL(string: "https://github.com/insidegui/VirtualBuddy/releases/latest") else { return }

        NSWorkspace.shared.open(url)
    }

    private func confirmJoinBeta() {
        let alert = NSAlert()
        alert.messageText = "Join the VirtualBuddy beta?"
        alert.informativeText = "You’ll receive updates before their public release. To switch back after installing a beta, download and install the latest release from GitHub."
        alert.addButton(withTitle: "Join Beta")
        alert.addButton(withTitle: "Cancel")

        guard alert.runModal() == .alertFirstButtonReturn else {
            return
        }

        settings.updateChannel = .beta
    }
}

extension URL {
    func performWriteTest() -> String? {
        if !FileManager.default.fileExists(atPath: path) {
            return "The folder “\(lastPathComponent)” doesn’t exist."
        }

        do {
            let testFileURL = appendingPathComponent(".vbtest-\(UUID().uuidString)")
            guard FileManager.default.createFile(atPath: testFileURL.path, contents: nil) else {
                throw CocoaError(.fileWriteNoPermission)
            }
            try FileManager.default.removeItem(at: testFileURL)
            return nil
        } catch {
            return "VirtualBuddy can’t save files in “\(lastPathComponent)”. Check the folder’s permissions or choose another folder."
        }
    }
}

#if DEBUG
#Preview("Library Settings") {
    SettingsScreen.preview(.general)
}
#endif
