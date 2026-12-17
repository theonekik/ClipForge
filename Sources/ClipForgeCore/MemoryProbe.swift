import Darwin
import Foundation

/// Memory measurements for the Phase 0 budgets.
public enum MemoryProbe {
    /// This process's physical footprint (what Activity Monitor shows as Memory), in MB.
    public static func footprintMB() -> Double {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return kr == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : -1
    }

    /// PIDs of WebKit helper processes currently running.
    public static func webKitPIDs() -> Set<Int32> {
        Set(processes().filter { $0.name.contains("com.apple.WebKit") }.map(\.pid))
    }

    /// Resident memory in MB of the given processes (from `ps`).
    public static func residentMB(of pids: Set<Int32>) -> Double {
        processes().filter { pids.contains($0.pid) }.reduce(0) { $0 + $1.rssMB }
    }

    private static func processes() -> [(pid: Int32, rssMB: Double, name: String)] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axo", "pid=,rss=,comm="]
        let pipe = Pipe()
        p.standardOutput = pipe
        guard (try? p.run()) != nil else { return [] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let parts = line.split(separator: " ", maxSplits: 2, omittingEmptySubsequences: true)
            guard parts.count == 3, let pid = Int32(parts[0]), let rss = Double(parts[1]) else { return nil }
            return (pid, rss / 1024, String(parts[2]))
        }
    }
}
