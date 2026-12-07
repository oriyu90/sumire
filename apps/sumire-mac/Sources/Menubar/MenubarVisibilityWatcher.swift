import AppKit

/// Poll the current item, not the item that happened to exist at launch.
@MainActor
final class MenubarVisibilityWatcher {
    private let check: () -> Void
    private var timer: Timer?

    init(check: @escaping () -> Void) { self.check = check }

    func start() {
        timer?.invalidate()
        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer.fireDate = Date().addingTimeInterval(3)
        RunLoop.main.add(timer, forMode: .default)
        self.timer = timer
    }

    deinit { timer?.invalidate() }
}
