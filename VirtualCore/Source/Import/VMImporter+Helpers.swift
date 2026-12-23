import Foundation
import BuddyFoundation

extension VMImporter {
    func createBundle(forImportedVMPath path: FilePath, library: VMLibraryController) throws -> VBVirtualMachine {
        let name = path.lastComponentWithoutExtension

        let vmURL = library.libraryURL
            .appendingPathComponent(name)
            .appendingPathExtension(VBVirtualMachine.bundleExtension)

        guard !vmURL.isReadableDirectory else {
            throw "You already have a virtual machine named \(name.quoted). Rename the virtual machine in \(appName) before importing it."
        }

        let model = try VBVirtualMachine(bundleURL: vmURL, createIfNeeded: true)

        return model
    }
}
