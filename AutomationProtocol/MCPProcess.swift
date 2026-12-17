import Darwin
import Foundation

/// An audit token changes on exec as well as PID reuse. Never accept a PID as proof of identity.
enum MCPProcess {
    static func token(for pid: pid_t) -> Data? {
        guard pid > 1 else { return nil }
        var port: mach_port_t = 0
        guard task_name_for_pid(mach_task_self_, pid, &port) == KERN_SUCCESS else { return nil }
        defer { mach_port_deallocate(mach_task_self_, port) }
        var token = audit_token_t()
        let length = mach_msg_type_number_t(MemoryLayout<audit_token_t>.size / MemoryLayout<integer_t>.size)
        var count = length
        let result = withUnsafeMutableBytes(of: &token) {
            task_info(port, task_flavor_t(TASK_AUDIT_TOKEN), $0.bindMemory(to: integer_t.self).baseAddress, &count)
        }
        guard result == KERN_SUCCESS, count == length, audit_token_to_euid(token) == geteuid() else { return nil }
        return withUnsafeBytes(of: token) { Data($0) }
    }
}
