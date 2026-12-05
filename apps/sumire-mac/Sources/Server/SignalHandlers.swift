// SignalHandlers — install POSIX signal handlers for clean shutdown.

import Foundation
import Darwin

final class SignalHandlers {
    static let shared = SignalHandlers()

    private var handlersInstalled = false
    private var reapHandler: (() -> Void)?

    private init() {}

    func install(reapHandler: @escaping () -> Void) {
        guard !handlersInstalled else { return }
        self.reapHandler = reapHandler

        // SIGTERM, SIGINT: graceful shutdown
        signal(SIGTERM) { _ in
            SignalHandlers.shared.handleShutdownSignal()
        }
        signal(SIGINT) { _ in
            SignalHandlers.shared.handleShutdownSignal()
        }

        // SIGHUP: could trigger config reload (not implemented)
        signal(SIGHUP) { _ in
            NSLog("sumire: received SIGHUP (config reload not implemented)")
        }

        handlersInstalled = true
    }

    private func handleShutdownSignal() {
        NSLog("sumire: received shutdown signal, reaping child...")
        reapHandler?()
        // Exit after reaping; the main run loop will terminate
        exit(0)
    }
}
