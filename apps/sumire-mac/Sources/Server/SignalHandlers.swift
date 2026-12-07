import Darwin
import Dispatch

/// Leave POSIX signal context before invoking AppKit or touching the worker.
@MainActor
final class SignalHandlers {
    static let shared = SignalHandlers()
    private var sources: [any DispatchSourceSignal] = []

    private init() {}

    func install(onShutdown: @escaping @MainActor () -> Void) {
        guard sources.isEmpty else { return }
        sources = [SIGTERM, SIGINT].map { number in
            // An ignored disposition would survive exec and prevent the
            // Python child from receiving the supervisor's graceful SIGTERM.
            signal(number) { _ in }
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler {
                MainActor.assumeIsolated { onShutdown() }
            }
            source.resume()
            return source
        }
    }
}
