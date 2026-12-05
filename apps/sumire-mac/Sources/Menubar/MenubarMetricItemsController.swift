// MenubarMetricItemsController — manages the LIV/AVG/ALL status items in the menubar.

import AppKit
import SwiftUI

final class MenubarMetricItemsController {
    private let store: MenubarMetricsStore
    private let openAppearanceSettings: () -> Void
    private let openDashboard: () -> Void

    var willShowPopover: (() -> Void)?

    private var liveItem: NSMenuItem?
    private var avgItem: NSMenuItem?
    private var allItem: NSMenuItem?
    private var livePopover: NSPopover?
    private var avgPopover: NSPopover?
    private var allPopover: NSPopover?

    init(
        store: MenubarMetricsStore,
        openAppearanceSettings: @escaping () -> Void,
        openDashboard: @escaping () -> Void
    ) {
        self.store = store
        self.openAppearanceSettings = openAppearanceSettings
        self.openDashboard = openDashboard
    }

    func sync() {
        // Update status item titles
        if let live = store.liveRates, store.serverRunning {
            liveItem?.title = "LIV \(Int(live.tokensPerSecond)) tok/s"
        } else {
            liveItem?.title = "LIV –"
        }

        if let avg = store.averageRates {
            avgItem?.title = "AVG \(Int(avg.avgTokensPerSecond)) tok/s"
        } else {
            avgItem?.title = "AVG –"
        }

        if let all = store.alltimeRates {
            allItem?.title = "ALL \(Int(all.avgTokensPerSecond)) tok/s"
        } else {
            allItem?.title = "ALL –"
        }
    }

    func rebuild() {
        // Rebuild popovers if needed
    }

    func closeAllPopovers() {
        livePopover?.close()
        avgPopover?.close()
        allPopover?.close()
    }
}
