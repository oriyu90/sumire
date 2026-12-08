import AppKit
import Darwin

@main
@MainActor
enum SumireEntryPoint {
    static func main() {
        do {
            if let request = try UpdateInstaller.workerRequest(from: CommandLine.arguments) {
                exit(UpdateInstaller.runWorker(request))
            }
        } catch {
            NSLog("sumire: invalid updater worker invocation: %@", error.localizedDescription)
            exit(EXIT_FAILURE)
        }

        let application = NSApplication.shared
        let delegate = AppDelegate()
        application.delegate = delegate
        application.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { application.run() }
    }
}
