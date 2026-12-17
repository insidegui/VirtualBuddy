import Foundation
import Testing
@testable import MacDebugHost

struct DebugAutomationTests {
    @MainActor @Test func runIdentitySurvivesFastExitAndNeverMatchesAnotherBinding() {
        let activity = DebugRunActivity()
        let binding = UUID()
        let pending = activity.nextRun(for: binding)
        #expect(activity.nextRun(for: binding) == pending)
        #expect(activity.begin(binding: binding) == pending)
        activity.update(pending, .checkingProvisioning)
        activity.update(pending, .failed)
        #expect(activity.run(pending, for: binding)?.failedDuring == .checkingProvisioning)
        #expect(activity.run(pending, for: UUID()) == nil)
        let next = activity.nextRun(for: binding)
        #expect(next != pending)
        #expect(activity.begin(binding: binding) == next)
        activity.update(next, .connected)
        activity.update(next, .ended)
        #expect(activity.run(next, for: binding)?.phase == .ended)
        #expect(activity.run(pending, for: binding)?.phase == .failed)
    }

    @Test func aPersonalSchemeIsScopedIdempotentAndSurvivesRename() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let project = root.appendingPathComponent("Sample.xcodeproj")
        try fm.createDirectory(at: project, withIntermediateDirectories: true)
        try #"{targets:[{id:"APP",name:"Sample","product-type":"application"}]}"#
            .write(to: project.appendingPathComponent("project.xcproj"), atomically: true, encoding: .utf8)
        let folder = try DebugProjectFolder(root)
        let bindings = MemoryBindingStore()
        let config = DebugHostConfiguration(applicationURL: root, helperURL: root.appendingPathComponent("helper"),
                                            runtimeDirectory: root, linksDirectory: root.appendingPathComponent("links"))
        let destination = UUID()
        func setup(_ id: UUID, create: Bool = true) async throws -> DebugScheme.Setup {
            let inspection = try await DebugScheme.inspect(in: project, scheme: "Sample", destination: id, named: "macOS 27", folder: folder,
                                  configuration: config, bindings: bindings)
            return create ? try inspection.ensure() : inspection.status
        }
        #expect(try await setup(destination, create: false).state == .notConfigured)
        let original = try await setup(destination)
        #expect(original.created)
        let approved = try #require(original.binding)
        #expect(bindings.binding(for: approved)?.automatedSource == "Sample")
        #expect(try await setup(destination).binding == approved)
        let other = UUID()
        #expect(try await setup(other, create: false).state == .needsRepair)
        let replacement = try await setup(other)
        #expect(replacement.file != original.file)
        #expect(replacement.binding != approved)
        let file = try #require(original.file)
        let renamed = file.deletingLastPathComponent().appendingPathComponent("Renamed.xcscheme")
        try fm.moveItem(at: file, to: renamed)
        let result = try await setup(destination)
        #expect(!result.created && result.binding == approved && result.file?.path == renamed.path)
        try fm.removeItem(at: project.appendingPathComponent("xcuserdata"))
        try fm.createSymbolicLink(at: project.appendingPathComponent("xcuserdata"), withDestinationURL: root)
        await #expect(throws: (any Error).self) { try await setup(destination) }
    }

    @Test func rejectsOutsideWorkspaceReferencesAndReplacedFolders() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let approved = root.appendingPathComponent("Projects")
        let workspace = approved.appendingPathComponent("Sample.xcworkspace")
        try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
        let folder = try DebugProjectFolder(approved)
        try #"<Workspace><FileRef location="group:../Sibling/App.xcodeproj"/></Workspace>"#
            .write(to: workspace.appendingPathComponent("contents.xcworkspacedata"), atomically: true, encoding: .utf8)
        #expect(throws: (any Error).self) { try DebugScheme.choices(in: workspace, folder: folder) }
        try FileManager.default.moveItem(at: approved, to: root.appendingPathComponent("Old"))
        try FileManager.default.createDirectory(at: approved, withIntermediateDirectories: true)
        #expect(!folder.contains(workspace))
    }
}
