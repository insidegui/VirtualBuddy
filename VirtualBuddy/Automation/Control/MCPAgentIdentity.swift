import Darwin
import Foundation
import Security
import VirtualCore

/// The host authenticates the helper on the socket. The helper captures its parent at launch.
/// Both images must still be running in that relationship when we authorize a request.
struct MCPAgentConnection: Hashable, Sendable {
    let helper: Data
    let parent: Data
    let helperPID: pid_t
    let parentPID: pid_t

    init?(peer: audit_token_t, parent: Data?) {
        guard let parent, parent.count == MemoryLayout<audit_token_t>.size else { return nil }
        self.helper = withUnsafeBytes(of: peer) { Data($0) }
        self.parent = parent
        helperPID = audit_token_to_pid(peer)
        parentPID = parent.withUnsafeBytes { audit_token_to_pid($0.loadUnaligned(as: audit_token_t.self)) }
    }

    var isCurrent: Bool {
        var info = proc_bsdinfo()
        let length = Int32(MemoryLayout.size(ofValue: info))
        return proc_pidinfo(helperPID, PROC_PIDTBSDINFO, 0, &info, length) == length
            && info.pbi_ppid == parentPID
            && MCPProcess.token(for: parentPID) == parent
            && MCPProcess.token(for: helperPID) == helper
    }

    @concurrent func identify() async -> MCPAgent? {
        guard isCurrent else { return nil }
        var path = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let count = UInt32(path.count)
        guard proc_pidpath(parentPID, &path, count) > 0 else { return nil }
        let url = URL(fileURLWithFileSystemRepresentation: path, isDirectory: false, relativeTo: nil)
        let agent = MCPAgentIdentity.identify(token: parent, executable: url)
        return isCurrent ? agent : nil
    }
}

enum MCPAgentIdentity {
    /// A trusted interpreter would give every script running in that interpreter the same permission.
    static func isSharedRuntime(_ name: String) -> Bool {
        let names = ["node", "nodejs", "deno", "bun", "python", "pythonw", "pypy", "ruby", "perl", "java", "javaw",
                     "php", "lua", "tclsh", "swift", "swift-frontend", "osascript", "bash", "dash", "sh", "zsh",
                     "fish", "ksh", "csh", "tcsh", "pwsh", "dotnet", "mono", "electron", "npx", "npm", "uv", "uvx"]
        let parts = name.lowercased().split { ".-_ ".contains($0) }
        return parts.contains { part in
            let stem = part.prefix { !$0.isNumber }
            return names.contains(String(stem))
        }
    }

    /// Build our own restrictive requirement. A client's own designated requirement may be too broad.
    static func requirement(for signature: MCPAgent.Signature) -> SecRequirement? {
        guard signature.team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil,
              signature.identifier.range(of: "^[a-zA-Z0-9._-]{1,255}$", options: .regularExpression) != nil else { return nil }
        var rule = "anchor apple generic and identifier \"\(signature.identifier)\""
        switch signature.distribution {
        case .developerID:
            rule += " and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
            rule += " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
            rule += " and certificate leaf[subject.OU] = \"\(signature.team)\""
        case .appStore:
            // Store binaries are signed by Apple. Check the signed team identifier separately.
            rule += " and certificate leaf[field.1.2.840.113635.100.6.1.9] exists"
        }
        var result: SecRequirement?
        guard SecRequirementCreateWithString(rule as CFString, [], &result) == errSecSuccess else { return nil }
        return result
    }

    static func identify(token: Data, executable: URL) -> MCPAgent {
        let fallback = MCPAgent(executable: executable, isSharedRuntime: isSharedRuntime(executable.lastPathComponent))
        var code: SecCode?
        var disk: SecStaticCode?
        var info: CFDictionary?
        let attrs = [kSecGuestAttributeAudit: token] as CFDictionary
        guard SecCodeCopyGuestWithAttributes(nil, attrs, [], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &disk) == errSecSuccess, let disk,
              SecCodeCopySigningInformation(disk, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let data = info as? [String: Any],
              let team = data[kSecCodeInfoTeamIdentifier as String] as? String,
              let identifier = data[kSecCodeInfoIdentifier as String] as? String else { return fallback }

        for distribution in [MCPAgent.Signature.Distribution.developerID, .appStore] {
            let signature = MCPAgent.Signature(team: team, identifier: identifier, distribution: distribution)
            guard let rule = requirement(for: signature), SecCodeCheckValidity(code, [], rule) == errSecSuccess else { continue }
            let certificates = data[kSecCodeInfoCertificates as String] as? [SecCertificate]
            let publisher = certificates?.first.flatMap { SecCertificateCopySubjectSummary($0) as String? }
            return MCPAgent(executable: executable, developer: publisher, signature: signature,
                            isSharedRuntime: fallback.isSharedRuntime || isSharedRuntime(identifier))
        }
        return fallback
    }
}
