#if DEBUG
import AppKit
import Darwin

@MainActor
struct RuntimeDiagnostics {
    private let snapshotURL: URL

    static func make() -> Self? {
        guard SumirePaths.isolatedDebugRoot != nil else { return nil }
        let state = SumirePaths.stateDir
        let directory = state.appendingPathComponent("DevelopmentDiagnostics", isDirectory: true)
        let fm = FileManager.default
        if let attributes = try? fm.attributesOfItem(atPath: state.path),
           attributes[.type] as? FileAttributeType != .typeDirectory { return nil }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let attrs = try fm.attributesOfItem(atPath: directory.path)
            guard attrs[.type] as? FileAttributeType == .typeDirectory,
                  (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == geteuid(),
                  (attrs[.posixPermissions] as? NSNumber)?.intValue == 0o700 else { return nil }
            return Self(snapshotURL: directory.appendingPathComponent("runtime.json"))
        } catch {
            NSLog("sumire: could not initialize isolated runtime diagnostics")
            return nil
        }
    }

    func publish(server: ServerProcess?, policy: NSApplication.ActivationPolicy) {
        let phase: String
        switch server?.state {
        case nil: phase = "unavailable"
        case .stopped: phase = "stopped"
        case .starting: phase = server?.isRecovering == true ? "recovering" : "starting"
        case .running: phase = "running"
        case .stopping: phase = "stopping"
        case .failed: phase = "failed"
        case .unresponsive: phase = "unresponsive"
        case .blocked: phase = "blocked"
        }
        let dockPolicy: String
        switch policy {
        case .regular: dockPolicy = "regular"
        case .accessory: dockPolicy = "accessory"
        case .prohibited: dockPolicy = "prohibited"
        @unknown default: dockPolicy = "unknown"
        }
        let snapshot = Snapshot(appPID: getpid(), dockPolicy: dockPolicy,
                                phase: phase, workerPID: server?.pid, lastUnexpectedExit: server?.lastUnexpectedExit,
                                lastUnexpectedExitWasSignal: server?.lastUnexpectedExitWasSignal)
        do {
            try JSONEncoder().encode(snapshot).write(to: snapshotURL, options: [.atomic])
        } catch {
            NSLog("sumire: could not write isolated runtime diagnostics")
        }
    }

    private struct Snapshot: Encodable {
        let schema = 1
        let appPID: Int32
        let dockPolicy: String
        let phase: String
        let workerPID: Int32?
        let lastUnexpectedExit: Int32?
        let lastUnexpectedExitWasSignal: Bool?
    }
}
#endif
