import Cocoa

public extension VMLibraryController {

    var baseImageStore: VBBaseImageStore { VBBaseImageStore(libraryURL: libraryURL) }

    internal func reloadBaseImages() {
        let loaded = libraryURL.isReadableDirectory ? baseImageStore.baseImages() : []

        if loaded != baseImages { baseImages = loaded }
    }

    /// The base image that the virtual machine was created from, if it has one that can be found.
    func baseImage(for vm: VBVirtualMachine) -> VBBaseImage? {
        guard let reference = vm.baseImageReference else { return nil }

        return baseImages.first { $0.id == reference.id } ?? (try? baseImageStore.resolve(reference))
    }

    /// The virtual machines in the library that were created from the base image.
    func virtualMachines(linkedTo baseImage: VBBaseImage) -> [VBVirtualMachine] {
        virtualMachines.filter { $0.configuration.baseImageReferences.contains { $0.id == baseImage.id } }
    }

    /// Why a base image can't be created from the virtual machine right now, or `nil` when it can.
    func baseImageCreationIssue(for vm: VBVirtualMachine) -> String? {
        guard VBBaseImage.isSupportedByHost else {
            return BaseImageError.requiresNewerSystem.localizedDescription
        }

        if let reason = BaseImageCreator.ineligibilityReason(for: vm) { return reason }

        guard !isExecuting(vm) else {
            return "Shut down “\(vm.name)” before creating a base image from it."
        }

        return nil
    }

    /// Creates a base image from a virtual machine, which is left as it is.
    ///
    /// Just like when it's being duplicated, the virtual machine can't be started, renamed or trashed until the base image is complete.
    @discardableResult
    func createBaseImage(from vm: VBVirtualMachine, named name: String) async throws -> VBBaseImage {
        try reservations.requireAccess(to: vm)
        guard VBBaseImage.isSupportedByHost else { throw BaseImageError.requiresNewerSystem }

        let destinationURL = try urlForNewBaseImage(named: name)

        guard !isBeingDuplicated(vm) else {
            throw Failure("Wait for VirtualBuddy to finish copying “\(vm.name)”, then try again.")
        }

        duplicatingMachineIdentifiers.insert(vm.id)
        baseImageSourceMachineIdentifiers.insert(vm.id)
        defer {
            duplicatingMachineIdentifiers.remove(vm.id)
            baseImageSourceMachineIdentifiers.remove(vm.id)
        }

        func create() async throws -> VBBaseImage {
            /// Checked inside the exclusion, since the virtual machine could have been started while this was waiting for its turn.
            if let issue = baseImageCreationIssue(for: vm) {
                throw BaseImageError.notEligible(issue)
            }

            return try await performOffMainActor {
                try BaseImageCreator().createBaseImage(from: vm, at: destinationURL)
            }
        }

        let baseImage: VBBaseImage

        if let controller = activeController(for: vm.id) {
            baseImage = try await controller.performExclusively { try await create() }
        } else {
            baseImage = try await create()
        }

        reloadBaseImages()

        return baseImage
    }

    /// Creates a virtual machine from a base image. The virtual machine shares the disk of the base image and only stores what it changes.
    @discardableResult
    func createVirtualMachine(from baseImage: VBBaseImage, named name: String) async throws -> VBVirtualMachine {
        guard VBBaseImage.isSupportedByHost else { throw BaseImageError.requiresNewerSystem }

        let lock = try ReservationLock(baseImage.bundleURL, exclusive: false)
        defer { withExtendedLifetime(lock) {} }
        let destinationURL = try urlForNewVirtualMachine(named: name)

        let vm = try await performOffMainActor {
            try LinkedVMProvisioner().createVirtualMachine(from: baseImage, at: destinationURL)
        }

        didCreateVirtualMachine(vm)

        recentlyDuplicatedMachineIdentifier = vm.id

        return vm
    }

    /// Discards everything a virtual machine has changed since it was created from its base image, including its saved session.
    func resetToBaseImage(_ vm: VBVirtualMachine) async throws {
        func checkForDuplication() throws {
            guard !isBeingDuplicated(vm) else {
                throw Failure("Wait for VirtualBuddy to finish duplicating “\(vm.name)” before resetting it.")
            }
        }

        try reservations.requireAccess(to: vm)
        guard vm.baseImageReference != nil else { throw BaseImageError.notLinked(vm.name) }
        let store = baseImageStore

        func reset() async throws {
            // A copy can claim the bundle while reset is queued and then wait for this same lease.
            // Recheck without suspending before marking the bundle as busy.
            let expected = try reservations.activeClaim(for: vm)
            try checkForDuplication()
            duplicatingMachineIdentifiers.insert(vm.id)
            defer { duplicatingMachineIdentifiers.remove(vm.id) }

            guard !isExecuting(vm) else {
                throw Failure("Shut down “\(vm.name)” before resetting it to its base image.")
            }

            try await performOffMainActor {
                try LinkedVMResetter(baseImages: store).reset(vm, expected: expected)
            }
        }

        if let controller = activeController(for: vm.id) {
            try checkForDuplication()
            try await controller.performExclusively { try await reset() }
            controller.reloadSavedSession()
        } else {
            try await reset()
        }

        reload(animated: false)
    }

    /// Moves a base image to the trash, which is only possible when no virtual machine in the library was created from it.
    func moveToTrash(_ baseImage: VBBaseImage) async throws {
        let lock = try ReservationLock(baseImage.bundleURL)
        defer { withExtendedLifetime(lock) {} }
        let dependents = virtualMachines(linkedTo: baseImage)

        guard dependents.isEmpty else {
            throw BaseImageError.inUse(name: baseImage.name, virtualMachines: dependents.map(\.name))
        }

        try await NSWorkspace.shared.recycle([baseImage.bundleURL])

        reloadBaseImages()
    }

    /// Makes sure that a base image can be created with the given name.
    @discardableResult
    func urlForNewBaseImage(named name: String) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)

        guard name.count >= 3 else {
            throw Failure("Name must be at least 3 characters long.")
        }
        guard !name.contains("/"), !name.hasPrefix(".") else {
            throw Failure("Names can’t contain a slash or start with a period.")
        }

        let url = baseImageStore.bundleURL(forBaseImageNamed: name)

        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw BaseImageError.nameInUse(name)
        }

        return url
    }

    /// Makes sure that a virtual machine can be created in the library with the given name.
    @discardableResult
    func urlForNewVirtualMachine(named name: String) throws -> URL {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)

        guard name.count >= 3 else {
            throw Failure("Name must be at least 3 characters long.")
        }
        guard !name.contains("/"), !name.hasPrefix(".") else {
            throw Failure("Names can’t contain a slash or start with a period.")
        }

        let url = libraryURL
            .appendingPathComponent(name)
            .appendingPathExtension(VBVirtualMachine.bundleExtension)

        guard !FileManager.default.fileExists(atPath: url.path) else {
            throw VBVirtualMachine.BundleAlreadyExistsError()
        }

        return url
    }
}

public extension VBVirtualMachine {
    /// The base image that the virtual machine was created from, if it was created from one.
    var baseImageReference: VBBaseImageReference? {
        (try? bootDevice)?.linkedImage?.base
    }
}
