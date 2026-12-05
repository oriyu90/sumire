// SystemStatsSampler — samples CPU, GPU, and memory stats for menubar display.

import Foundation
import Darwin

struct SystemStatsSampler {
    private var lastCPUInfo: host_cpu_load_info?
    private var lastGPUSample: Date?

    struct Snapshot: Sendable {
        var cpuUsage: Double = 0
        var gpuUsage: Double = 0
        var memoryUsage: Double = 0
        var memoryPressure: Int = 0
    }

    mutating func sample() -> Snapshot {
        var snapshot = Snapshot()

        // CPU
        snapshot.cpuUsage = sampleCPU()

        // GPU (approximate via IOKit - simplified)
        snapshot.gpuUsage = sampleGPU()

        // Memory
        snapshot.memoryUsage = sampleMemory()
        snapshot.memoryPressure = sampleMemoryPressure()

        return snapshot
    }

    private mutating func sampleCPU() -> Double {
        var cpuInfo = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &cpuInfo) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else { return 0 }

        let user = Double(cpuInfo.cpu_ticks.0)
        let system = Double(cpuInfo.cpu_ticks.1)
        let idle = Double(cpuInfo.cpu_ticks.2)
        let nice = Double(cpuInfo.cpu_ticks.3)

        let total = user + system + idle + nice
        let used = user + system + nice

        if let last = lastCPUInfo {
            let lastUser = Double(last.cpu_ticks.0)
            let lastSystem = Double(last.cpu_ticks.1)
            let lastIdle = Double(last.cpu_ticks.2)
            let lastNice = Double(last.cpu_ticks.3)

            let lastTotal = lastUser + lastSystem + lastIdle + lastNice
            let lastUsed = lastUser + lastSystem + lastNice

            let deltaTotal = total - lastTotal
            let deltaUsed = used - lastUsed

            if deltaTotal > 0 {
                lastCPUInfo = cpuInfo
                return min(100, max(0, (deltaUsed / deltaTotal) * 100))
            }
        }

        lastCPUInfo = cpuInfo
        return 0
    }

    private func sampleGPU() -> Double {
        // Simplified: return 0 for now. Real implementation would use IOKit
        // to query AGX GPU utilization via IOReport or Metal performance counters.
        return 0
    }

    private func sampleMemory() -> Double {
        var vmStat = vm_statistics64_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64_data_t>.size / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &vmStat) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }

        guard result == KERN_SUCCESS else { return 0 }

        let pageSize = vm_kernel_page_size
        let freePages = Double(vmStat.free_count)
        let activePages = Double(vmStat.active_count)
        let inactivePages = Double(vmStat.inactive_count)
        let wirePages = Double(vmStat.wire_count)
        let compressedPages = Double(vmStat.compressor_page_count)

        let totalPages = freePages + activePages + inactivePages + wirePages + compressedPages
        let usedPages = activePages + wirePages + compressedPages

        guard totalPages > 0 else { return 0 }
        return (usedPages / totalPages) * 100
    }

    private func sampleMemoryPressure() -> Int {
        // Return 0=normal, 1=warning, 2=critical
        // Could use memorystatus_get_pressure() or similar
        return 0
    }
}
