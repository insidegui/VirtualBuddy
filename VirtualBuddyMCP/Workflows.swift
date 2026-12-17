import Foundation
import MCP

enum Workflows {
    static func register(on server: Server) async throws {
        let names = ["virtualbuddy-xcode-debugging", "virtualbuddy-interaction", "virtualbuddy-compatibility-testing"]
        guard let executable = Bundle.main.executableURL else { throw AutomationFailure("Missing MCP executable.") }
        // The signed helper lives in Contents/Helpers alongside the app's Resources directory.
        let root = executable.resolvingSymlinksInPath().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Resources/Plugins/VirtualBuddy/skills")
        let packages = try names.map { try SkillPackage(path: $0, directory: root.appendingPathComponent($0)) }
        await server.serveSkills(packages)
        let schema: Value = [
            "type": "object", "additionalProperties": false, "required": ["name"],
            "properties": ["name": ["type": "string", "enum": try Value(encoding: names)]]
        ]
        let tool = Tool(name: "get_workflow",
                        description: "Read the VirtualBuddy workflow for Xcode debugging, guest interaction or compatibility testing.",
                        inputSchema: schema, annotations: [.readOnly])
        await server.addTool(tool) { arguments, _ in
            guard arguments.count == 1, case .string(let name) = arguments["name"],
                  let index = names.firstIndex(of: name) else { throw AutomationFailure("Choose a listed workflow.") }
            let files = packages[index].files
            let content = files.keys.sorted().compactMap { key in
                files[key].map { ContentBlock.text(String(decoding: $0, as: UTF8.self)) }
            }
            return .init(content: content)
        }
    }
}
