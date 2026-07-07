import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(os)
import os
#endif

/// Best-effort physical memory readings, used for the model-load preflight guard.
public enum SystemMemory {
    public static var physicalBytes: UInt64 { ProcessInfo.processInfo.physicalMemory }

    /// Approximate memory this process may still allocate before the OS kills it.
    /// On iOS this is the *jetsam headroom* (`os_proc_available_memory`) — the
    /// authoritative number for "can a model of size X fit?". On macOS it falls
    /// back to reclaimable host memory (free + inactive + purgeable pages).
    public static func availableBytes() -> UInt64 {
        #if os(iOS)
        let headroom = os_proc_available_memory()
        return headroom > 0 ? UInt64(headroom) : 0
        #elseif canImport(Darwin)
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(
            MemoryLayout<vm_statistics64_data_t>.stride / MemoryLayout<integer_t>.stride)
        let host = mach_host_self()
        defer { mach_port_deallocate(mach_task_self_, host) }
        let result = withUnsafeMutablePointer(to: &stats) { pointer -> kern_return_t in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPointer in
                host_statistics64(host, HOST_VM_INFO64, intPointer, &count)
            }
        }
        guard result == KERN_SUCCESS else { return 0 }
        let pageSize = UInt64(sysconf(Int32(_SC_PAGESIZE)))
        let reclaimablePages = UInt64(stats.free_count)
            + UInt64(stats.inactive_count)
            + UInt64(stats.purgeable_count)
        return reclaimablePages * pageSize
        #else
        return 0
        #endif
    }
}
