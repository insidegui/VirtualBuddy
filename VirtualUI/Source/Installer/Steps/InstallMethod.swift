//
//  InstallMethod.swift
//  VirtualUI
//
//  Created by Guilherme Rambo on 06/03/23.
//

import Foundation
import VirtualCore

enum InstallMethod: String, Identifiable, CaseIterable, Codable, ProvidesEmptyPlaceholder {
    var id: RawValue { rawValue }

    case remoteOptions
    case localFile
    case remoteManual

    static var empty: InstallMethod { .remoteOptions }
}

enum InstallMethodSelection: Identifiable, Hashable, Codable {
    case remoteOptions(RestoreImage)
    case localFile(URL)
    case remoteManual(URL)

    var id: InstallMethod {
        switch self {
        case .remoteOptions: .remoteOptions
        case .localFile: .localFile
        case .remoteManual: .remoteManual
        }
    }
}

extension InstallMethod {
    func description(for type: VBGuestType) -> String {
        switch self {
            case .localFile:
            switch type {
            case .mac:
                return "Open an IPSW file on your Mac"
            case .linux:
                return "Open an ISO file on your Mac"
            }
            case .remoteOptions:
                return "Choose a \(type.name) installer from the catalog"
            case .remoteManual:
                return "Download a \(type.name) installer from a URL"
        }
    }

    var imageName: String {
        switch self {
            case .localFile:
                return "folder.fill"
            case .remoteOptions:
                return "square.and.arrow.down.fill"
            case .remoteManual:
                return "text.cursor"
        }
    }
}

extension VBGuestType {
    var customURLPrompt: String {
        switch self {
        case .mac:
            return "Enter the macOS IPSW URL"
        case .linux:
            return "Enter the Linux ISO URL"
        }
    }

    var restoreImagePickerPrompt: String {
        "Choose a Version of \(name)"
    }

    var installFinishedMessage: String {
        "Your \(name) Virtual Machine Is Ready"
    }
}
