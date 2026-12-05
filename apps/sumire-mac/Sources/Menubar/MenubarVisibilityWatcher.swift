// MenubarVisibilityWatcher — monitors the status item visibility and recreates if lost.

import AppKit

final class MenubarVisibilityWatcher {
    private let initialItem: NSStatusItem
    private let recreate: () -> NSStatusItem
    private var checkTimer: Timer?

    init(initial: NSStatusItem, recreate: @escaping () -> NSStatusItem) {
        self.initialItem = initial
        self.recreate = recreate
    }

    func scheduleInitialCheck(after delay: TimeInterval) {
        checkTimer?.invalidate()
        checkTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.checkVisibility()
        }
    }

    private func checkVisibility() {
        guard initialItem.isVisible else {
            NSLog("sumire: status item not visible after launch, attempting recovery")
            _ = recreate()
            return
        }
        // Schedule periodic checks
        checkTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.checkVisibility()
        }
    }

    deinit {
        checkTimer?.invalidate()
    }
}
