import Foundation

#if canImport(Darwin)
import Darwin
#endif

/// Memory of the running process, for the benchmark. On macOS it is the physical footprint (what Activity Monitor shows
/// as "Memory": resident and compressed pages the process owns) and its peak since the process started; elsewhere the
/// resident set and its high-water mark from `/proc`.
enum ProcessMemory {
    /// Bytes the process holds now.
    static func footprint() -> Int {
        #if canImport(Darwin)
        return vmInfo().map { Int(truncatingIfNeeded: $0.phys_footprint) } ?? 0
        #else
        return procStatus("VmRSS:")
        #endif
    }

    /// The most bytes the process has held at any moment since it started.
    static func peakFootprint() -> Int {
        #if canImport(Darwin)
        return vmInfo().map { Int(truncatingIfNeeded: $0.ledger_phys_footprint_peak) } ?? 0
        #else
        return procStatus("VmHWM:")
        #endif
    }

    static func megabytes(_ bytes: Int) -> Double { Double(bytes) / 1_048_576 }

    #if canImport(Darwin)
    private static func vmInfo() -> task_vm_info_data_t? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? info : nil
    }
    #else
    private static func procStatus(_ key: String) -> Int {
        guard let text = try? String(contentsOfFile: "/proc/self/status", encoding: .utf8) else { return 0 }
        for line in text.split(separator: "\n") where line.hasPrefix(key) {
            let kilobytes =
                line.dropFirst(key.count).split(whereSeparator: \.isWhitespace).first.flatMap { Int($0) } ?? 0
            return kilobytes * 1024
        }
        return 0
    }
    #endif
}
