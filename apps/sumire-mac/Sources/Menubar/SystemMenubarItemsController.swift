// SystemMenubarItemsController — manages CPU/GPU/MEM status items in the menubar.

import AppKit
import SwiftUI

final class SystemMenubarItemsController {
    private var cpuItem: NSMenuItem?
    private var gpuItem: NSMenuItem?
    private var memItem: NSMenuItem?
    private var cpuPopover: NSPopover?
    private var gpuPopover: NSPopover?
    private var memPopover: NSPopover?

    var willShowPopover: (() -> Void)?

    func apply(_ snapshot: SystemStatsSampler.Snapshot) {
        // Update status item titles
        cpuItem?.title = "CPU \(Int(snapshot.cpuUsage))%"
        gpuItem?.title = "GPU \(Int(snapshot.gpuUsage))%"
        memItem?.title = "MEM \(Int(snapshot.memoryUsage))%"
    }

    func sync() {
        // No-op for now
    }

    func rebuild() {
        // Rebuild popovers if needed
    }

    func closeAllPopovers() {
        cpuPopover?.close()
        gpuPopover?.close()
        memPopover?.close()
    }
}
