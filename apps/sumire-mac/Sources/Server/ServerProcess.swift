// ServerProcess — lifecycle owner for the `sumire` Python worker child process.
//
// State machine:
//   stopped ─start()→ starting ─IPC handshake→ running ─health fail×3→ unresponsive
//                       │                       │ ↑                       │
//                       │                       │ └─health or status OK──┘
//                       │                       │
//                       │                       └─process exit → auto-restart
//                       └─process exit during startup → auto-restart
//
//   stop()  : * → stopping → SIGTERM → wait ≤15s → SIGKILL → stopped
//   restart() : stop/reap the original child, then start if not superseded
//   crashes : auto-restart with 5/15/60s backoff, 3/10min, 6/24h budget
//
// Spawn invocation:
//   <python> -B -m sumire.runtime.bootstrap
//   cwd: ~/Library/Application Support/sumire/Runtime (dev: sumire-dev)
//   IPC: socketpair(AF_UNIX, SOCK_STREAM), worker FD via SUMIRE_IPC_FD
//   Frame: 4-byte big-endian length + UTF-8 JSON, max 256 KiB
//
// Dev override: SUMIRE_DEV_WORKER_SCRIPT spawns <python> <script> instead.

import Foundation
import Darwin
import CryptoKit

// MARK: - Auto-restart budget (persisted)

struct RestartBudget: Codable, Sendable {
    let shortTermMax: Int = 3
    let shortTermWindow: TimeInterval = 600
    let longTermMax: Int = 6
    let longTermWindow: TimeInterval = 86400

    private(set) var restartTimestamps: [TimeInterval] = []

    mutating func recordRestart(at date: Date = Date()) {
        restartTimestamps.append(date.timeIntervalSince1970)
        pruneOldEntries()
    }

    mutating func pruneOldEntries() {
        let now = Date().timeIntervalSince1970
        restartTimestamps = restartTimestamps.filter { now - $0 <= longTermWindow }
    }

    var shortTermCount: Int {
        let now = Date().timeIntervalSince1970
        return restartTimestamps.filter { now - $0 <= shortTermWindow }.count
    }

    var longTermCount: Int {
        let now = Date().timeIntervalSince1970
        return restartTimestamps.filter { now - $0 <= longTermWindow }.count
    }

    func canRestart() -> Bool {
        shortTermCount < shortTermMax && longTermCount < longTermMax
    }

    func nextBackoff(attempt: Int) -> TimeInterval {
        let backoffs: [TimeInterval] = [5, 15, 60]
        let idx = max(0, min(attempt - 1, backoffs.count - 1))
        return backoffs[idx]
    }

    mutating func reset() {
        restartTimestamps = []
    }
}

// MARK: - Port conflict payload

struct PortConflict: Sendable, Equatable {
    let pid: pid_t?
    let isSumire: Bool
}

// MARK: - ServerProcess

final class ServerProcess: @unchecked Sendable {
    enum State: Equatable, Sendable {
        case stopped
        case starting
        case running(pid: Int32)
        case stopping
        case unresponsive(pid: Int32)
        case failed(message: String)
        case blocked(reasons: Set<String>)

        var isRunningLike: Bool {
            switch self {
            case .running, .unresponsive: return true
            default: return false
            }
        }
    }

    enum StartResult: Sendable {
        case started
        case alreadyRunning
        case portConflict(PortConflict)
    }

    enum StartError: Error, LocalizedError, CustomStringConvertible {
        case spawnFailed(String)
        case invalidPort
        case ipcSetupFailed(String)
        case restartSuperseded
        case previousWorkerStillRunning

        var description: String {
            switch self {
            case .spawnFailed(let m): return "Spawn failed: \(m)"
            case .invalidPort: return String(localized: "settings.connection.invalid_port", defaultValue: "Enter a port from 1024 to 65535.", bundle: AppLanguage.current.bundle)
            case .ipcSetupFailed(let m): return "IPC setup failed: \(m)"
            case .restartSuperseded: return "Restart cancelled by a newer stop request."
            case .previousWorkerStillRunning: return "The previous worker has not exited. A second worker was not started."
            }
        }
        var errorDescription: String? { description }
    }

    static let stateDidChangeNotification = Notification.Name("SumireServerProcessStateDidChange")
    static let portConflictNotification = Notification.Name("SumireServerPortConflict")
    static let ipcConnectedNotification = Notification.Name("SumireIPCConnected")

    // Inputs
    private(set) var bindAddress: String
    var host: String { AppConfig.connectableHost(for: bindAddress) }
    private(set) var port: Int
    private(set) var basePath: URL
    private let runtime: PythonRuntime
    private var resolver: PortConflictResolver

    // Tunables
    private let healthCheckInterval: TimeInterval = 5
    private let maxHealthFailures = 3
    private let stopGraceSeconds: TimeInterval = 15
    private let startupHandshakeTimeout: Duration = .seconds(45)

    // State
    private(set) var state: State = .stopped
    private var process: Process?
    private var healthTask: Task<Void, Never>?
    private var consecutiveFailures = 0
    private var restartBudget = RestartBudget()
    private var restartTask: Task<Void, Never>?
    private var stopTask: Task<Void, Never>?
    private var stopRevision = 0
    private var recoverOnExit = false
    #if DEBUG
    private(set) var lastUnexpectedExit: Int32?
    private(set) var lastUnexpectedExitWasSignal: Bool?
    #endif
    private var startupDeadline: ContinuousClock.Instant?
    private(set) var shuttingDown = false
    var isRecovering: Bool { restartTask != nil }
    private let logURL: URL
    private var ipcSocket: Int32 = -1
    private var ipcReader: DispatchSourceRead?
    private var ipcBuffer = Data()
    private var workerEpoch: UUID?
    private var workerReady = false
    private(set) var selectedVariant = LocalModelImport.variant
    var onGenerationCompleted: ((DashboardHistory.Sample) -> Void)?
    private var modelsRoot = SumirePaths.modelsDir
    private var verifyingSetup = false
    var setupTransition = false {
        didSet { NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self) }
    }
    private var statusRequestID: String?
    private(set) var sampledDraftCalls: Int?
    private var requestedMTP = "off"
    private(set) var effectiveMTP: String?
    private(set) var modelIsIdleUnloaded = false
    private var prepareRequestID: String?
    private(set) var modelLoadError: String?
    private var installationID: String

    // Persistence
    private let budgetURL: URL

    init(
        runtime: PythonRuntime,
        bindAddress: String = "127.0.0.1",
        port: Int = ProductIdentity.effectiveDefaultPort,
        basePath: URL = URL(fileURLWithPath: SumirePaths.currentBasePath(), isDirectory: true)
    ) {
        self.runtime = runtime
        self.bindAddress = bindAddress
        self.port = port
        self.basePath = basePath
        self.logURL = SumirePaths.serverLogURL
        self.resolver = PortConflictResolver(host: AppConfig.connectableHost(for: bindAddress), port: port)
        self.budgetURL = SumirePaths.stateDir.appendingPathComponent("restart_budget.json")
        self.installationID = Self.loadOrCreateInstallationID()
        loadRestartBudget()
    }

    // MARK: - Public surface

    var isRunning: Bool {
        if case .running = state { return true }
        if case .unresponsive = state { return true }
        return process?.isRunning == true
    }

    var pid: Int32? { process?.processIdentifier }
    var serverLogURL: URL { logURL }
    var currentWorkerEpoch: UUID? { workerEpoch }
    var currentInstallationID: String { installationID }

    // MARK: - Reconfigure (only while stopped)

    enum ReconfigureError: Error { case serverIsLive }
    func reconfigure(bindAddress: String? = nil, port: Int? = nil, basePath: URL? = nil) throws {
        switch state {
        case .running, .starting, .stopping, .unresponsive, .blocked:
            throw ReconfigureError.serverIsLive
        case .stopped, .failed:
            break
        }
        if let bindAddress { self.bindAddress = bindAddress }
        if let port { self.port = port }
        if let basePath { self.basePath = basePath }
        self.resolver = PortConflictResolver(host: host, port: self.port)
    }

    // MARK: - Start

    @discardableResult
    func start(setupVariant: String? = nil, setupMTP: String? = nil,
               setupModelsRoot: URL? = nil, setupAPIKey: String? = nil, setupPort: Int? = nil,
               setupBind: String? = nil, setupTuning: SetupTuning? = nil,
               setupIdleMinutes: Int? = nil) throws -> StartResult {
        guard !shuttingDown else { throw StartError.restartSuperseded }
        if stopTask != nil || process?.isRunning == true || (setupTransition && setupVariant == nil) { return .alreadyRunning }
        switch state {
        case .running, .starting, .stopping, .unresponsive:
            return .alreadyRunning
        default:
            break
        }

        do {
            return try startStoppedWorker(setupVariant: setupVariant, setupMTP: setupMTP, setupModelsRoot: setupModelsRoot,
                                          setupAPIKey: setupAPIKey, setupPort: setupPort, setupBind: setupBind,
                                          setupTuning: setupTuning, setupIdleMinutes: setupIdleMinutes)
        } catch {
            update(.failed(message: error.localizedDescription))
            throw error
        }
    }

    private func startStoppedWorker(setupVariant: String?, setupMTP: String?, setupModelsRoot: URL?,
                                    setupAPIKey: String?, setupPort: Int?, setupBind: String?,
                                    setupTuning: SetupTuning?, setupIdleMinutes: Int?) throws -> StartResult {
        let saved = try AppConfig.readSettings(basePath: basePath.path)
        let env = ProcessInfo.processInfo.environment
        let nextHost = savedBindAddress(saved, setupBind: setupBind)
        let nextPort = env["SUMIRE_PORT"].flatMap(Int.init) ?? setupPort ?? saved.port ?? port
        guard ["127.0.0.1", "0.0.0.0"].contains(nextHost) else {
            throw StartError.spawnFailed("The API host must be 127.0.0.1 (this Mac) or 0.0.0.0 (LAN).")
        }
        guard (1024...65535).contains(nextPort) else {
            update(.failed(message: StartError.invalidPort.description))
            throw StartError.invalidPort
        }
        if setupVariant != nil, case .blocked = state { update(.stopped) }
        try reconfigure(bindAddress: nextHost, port: nextPort)

        if resolver.isPortInUseSync() || (nextHost == "0.0.0.0" && PortConflictResolver.wildcardPortInUse(port)) {
            let conflict = resolver.conflictSync()
            update(.failed(message: "Port \(port) in use" + (conflict.isSumire ? " (sumire server already running)" : "")))
            postPortConflict(conflict)
            return .portConflict(conflict)
        }

        let apiKey = setupAPIKey ?? env["SUMIRE_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (try? APIKeyGenerator.load())
            ?? saved.apiKey
        verifyingSetup = setupVariant != nil
        modelsRoot = setupModelsRoot ?? AppConfig.modelsRoot(from: saved.modelDirs)
        selectedVariant = setupVariant ?? saved.selectedVariant ?? LocalModelImport.variant
        requestedMTP = setupMTP ?? saved.mtpByVariant?[selectedVariant] ?? "off"
        let tuning = try (setupTuning ?? saved.setupTuning)?.sanitizedForHardware().encoded()
        let idleMinutes = setupIdleMinutes ?? saved.modelIdleMinutes ?? 0
        try doStart(apiKey: apiKey, tuning: tuning, idleMinutes: idleMinutes)
        return .started
    }

    func completeSetup() { verifyingSetup = false }

    private func savedBindAddress(_ saved: AppConfig.ServerSettingsSlice, setupBind: String? = nil) -> String {
        ProcessInfo.processInfo.environment["SUMIRE_HOST"].flatMap { $0.isEmpty ? nil : $0 }
            ?? setupBind ?? saved.bindAddress ?? "127.0.0.1"
    }

    // MARK: - Stop

    @MainActor
    func beginShutdown() {
        shuttingDown = true
        recoverOnExit = false
        restartTask?.cancel()
        restartTask = nil
    }

    @MainActor
    func stop(timeout: TimeInterval? = nil) async {
        stopRevision += 1
        await stopWorker(timeout: timeout ?? stopGraceSeconds)
    }

    @MainActor
    private func stopWorker(timeout: TimeInterval) async {
        recoverOnExit = false
        restartTask?.cancel()
        restartTask = nil
        if let existing = stopTask { await existing.value; return }
        cancelHealthLoop()
        let proc = process
        let task = Task { @MainActor in
            if let proc, proc.isRunning {
                let deadline = ContinuousClock.now + .seconds(max(0, timeout))
                if timeout > 0, workerReady && ipcSocket >= 0 {
                    sendIPCMessage([
                        "protocol_version": 1, "kind": "request", "id": UUID().uuidString,
                        "method": "worker.shutdown", "params": ["mode": "drain"],
                    ])
                    await Self.waitForExit(proc, until: min(deadline, ContinuousClock.now + .seconds(5)))
                }
                if timeout > 0, proc.isRunning {
                    kill(proc.processIdentifier, SIGTERM)
                    await Self.waitForExit(proc, until: deadline)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                    await Self.waitForExit(proc, until: ContinuousClock.now + .seconds(2))
                }
            }
            stopTask = nil
            if let proc, proc.isRunning {
                // Keep the handle; starting a replacement now could double memory usage.
                update(.unresponsive(pid: proc.processIdentifier))
            } else {
                process = nil
                closeIPC()
                update(.stopped)
            }
        }
        stopTask = task
        update(.stopping)
        await task.value
    }

    private static func waitForExit(_ proc: Process, until deadline: ContinuousClock.Instant) async {
        while proc.isRunning && ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }

    @discardableResult
    @MainActor
    func restart(force: Bool = false) async throws -> StartResult {
        guard !shuttingDown, !setupTransition, stopTask == nil else { throw StartError.restartSuperseded }
        stopRevision += 1
        let revision = stopRevision
        let resetBudget: Bool
        if case .blocked = state { resetBudget = true } else { resetBudget = false }
        let unresponsive: Bool
        if case .unresponsive = state { unresponsive = true } else { unresponsive = false }
        await stopWorker(timeout: force || unresponsive ? 0 : stopGraceSeconds)
        guard revision == stopRevision, !shuttingDown, !setupTransition else { throw StartError.restartSuperseded }
        guard process == nil else { throw StartError.previousWorkerStillRunning }
        if resetBudget {
            restartBudget.reset()
            saveRestartBudget()
        }
        return try start()
    }

    // MARK: - Internal — spawn

    private func doStart(apiKey: String?, tuning: Data?, idleMinutes: Int) throws {
        try ensureDir(basePath)
        try SumirePaths.createStandardDirectories()
        try ensureDir(logURL.deletingLastPathComponent())
        modelLoadError = nil
        consecutiveFailures = 0

        // Create socketpair for IPC
        var sockets: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &sockets) == 0 else {
            throw StartError.ipcSetupFailed("socketpair failed: \(String(cString: strerror(errno)))")
        }
        ipcSocket = sockets[0]  // Parent end
        let workerSocket = sockets[1]  // Worker end
        var noSignal: Int32 = 1
        let flags = fcntl(ipcSocket, F_GETFL, 0)
        guard flags >= 0,
              setsockopt(ipcSocket, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0,
              fcntl(ipcSocket, F_SETFD, FD_CLOEXEC) == 0,
              fcntl(ipcSocket, F_SETFL, flags | O_NONBLOCK) == 0 else {
            let reason = String(cString: strerror(errno))
            close(workerSocket)
            closeIPC()
            throw StartError.ipcSetupFailed(reason)
        }

        let proc = Process()
        proc.executableURL = runtime.executable
        proc.arguments = makeArguments()
        proc.currentDirectoryURL = URL(fileURLWithPath: SumirePaths.runtimeDir.path, isDirectory: true)
        // Foundation's Process closes inherited descriptors beyond stdio, so
        // the worker end rides in on standardInput and becomes child fd 0.
        proc.standardInput = FileHandle(fileDescriptor: workerSocket, closeOnDealloc: false)
        var environment = runtime.makeEnvironment(
            ipcFD: 0,
            configPath: SumirePaths.configDir.appendingPathComponent("current.json").path,
            installationID: installationID,
            rootPath: SumirePaths.applicationSupportRoot.path,
            cwd: SumirePaths.runtimeDir.path
        )
        environment["SUMIRE_HOST"] = bindAddress
        environment["SUMIRE_PORT"] = String(port)
        environment["SUMIRE_MODELS_DIR"] = modelsRoot.path
        environment["SUMIRE_MODEL_IDLE_MINUTES"] = String(idleMinutes)
        if let tuning { environment["SUMIRE_SETUP_TUNING"] = String(decoding: tuning, as: UTF8.self) }
        if let apiKey, !apiKey.isEmpty {
            // Pass a verifier, not the Keychain secret or a plaintext file.
            environment["SUMIRE_API_KEY_SHA256"] = SHA256.hash(data: Data(apiKey.utf8))
                .map { String(format: "%02x", $0) }.joined()
        }
        proc.environment = environment
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = FileHandle.nullDevice
        proc.terminationHandler = { [weak self] term in
            DispatchQueue.main.async {
                self?.handleProcessExit(term)
            }
        }

        workerEpoch = UUID()
        do {
            try startIPCReader()
            try proc.run()
            close(workerSocket)
        } catch {
            close(workerSocket)
            closeIPC()
            try? WorkerFaultLog.record(.spawn_failed, at: logURL)
            update(.failed(message: "spawn failed: \(error.localizedDescription)"))
            throw StartError.spawnFailed(error.localizedDescription)
        }
        process = proc
        recoverOnExit = true
        startupDeadline = ContinuousClock.now + startupHandshakeTimeout
        update(.starting)
        startHealthCheckLoop()
    }

    private func makeArguments() -> [String] {
        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        if let dev = env["SUMIRE_DEV_WORKER_SCRIPT"], !dev.isEmpty {
            return [dev, "--host", bindAddress, "--port", String(port)]
        }
        #endif
        // No -I: isolated mode ignores PYTHONPATH, and the bundled runtime
        // needs it for the package root and the framework layer. The child
        // environment is already an explicit allowlist (WorkerEnvironment).
        return [
            "-B", "-m", "sumire.runtime.bootstrap",
        ]
    }

    // MARK: - IPC

    private func startIPCReader() throws {
        let epoch = workerEpoch
        let fd = fcntl(ipcSocket, F_DUPFD_CLOEXEC, 0)
        guard fd >= 0 else { throw StartError.ipcSetupFailed(String(cString: strerror(errno))) }
        let reader = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        reader.setCancelHandler { close(fd) }
        reader.setEventHandler { [weak self] in
            guard let self, self.workerEpoch == epoch else { return }
            self.readIPC(fd)
        }
        ipcReader = reader
        reader.activate()
    }

    private func readIPC(_ fd: Int32) {
        var chunk = Data(count: 4096)
        let count = chunk.withUnsafeMutableBytes { read(fd, $0.baseAddress!, $0.count) }
        if count < 0 && (errno == EAGAIN || errno == EINTR) { return }
        guard count > 0 else { ipcDisconnected(); return }
        chunk.count = count
        ipcBuffer.append(chunk)
        let epoch = workerEpoch
        while ipcBuffer.count >= 4 {
            let size = Int(ipcBuffer.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).bigEndian })
            guard size > 0, size <= 256 * 1024 else { ipcDisconnected(); return }
            guard ipcBuffer.count >= 4 + size else { return }
            let message = Data(ipcBuffer.dropFirst(4).prefix(size))
            ipcBuffer.removeFirst(4 + size)
            handleIPCMessage(message)
            guard workerEpoch == epoch else { return }
        }
    }

    private func ipcDisconnected() {
        closeIPC()
        if case .running(let pid) = state { update(.unresponsive(pid: pid)) }
    }

    private func handleIPCMessage(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["protocol_version"] as? Int == 1 else { return }
        if json["kind"] as? String == "response", let statusRequestID, json["id"] as? String == statusRequestID {
            self.statusRequestID = nil
            if json["ok"] as? Bool == true, let result = json["result"] as? [String: Any] {
                sampledDraftCalls = result["mtp_draft_calls"] as? Int
            }
            return
        }
        if json["kind"] as? String == "response", let requestID = prepareRequestID,
           json["id"] as? String == requestID {
            prepareRequestID = nil
            if json["ok"] as? Bool != true {
                if modelLoadError == nil {
                    modelLoadError = String(localized: "model.load.rejected", defaultValue: "The worker could not prepare the installed model.", bundle: AppLanguage.current.bundle)
                }
                NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
            }
            return
        }
        guard json["kind"] as? String == "event", let type = json["event"] as? String else { return }
        switch type {
        case "runtime.ready" where !workerReady:
            workerReady = true
            prepareInstalledModel()
            NotificationCenter.default.post(name: Self.ipcConnectedNotification, object: self)
        case "telemetry.completed" where !verifyingSetup && !setupTransition && !shuttingDown:
            if let progress = json["progress"] as? [String: Any],
               let data = try? JSONSerialization.data(withJSONObject: progress),
               let sample = try? JSONDecoder().decode(DashboardHistory.Sample.self, from: data) {
                onGenerationCompleted?(sample)
            }
        case "engine.idle_unloaded":
            modelIsIdleUnloaded = true
            effectiveMTP = nil
            modelLoadError = nil
            NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
        case "engine.reloading":
            modelIsIdleUnloaded = false
            effectiveMTP = nil
            modelLoadError = nil
            NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
        case "engine.ready":
            modelIsIdleUnloaded = false
            modelLoadError = nil
            effectiveMTP = (json["progress"] as? [String: Any])?["mtp_effective"] as? String
            NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
        case "operation.progress" where json["phase"] as? String == "failed":
            modelLoadError = String(localized: "model.load.failed", defaultValue: "The local model could not be loaded.", bundle: AppLanguage.current.bundle)
            try? WorkerFaultLog.record(.model_load_failed, at: logURL)
            NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
        default:
            break
        }
    }

    private func prepareInstalledModel() {
        guard let profile = try? LocalModelImport.bundledProfile(variant: selectedVariant),
              let model = try? LocalModelImport.destination(profile: profile, modelsRoot: modelsRoot),
              (try? LocalModelImport.validate(model, profile: profile, followingLinks: true)) != nil else {
            modelLoadError = String(localized: "model.load.not_installed", defaultValue: "The selected model folder is missing or could not be read.", bundle: AppLanguage.current.bundle)
            NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
            return
        }
        let requestID = UUID().uuidString
        prepareRequestID = requestID
        sendIPCMessage([
            "protocol_version": 1,
            "kind": "request",
            "id": requestID,
            "method": "engine.prepare",
            "params": ["variant": selectedVariant, "mtp": requestedMTP],
        ])
    }

    func sampleDraftCalls() {
        let id = UUID().uuidString
        statusRequestID = id
        sampledDraftCalls = nil
        sendIPCMessage(["protocol_version": 1, "kind": "request", "id": id, "method": "runtime.status", "params": [:]])
    }

    private func sendIPCMessage(_ dict: [String: Any]) {
        guard ipcSocket >= 0 else { return }
        guard let data = try? JSONSerialization.data(withJSONObject: dict),
              !data.isEmpty, data.count <= 256 * 1024 else { return }
        var length = UInt32(data.count).bigEndian
        var buffer = Data()
        buffer.append(Data(bytes: &length, count: 4))
        buffer.append(data)
        let written = buffer.withUnsafeBytes { write(ipcSocket, $0.baseAddress!, buffer.count) }
        // A partial frame must not be followed by another IPC request.
        if written != buffer.count {
            ipcDisconnected()
        }
    }

    private func closeIPC() {
        ipcReader?.cancel()
        ipcReader = nil
        ipcBuffer = Data()
        workerEpoch = nil
        modelLoadError = nil
        modelIsIdleUnloaded = false
        effectiveMTP = nil
        workerReady = false
        prepareRequestID = nil
        statusRequestID = nil
        sampledDraftCalls = nil
        if ipcSocket >= 0 {
            // Wake the reader holding the duplicate and notify the child of EOF.
            _ = shutdown(ipcSocket, SHUT_RDWR)
            close(ipcSocket)
            ipcSocket = -1
        }
    }

    // MARK: - Process exit handling

    private func handleProcessExit(_ term: Process) {
        guard process === term, stopTask == nil else { return }
        let code = term.terminationStatus
        cancelHealthLoop()
        process = nil
        closeIPC()

        guard recoverOnExit, !shuttingDown else {
            update(.stopped)
            return
        }
        recoverOnExit = false
        #if DEBUG
        lastUnexpectedExit = code
        lastUnexpectedExitWasSignal = term.terminationReason == .uncaughtSignal
        #endif
        try? WorkerFaultLog.record(.worker_exit, code: code, at: logURL)
        // Setup has not persisted its model, port, or temporary key yet.
        if verifyingSetup {
            update(.failed(message: "Setup worker exited (\(code))."))
            return
        }
        // EX_CONFIG is a deterministic bootstrap failure (configuration or
        // binding), not a crash. Leave the diagnosis visible without retries.
        if term.terminationReason == .exit, code == 78 {
            let occupied = resolver.isPortInUseSync() || (bindAddress == "0.0.0.0" && PortConflictResolver.wildcardPortInUse(port))
            let strings = AppLanguage.current.bundle
            let problem = occupied
                ? tuningCopy(strings, "settings.diagnostics.worker_bind", "The port is in use. Choose another port in Connection.")
                : tuningCopy(strings, "settings.diagnostics.worker_config", "The worker could not start. Check its connection and generation settings, then retry.")
            update(.failed(message: problem))
            return
        }
        switch state {
        case .starting:
            tryAutoRestart(reason: "Worker exited with code \(code) during startup")
        case .running, .unresponsive:
            tryAutoRestart(reason: "Worker exited with code \(code)")
        default:
            update(.stopped)
        }
    }

    private func tryAutoRestart(reason: String) {
        guard restartBudget.canRestart() else {
            update(.blocked(reasons: ["restart_budget_exhausted", "last_reason: \(reason)"]))
            saveRestartBudget()
            return
        }

        let attempt = restartBudget.shortTermCount + 1
        let backoff = restartBudget.nextBackoff(attempt: attempt)

        NSLog("sumire: auto-restart \(attempt)/\(restartBudget.shortTermMax) in \(Int(backoff))s — \(reason)")
        restartTask?.cancel()
        restartTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(backoff)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.restartTask = nil
            guard !self.shuttingDown, !self.setupTransition, self.process == nil,
                  case .starting = self.state else { return }
            self.update(.stopped)
            do {
                self.restartBudget.recordRestart()
                self.saveRestartBudget()
                _ = try self.start()
            } catch {
                self.update(.failed(message: "Auto-restart failed: \(error.localizedDescription)"))
            }
        }
        update(.starting)
        NotificationCenter.default.post(name: Self.stateDidChangeNotification, object: self)
    }

    // MARK: - Health check loop

    private func startHealthCheckLoop() {
        cancelHealthLoop()
        healthTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.tickHealth()
                try? await Task.sleep(for: .seconds(self.healthCheckInterval))
            }
        }
    }

    private func cancelHealthLoop() {
        healthTask?.cancel()
        healthTask = nil
    }

    @MainActor
    private func tickHealth() async {
        switch state {
        case .starting, .running, .unresponsive:
            break
        default:
            return
        }

        guard let probedProcess = process, probedProcess.isRunning else { return }
        let activePID = probedProcess.processIdentifier
        let httpHealthy = await resolver.probeHealth()
        guard !Task.isCancelled, process === probedProcess, probedProcess.isRunning else { return }
        let probeOK = httpHealthy.ok && workerReady

        switch state {
        case .starting:
            if probeOK {
                markHealthy(pid: activePID)
            } else {
                consecutiveFailures += 1
                logHealthProbeFailure(httpHealthy, failures: consecutiveFailures)
                if let deadline = startupDeadline, ContinuousClock.now >= deadline {
                    NSLog("sumire: worker did not complete its IPC/HTTP startup handshake; recovering")
                    kill(activePID, SIGKILL)
                }
            }
        case .running(let pid), .unresponsive(let pid):
            if probeOK {
                markHealthy(pid: pid)
            } else {
                consecutiveFailures += 1
                logHealthProbeFailure(httpHealthy, failures: consecutiveFailures)
                if consecutiveFailures >= maxHealthFailures, case .running = state {
                    update(.unresponsive(pid: pid))
                }
            }
        default:
            return
        }
    }

    @MainActor
    private func markHealthy(pid: Int32) {
        startupDeadline = nil
        consecutiveFailures = 0
        switch state {
        case .starting, .unresponsive:
            update(.running(pid: pid))
        default:
            break
        }
    }

    private func logHealthProbeFailure(_ result: HealthProbeResult, failures: Int) {
        let status = result.statusCode.map(String.init) ?? "none"
        let error = result.errorDescription ?? "none"
        NSLog("sumire: health probe failed url=\(result.url) latency_ms=\(result.latencyMs) status=\(status) error=\(error) failures=\(failures)")
    }

    // MARK: - Restart budget persistence

    private func loadRestartBudget() {
        guard FileManager.default.fileExists(atPath: budgetURL.path),
              let data = try? Data(contentsOf: budgetURL),
              let budget = try? JSONDecoder().decode(RestartBudget.self, from: data)
        else { return }
        restartBudget = budget
    }

    private func saveRestartBudget() {
        try? FileManager.default.createDirectory(at: budgetURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(restartBudget) {
            try? data.write(to: budgetURL, options: [.atomic])
        }
    }

    private static func loadOrCreateInstallationID() -> String {
        let url = SumirePaths.ownershipDir.appendingPathComponent("installation.json")
        if let data = try? Data(contentsOf: url),
           let marker = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           let id = marker["installation_id"] as? String,
           UUID(uuidString: id) != nil {
            return id
        }
        let newID = UUID().uuidString
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let marker: [String: Any] = [
            "schema": 1,
            "product_id": "sumire",
            "installation_id": newID,
            "created_at": ISO8601DateFormatter().string(from: Date()),
        ]
        if let data = try? JSONSerialization.data(withJSONObject: marker, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: [.atomic])
        }
        return newID
    }

    // MARK: - Helpers

    private func ensureDir(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func update(_ next: State) {
        guard state != next else { return }
        state = next
        let note = Self.stateDidChangeNotification
        if Thread.isMainThread {
            NotificationCenter.default.post(name: note, object: self)
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NotificationCenter.default.post(name: note, object: self)
            }
        }
    }

    private func postPortConflict(_ conflict: PortConflict) {
        let note = Self.portConflictNotification
        if Thread.isMainThread {
            NotificationCenter.default.post(name: note, object: self, userInfo: ["conflict": conflict])
        } else {
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                NotificationCenter.default.post(name: note, object: self, userInfo: ["conflict": conflict])
            }
        }
    }
}

// MARK: - Health probe result

struct HealthProbeResult: Sendable {
    let ok: Bool
    let url: URL
    let latencyMs: Int
    let statusCode: Int?
    let errorDescription: String?
}
