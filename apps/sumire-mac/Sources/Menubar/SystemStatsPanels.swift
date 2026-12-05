// SystemStatsPanels — SwiftUI panels for CPU/GPU/Memory in menubar submenu.

import SwiftUI

struct SystemStatsSnapshot {
    var cpuUsage: Double = 0
    var gpuUsage: Double = 0
    var memoryUsage: Double = 0
    var memoryPressure: Int = 0
}

struct CPUStatsPanel: View {
    let snapshot: SystemStatsSnapshot
    let refreshInterval: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("CPU").font(.headline)
                Spacer()
                Text("\(Int(snapshot.cpuUsage))%").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            ProgressView(value: snapshot.cpuUsage / 100)
                .frame(height: 6)
            Text("Updated every \(Int(refreshInterval))s").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(width: 220)
    }
}

struct GPUStatsPanel: View {
    let snapshot: SystemStatsSnapshot
    let refreshInterval: TimeInterval

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("GPU").font(.headline)
                Spacer()
                Text("\(Int(snapshot.gpuUsage))%").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            ProgressView(value: snapshot.gpuUsage / 100)
                .frame(height: 6)
            Text("Updated every \(Int(refreshInterval))s").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(width: 220)
    }
}

struct MemoryStatsPanel: View {
    let snapshot: SystemStatsSnapshot

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Memory").font(.headline)
                Spacer()
                Text("\(Int(snapshot.memoryUsage))%").font(.system(.body, design: .monospaced)).foregroundStyle(.secondary)
            }
            ProgressView(value: snapshot.memoryUsage / 100)
                .frame(height: 6)
            Text("Pressure: \(memoryPressureLabel)").font(.caption).foregroundStyle(.tertiary)
        }
        .padding(12)
        .frame(width: 220)
    }

    var memoryPressureLabel: String {
        switch snapshot.memoryPressure {
        case 0: return "Normal"
        case 1: return "Warning"
        case 2: return "Critical"
        default: return "Unknown"
        }
    }
}
