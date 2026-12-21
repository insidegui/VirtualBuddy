import Foundation
import Testing
@testable import VirtualCore

struct MCPStdioTests {
    /// Launch the packaged entry point exactly as a client would. Discovery and
    /// argument validation must work without a real permission or a running VM.
    @Test(arguments: [false, true])
    func packagedServerAdvertisesOnlyTheSupportedTools(pinned: Bool) async throws {
        guard #available(macOS 15, *) else { return }
        let process = Process()
        process.executableURL = CommandLineToolInstaller.bundledToolURL
        process.arguments = ["mcp", "--no-launch"] + (pinned ? ["--vm", UUID().uuidString] : [])
        let input = Pipe()
        let output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        try process.run()
        let deadline = Task {
            do {
                try await Task.sleep(for: .seconds(15))
                if process.isRunning { process.terminate() }
            } catch {}
        }
        defer {
            deadline.cancel()
            if process.isRunning { process.terminate() }
        }

        func send(_ json: String) throws {
            try input.fileHandleForWriting.write(contentsOf: Data((json + "\n").utf8))
        }
        var lines = output.fileHandleForReading.bytes.lines.makeAsyncIterator()
        func result(_ line: String?) throws -> [String: Any] {
            let data = Data(try #require(line).utf8)
            let response = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            return try #require(response["result"] as? [String: Any])
        }

        try send(#"{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1"},"capabilities":{}}}"#)
        let handshake = try result(await lines.next())
        #expect(handshake["protocolVersion"] as? String == "2025-11-25")
        try send(#"{"jsonrpc":"2.0","method":"notifications/initialized"}"#)
        try send(#"{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}"#)
        let list = try result(await lines.next())
        let tools = try #require(list["tools"] as? [[String: Any]])
        let names = Set(tools.compactMap { $0["name"] as? String })
        #expect(names == ["list_vms", "vm_status", "start_vm", "shutdown_vm", "pause_vm", "resume_vm",
                          "get_display", "set_display", "resize_window",
                          "xcode_debug_status", "ensure_xcode_debug_scheme", "wait_for_debug_run", "get_workflow",
                          "screenshot", "wait_for_screen", "observe_screen", "record_screen", "key", "type_text", "move", "click", "drag", "scroll"])
        for tool in tools {
            let schema = try #require(tool["inputSchema"] as? [String: Any])
            let required = try #require(schema["required"] as? [String])
            let name = try #require(tool["name"] as? String)
            #expect(required.contains("vm") == (!pinned && !["list_vms", "get_workflow"].contains(name)))
            #expect(required.contains("geometry") == ["move", "click", "drag"].contains(name))
            let properties = try #require(schema["properties"] as? [String: [String: Any]])
            if name == "get_display" {
                #expect(properties.keys.allSatisfy { $0 == "vm" })
                let annotations = try #require(tool["annotations"] as? [String: Any])
                #expect(annotations["readOnlyHint"] as? Bool == true)
            }
            if name == "set_display" {
                #expect(required.allSatisfy { $0 == "vm" })
                for (field, range) in [("width", VBDisplayDevice.displayWidthRange), ("height", VBDisplayDevice.displayHeightRange),
                                       ("ppi", VBDisplayDevice.displayPPIRange)] {
                    #expect(properties[field]?["minimum"] as? Int == range.lowerBound)
                    #expect(properties[field]?["maximum"] as? Int == range.upperBound)
                }
                #expect(properties["auto_resize"]?["type"] as? String == "boolean")
            }
            if name == "resize_window" {
                #expect(properties["width"]?["minimum"] as? Int == 1)
                #expect(properties["height"]?["minimum"] as? Int == 1)
                #expect(properties["preset"]?["enum"] as? [String] == ["match-display", "point-accurate", "fit-screen"])
            }
            if name == "xcode_debug_status" || name == "ensure_xcode_debug_scheme" {
                #expect(required.contains("workspace") && required.contains("scheme"))
            }
            if name == "wait_for_debug_run" {
                #expect(required.contains("bindingID") && required.contains("nextRunID"))
                #expect(!required.contains("timeout"))
            }
            if ["move", "click", "drag", "scroll", "type_text", "key"].contains(name) {
                #expect(properties["observe"]?["required"] as? [String] == ["until"])
                #expect(!required.contains("observe"))
                let feedback = try #require(properties["observe"]?["properties"] as? [String: [String: Any]])
                #expect(feedback["timeout"]?["default"] as? Int == 5)
                #expect(feedback["timeout"]?["maximum"] as? Int == 90)
                #expect(feedback["frames"]?["maximum"] as? Int == 8)
            }
            if ["record_screen", "observe_screen"].contains(name) {
                #expect(properties["duration"]?["maximum"] as? Int == (name == "record_screen" ? 10 : 5))
                #expect(properties["duration"]?["default"] as? Int == (name == "record_screen" ? 3 : 2))
                #expect(properties["fps"]?["default"] as? Int == (name == "record_screen" ? 10 : 3))
                #expect((properties["recent"] != nil) == (name == "observe_screen"))
            }
            if name == "start_vm" {
                #expect(properties["minimized"]?["type"] as? String == "boolean")
                #expect(properties["minimized"]?["default"] as? Bool == false)
                #expect(!required.contains("minimized"))
            }
            if name == "wait_for_screen" || name == "start_vm" {
                #expect(properties["timeout"]?["default"] as? Int == 60)
                #expect(properties[name == "wait_for_screen" ? "condition" : "wait_for"]?["default"] as? String == "interactive")
                #expect(!required.contains("timeout"))
                #expect(!required.contains("since"))
            }
        }
        try send(#"{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"click","arguments":{"x":0,"y":0,"force":true}}}"#)
        let error = try result(await lines.next())
        #expect(error["isError"] as? Bool == true)

        try send(#"{"jsonrpc":"2.0","id":40,"method":"tools/call","params":{"name":"get_workflow","arguments":{"name":"virtualbuddy-xcode-debugging"}}}"#)
        let guide = try result(await lines.next())
        let blocks = try #require(guide["content"] as? [[String: Any]])
        #expect((blocks.first?["text"] as? String)?.contains("attachDebugger=true") == true)
        try send(#"{"jsonrpc":"2.0","id":41,"method":"resources/list","params":{}}"#)
        let resources = try result(await lines.next())
        let entries = try #require(resources["resources"] as? [[String: Any]])
        #expect(entries.count == 3)
        #expect(entries.allSatisfy { ($0["uri"] as? String)?.hasSuffix("/SKILL.md") == true })

        try send(#"{"jsonrpc":"2.0","id":42,"method":"skills/list","params":{}}"#)
        let catalog = try result(await lines.next())
        let skills = try #require(catalog["skills"] as? [[String: Any]])
        #expect(skills.count == 3)
        try send(#"{"jsonrpc":"2.0","id":43,"method":"resources/read","params":{"uri":"skill://virtualbuddy-xcode-debugging/references/troubleshooting.md"}}"#)
        let reference = try result(await lines.next())
        let contents = try #require(reference["contents"] as? [[String: Any]])
        #expect((contents.first?["text"] as? String)?.contains("preparingSymbols") == true)

        let invalid: [(String, String)] = [
            ("xcode_debug_status", #""workspace":"relative.xcodeproj","scheme":"App""#),
            ("ensure_xcode_debug_scheme", #""workspace":"/folder/../App.xcodeproj","scheme":"App""#),
            ("wait_for_debug_run", #""bindingID":"bad","nextRunID":"bad""#),
            ("observe_screen", #""duration":5,"fps":3"#),
            ("observe_screen", #""duration":0"#),
            ("record_screen", #""duration":11"#),
            ("record_screen", #""fps":0"#),
            ("set_display", #""width":1920"#),
            ("set_display", #""height":1080"#),
            ("set_display", #""width":799,"height":600"#),
            ("set_display", #""width":1920,"height":3385"#),
            ("set_display", #""ppi":219"#),
            ("set_display", #""auto_resize":"off""#),
            ("resize_window", #""width":640"#),
            ("resize_window", #""width":0,"height":480"#),
            ("resize_window", #""preset":"invalid""#),
            ("resize_window", #""preset":"match-display","width":640,"height":480"#),
            ("key", #""chord":"return","observe":{"until":"stable_after_change","frames":9}"#),
            ("key", #""chord":"return","observe":{"until":"changed","extra":true}"#),
            ("key", #""chord":"return","observe":{"until":"changed","timeout":0}"#),
            ("start_vm", #""wait_for":"invalid""#),
            ("start_vm", #""timeout":0"#),
            ("start_vm", #""minimized":"yes""#),
            ("wait_for_screen", #""condition":"changed""#),
            ("wait_for_screen", #""timeout":91"#),
            ("wait_for_screen", #""condition":"stable","since":"\#(UUID().uuidString)""#)
        ]
        for (index, call) in invalid.enumerated() {
            let vm = pinned ? "" : #""vm":"\#(UUID().uuidString)","#
            try send(#"{"jsonrpc":"2.0","id":\#(index + 4),"method":"tools/call","params":{"name":"\#(call.0)","arguments":{\#(vm)\#(call.1)}}}"#)
            let response = try result(await lines.next())
            #expect(response["isError"] as? Bool == true)
            let content = try #require(response["content"] as? [[String: Any]])
            #expect((content.first?["text"] as? String)?.contains("Invalid arguments") == true)
        }

        try input.fileHandleForWriting.close()
        let end = try await lines.next()
        #expect(end == nil)
        process.waitUntilExit()
        #expect(process.terminationStatus == 0)
    }
}
