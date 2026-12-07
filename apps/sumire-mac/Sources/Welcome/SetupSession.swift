import Foundation
import Observation

/// The first-run draft. No configuration or language preference is committed until the probe passes.
@MainActor @Observable
final class SetupSession {
    enum Step: Int, CaseIterable { case language, model, generation, memory, context, queue, startup, connection, review }
    enum Phase: Equatable { case idle, downloading, ready, checking, probing }
    enum KeyChoice: String { case keepOrGenerate, generate, custom }
    private enum SetupProblem: Error { case portConflict, invalidSettings }
    typealias Installer = @Sendable (LocalModelImport.Profile, URL, @escaping ModelDownload.Progress) async throws -> Void

    let configured: Bool
    private let priorConfig: AppConfig?
    private let priorWorker: ServerProcess?
    var reconfiguring: Bool { priorConfig != nil }
    var canGoBack: Bool { canNavigate && step != .language && !(reconfiguring && step == .model) }
    let portOverride: Int?
    var language: AppLanguage
    private(set) var step = Step.language
    var selectingLanguage: Bool { step == .language }
    private(set) var variant = LocalModelImport.variant
    var mtp = "off"
    var autoStart = true
    private let initialLaunchAtLogin: Bool
    var launchAtLogin: Bool
    var launchAtLoginChange: Bool? { launchAtLogin == initialLaunchAtLogin ? nil : launchAtLogin }
    var idleMinutesText: String
    var idleMinutes: Int? { AppConfig.validatedIdleMinutes(idleMinutesText) }
    var tuning = SetupTuning()
    /// Draft text of the total-context field. The session keeps it so an
    /// unparseable or empty entry blocks the context page instead of
    /// reverting to the previous value silently.
    var contextInput = "" {
        didSet {
            if let value = parsedContextInput { tuning.context.max_total_tokens = value }
        }
    }
    private var parsedContextInput: Int? { Int(contextInput.trimmingCharacters(in: .whitespacesAndNewlines)) }
    static let minimumMTPProbeTokens = 8
    var canProbeMTP: Bool { mtp != "on" || tuning.generation.max_tokens >= Self.minimumMTPProbeTokens }
    var validSampling: Bool {
        let generation = tuning.generation
        return (1...32768).contains(generation.max_tokens)
            && (0...2).contains(generation.temperature)
            && (0...1).contains(generation.top_p)
            && (0...100).contains(generation.top_k)
            && (0...2).contains(generation.repetition_penalty)
    }
    var validGeneration: Bool { validSampling && canProbeMTP }
    var validMemory: Bool { tuning.cache.isValid }
    var validContext: Bool {
        tuning.context.isValid && tuning.context.max_total_tokens > tuning.generation.max_tokens
    }
    var contextDraftValid: Bool { parsedContextInput != nil }
    var validQueue: Bool {
        let admission = tuning.admission
        return (1...4).contains(admission.max_active_requests)
            && (0...64).contains(admission.max_waiting_requests)
            && (1 << 20...(1 << 30)).contains(admission.max_waiting_payload_bytes)
            && (1024...1048576).contains(admission.max_waiting_input_tokens)
            && (10...3600).contains(admission.queue_timeout_seconds)
    }
    var validTuning: Bool { tuning.isValid && canProbeMTP && contextDraftValid }
    var lan = false { didSet { portInUse = false } }
    let hostOverride: String?
    let keyIsOverridden: Bool
    var keyChoice: KeyChoice = .keepOrGenerate
    var customKey = ""
    var supportsNgramRAM: Bool { SetupTuning.supportsNgramRAM() }
    var validCustomKey: Bool {
        keyChoice != .custom || (32...256).contains(customKey.utf8.count)
            && customKey.utf8.allSatisfy { (33...126).contains($0) }
    }
    var bindAddress: String { hostOverride ?? (lan ? "0.0.0.0" : "127.0.0.1") }
    var validConnection: Bool { port != nil && validCustomKey && ["127.0.0.1", "0.0.0.0"].contains(bindAddress) }
    private(set) var folderProblem = false
    private var folderMatches: [String: URL] = [:]
    var availableVariants: [String] {
        let available = LocalModelImport.supportedVariants.filter { folderMatches[$0] != nil }
        return available.isEmpty ? LocalModelImport.supportedVariants : available
    }
    var portText: String { didSet { portInUse = false } }
    var port: Int? { AppConfig.validatedPort(portText) }
    private(set) var source: URL?
    private(set) var downloadFolder: URL?
    private(set) var phase = Phase.idle
    private(set) var downloadBytes: Int64 = 0
    private(set) var finishing = false
    private(set) var cancelling = false
    private(set) var failure: String?
    private(set) var downloadFailed = false
    private(set) var portInUse = false

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var closeAfterCancel = false
    @ObservationIgnored var onResume: (() -> Void)?
    @ObservationIgnored var onFinish: ((AppConfig, ServerProcess) -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?

    private let loadProfile: (String) -> LocalModelImport.Profile?
    private let install: Installer
    private let defaultRoot: URL
    private let portIsInUse: (Int) -> Bool

    init(configured: Bool, priorConfig: AppConfig? = nil, priorWorker: ServerProcess? = nil,
         defaultRoot: URL = SumirePaths.modelsDir, launchAtLogin: Bool = false,
         portOverride: Int? = ProcessInfo.processInfo.environment["SUMIRE_PORT"].flatMap(Int.init),
         hostOverride: String? = ProcessInfo.processInfo.environment["SUMIRE_HOST"],
         loadProfile: @escaping (String) -> LocalModelImport.Profile? = { try? LocalModelImport.bundledProfile(variant: $0) },
         portIsInUse: @escaping (Int) -> Bool = { PortConflictResolver(host: "127.0.0.1", port: $0).isPortInUseSync() },
         install: @escaping Installer = { profile, root, report in
             try await ModelDownload.install(profile, in: root, discardOnCancel: true, progress: report)
         }) {
        self.configured = configured
        self.defaultRoot = priorConfig?.modelsRoot ?? defaultRoot
        self.priorConfig = priorConfig
        self.priorWorker = priorWorker
        initialLaunchAtLogin = launchAtLogin
        self.launchAtLogin = launchAtLogin
        idleMinutesText = String(priorConfig?.modelIdleMinutes ?? 0)
        self.portOverride = portOverride
        self.hostOverride = hostOverride.flatMap { $0.isEmpty ? nil : $0 }
        keyIsOverridden = !(ProcessInfo.processInfo.environment["SUMIRE_API_KEY"] ?? "").isEmpty
        self.loadProfile = loadProfile
        self.install = install
        self.portIsInUse = portIsInUse
        portText = String(portOverride ?? priorConfig?.port ?? ProductIdentity.effectiveDefaultPort)
        language = configured || priorConfig != nil ? (AppLanguage.stored ?? .preferred) : .preferred
        if let priorConfig {
            step = .model
            variant = priorConfig.selectedVariant
            mtp = priorConfig.mtpByVariant[variant] ?? "off"
            autoStart = priorConfig.autoStartOnLaunch
            tuning = (priorConfig.setupTuning ?? SetupTuning()).sanitizedForHardware()
            lan = priorConfig.bindAddress == "0.0.0.0"
        }
        if let hostOverride = self.hostOverride { lan = hostOverride == "0.0.0.0" }
        contextInput = String(tuning.context.max_total_tokens)
    }

    var strings: Bundle { language.bundle }
    var profile: LocalModelImport.Profile? { loadProfile(variant) }
    var downloadRoot: URL {
        downloadFolder?.appendingPathComponent("sumire-models", isDirectory: true) ?? defaultRoot
    }
    var installed: Bool {
        guard source == nil, let profile,
              let destination = try? LocalModelImport.destination(profile: profile, modelsRoot: downloadRoot) else { return false }
        return (try? LocalModelImport.validate(destination, profile: profile, followingLinks: true)) != nil
    }
    var canChangeModel: Bool { !cancelling && (phase == .idle || phase == .ready) }
    var canNavigate: Bool { !cancelling && !finishing && (canChangeModel || phase == .downloading) }
    var canAdvance: Bool {
        canNavigate && (step != .model || (profile != nil && !folderProblem))
            && (step != .generation || validGeneration)
            && (step != .memory || validMemory)
            && (step != .context || (validContext && contextDraftValid))
            && (step != .queue || validQueue)
            && (step != .startup || idleMinutes != nil)
            && (step != .connection || validConnection)
    }
    var canFinish: Bool {
        step == .review && validConnection && validTuning && idleMinutes != nil && profile != nil && canNavigate && !downloadFailed
    }
    var modelLabel: String { LocalModelImport.modelName(variant) }
    var apiURL: URL? { port.flatMap { AppConfig.httpURL(host: "127.0.0.1", port: $0, path: "/v1") } }

    func continueFromLanguage() {
        if configured {
            AppLanguage.select(language)
            onResume?()
        } else {
            step = .model
        }
    }

    func next() {
        guard canAdvance else { return }
        switch step {
        case .language: continueFromLanguage()
        case .model:
            guard profile != nil else { return }
            step = .generation
            if source == nil && !installed && phase != .downloading { startDownload() }
        case .generation: step = .memory
        case .memory: step = .context
        case .context: step = .queue
        case .queue: step = .startup
        case .startup: step = .connection
        case .connection:
            guard let port else { return }
            // Find an occupied local endpoint while there is still time to change it.
            portInUse = portConflicts(port)
            if !portInUse { step = .review }
        case .review: break
        }
    }

    func back() {
        guard canGoBack, let previous = Step(rawValue: step.rawValue - 1) else { return }
        step = previous
    }

    func resetPort() {
        portText = String(portOverride ?? ProductIdentity.effectiveDefaultPort)
        portInUse = false
    }

    func useContextPreset(_ tokens: Int) {
        contextInput = String(tokens)
    }

    func resetTuning() {
        tuning = SetupTuning()
        contextInput = String(tuning.context.max_total_tokens)
    }

    func editWhileWaiting() {
        if phase == .downloading && !cancelling { finishing = false }
    }

    func selectVariant(_ choice: String) {
        guard canChangeModel, availableVariants.contains(choice), choice != variant else { return }
        variant = choice
        if let priorConfig { mtp = priorConfig.mtpByVariant[choice] ?? "off" }
        source = folderMatches[choice]
        resetStatus()
    }

    func selectFolder(_ url: URL) {
        guard canChangeModel, step == .model else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let folder = url.resolvingSymlinksInPath()
        let profiles = LocalModelImport.supportedVariants.compactMap(loadProfile)
        resetStatus()
        folderProblem = false
        folderMatches = [:]
        source = nil
        downloadFolder = folder == defaultRoot.resolvingSymlinksInPath() ? nil : folder
        do {
            let candidates = try LocalModelImport.discover(folder, profiles: profiles)
            for match in candidates { folderMatches[match.profile.variant] = match.source }
            if let choice = folderMatches[variant] == nil ? candidates.first?.profile.variant : variant {
                selectVariant(choice)
                source = folderMatches[choice]
            }
        } catch {
            folderProblem = true
        }
    }

    func useDefaultFolder() {
        guard canChangeModel else { return }
        source = nil
        downloadFolder = nil
        folderMatches = [:]
        folderProblem = false
        resetStatus()
    }

    func waitForOperation() async { await task?.value }

    func cancel(close: Bool = false) {
        closeAfterCancel = closeAfterCancel || close
        if let task {
            cancelling = true
            task.cancel()
        } else {
            resetAfterCancel()
        }
    }

    private func resetAfterCancel() {
        if closeAfterCancel {
            onClose?()
            return
        }
        language = configured ? (AppLanguage.stored ?? .preferred) : .preferred
        step = .language
        variant = LocalModelImport.variant
        mtp = "off"
        autoStart = true
        launchAtLogin = initialLaunchAtLogin
        idleMinutesText = String(priorConfig?.modelIdleMinutes ?? 0)
        tuning = SetupTuning()
        contextInput = String(tuning.context.max_total_tokens)
        lan = hostOverride == "0.0.0.0"
        keyChoice = .keepOrGenerate
        customKey = ""
        resetPort()
        source = nil
        downloadFolder = nil
        folderMatches = [:]
        folderProblem = false
        resetStatus()
    }

    private func resetStatus() {
        phase = .idle
        downloadBytes = 0
        failure = nil
        downloadFailed = false
        finishing = false
        cancelling = false
    }

    func startDownload() {
        guard canChangeModel, step != .language, !folderProblem, source == nil, !installed, let profile else { return }
        let root = downloadRoot
        downloadBytes = 0
        downloadFailed = false
        phase = .downloading
        run { [self] id in
            let report: ModelDownload.Progress = { [weak self] bytes, _ in
                Task { @MainActor in
                    guard let self, self.attempt == id, self.phase == .downloading, !self.cancelling else { return }
                    self.downloadBytes = max(self.downloadBytes, bytes)
                }
            }
            do {
                let install = self.install
                try await Self.background { try await install(profile, root, report) }
            } catch {
                if !Task.isCancelled { downloadFailed = true }
                throw error
            }
            try Task.checkCancellation()
            downloadBytes = profile.downloadBytes
            phase = .ready
            if finishing { try await finalize(profile: profile, modelsRoot: root, source: nil) }
        }
    }

    func finish() {
        guard canFinish, let profile else { return }
        if phase == .downloading {
            // Snapshot is taken when finalization starts; the MTP picker is now locked.
            finishing = true
        } else if source == nil && !installed {
            finishing = true
            startDownload()
        } else {
            let root = downloadRoot
            let chosenSource = source
            finishing = true
            phase = .checking
            run { [self] _ in
                try await finalize(profile: profile, modelsRoot: root, source: chosenSource)
            }
        }
    }

    private func run(_ work: @escaping (UUID) async throws -> Void) {
        let id = UUID()
        attempt = id
        failure = nil
        task = Task {
            defer {
                task = nil
                attempt = nil
                if cancelling { resetAfterCancel() }
            }
            do {
                try await work(id)
            } catch {
                if !Task.isCancelled {
                    if (error as? SetupProblem) == .portConflict {
                        step = .connection
                        portInUse = true
                    } else if let error = error as? ModelDownload.Failure { failure = error.message(in: strings) }
                    else if let error = error as? LocalModelImport.Failure { failure = error.message(in: strings) }
                    else { failure = error.localizedDescription }
                    phase = .idle
                    finishing = false
                }
            }
        }
    }

    private static func background<T: Sendable>(_ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let job = Task.detached(priority: .userInitiated, operation: work)
        return try await withTaskCancellationHandler { try await job.value } onCancel: { job.cancel() }
    }

    func draftConfig(for profile: LocalModelImport.Profile, modelsRoot: URL) throws -> AppConfig {
        guard let port else { throw ServerProcess.StartError.invalidPort }
        var config = priorConfig ?? AppConfig.default
        config.selectedVariant = profile.variant
        config.modelDirs = [modelsRoot.path]
        config.mtpByVariant[profile.variant] = mtp
        guard validTuning, validConnection, let idleMinutes else { throw SetupProblem.invalidSettings }
        config.port = port
        // A one-off launch override must not silently become a permanent LAN setting.
        config.bindAddress = hostOverride == nil ? bindAddress
            : ((try? AppConfig.readSettings(basePath: config.basePath).bindAddress) ?? "127.0.0.1")
        config.setupTuning = tuning.sanitizedForHardware()
        if !keyIsOverridden { config.apiKey = nil }  // Keychain owns the effective key.
        config.autoStartOnLaunch = autoStart
        config.modelIdleMinutes = idleMinutes
        return config
    }

    private func portConflicts(_ port: Int) -> Bool {
        if let priorWorker, priorWorker.isRunning && priorWorker.port == port { return false }
        return portIsInUse(port) || (bindAddress == "0.0.0.0" && PortConflictResolver.wildcardPortInUse(port))
    }

    private func finalize(profile: LocalModelImport.Profile, modelsRoot: URL, source: URL?) async throws {
        var importRoot: URL?
        var process: ServerProcess?
        var committed = false
        var resumePrior = false
        var storedKey: String?
        var keyUpdated = false
        let fm = FileManager.default
        defer {
            if !committed, let importRoot { try? fm.removeItem(at: importRoot) }
        }
        do {
            phase = .checking
            if let port, portConflicts(port) { throw SetupProblem.portConflict }
            var root = modelsRoot
            if let source {
                // Keep each import isolated and roll back only its app-owned links on failure/cancel.
                let imports = SumirePaths.modelsDir.appendingPathComponent(".imports", isDirectory: true)
                try fm.createDirectory(at: imports, withIntermediateDirectories: true)
                let directory = imports.appendingPathComponent(UUID().uuidString, isDirectory: true)
                try fm.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
                importRoot = directory
                root = directory
                try await Self.background {
                    let accessed = source.startAccessingSecurityScopedResource()
                    defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                    try LocalModelImport.link(from: source, to: directory, profile: profile)
                }
            } else {
                let destination = try LocalModelImport.destination(profile: profile, modelsRoot: root)
                try await Self.background {
                    try LocalModelImport.validate(destination, profile: profile, followingLinks: true)
                }
            }
            try Task.checkCancellation()
            let requestedMTP = mtp
            let config = try draftConfig(for: profile, modelsRoot: root)
            let env = ProcessInfo.processInfo.environment
            let override = env["SUMIRE_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            let key: String
            if let override { key = override }
            else {
                do { storedKey = try APIKeyGenerator.load() }
                catch APIKeyGenerator.KeychainError.itemNotFound { storedKey = nil }
                switch keyChoice {
                case .keepOrGenerate:
                    let legacy: String? = priorConfig?.apiKey.flatMap { $0.isEmpty ? nil : $0 }
                    key = try storedKey ?? legacy ?? APIKeyGenerator.generateKey()
                case .generate: key = try APIKeyGenerator.generateKey()
                case .custom: key = customKey
                }
            }
            let worker: ServerProcess
            if let priorWorker {
                guard priorWorker.state != .stopping else { throw verificationError }
                worker = priorWorker
                worker.setupTransition = true
                resumePrior = worker.isRunning || worker.state == .starting
                await Task { @MainActor in await worker.stop(timeout: 8) }.value
            } else {
                worker = ServerProcess(runtime: try PythonRuntime.resolve(), port: config.port)
            }
            process = worker
            try Task.checkCancellation()
            guard case .started = try worker.start(setupVariant: profile.variant, setupMTP: requestedMTP,
                                                   setupModelsRoot: root, setupAPIKey: key, setupPort: config.port,
                                                   setupBind: bindAddress, setupTuning: config.setupTuning,
                                                   setupIdleMinutes: config.modelIdleMinutes) else {
                throw SetupProblem.portConflict
            }
            phase = .probing
            try await verify(process: worker, key: key, variant: profile.variant, mtp: requestedMTP)
            try Task.checkCancellation()
            if override == nil, storedKey != key {
                try APIKeyGenerator.store(key)
                keyUpdated = true
            }
            try config.save(removeLegacyKey: override == nil)
            customKey = ""
            AppLanguage.select(language)
            worker.completeSetup()
            worker.setupTransition = false
            committed = true
            onFinish?(config, worker)
        } catch {
            if keyUpdated {
                if let storedKey { try? APIKeyGenerator.store(storedKey) }
                else { try? APIKeyGenerator.delete() }
            }
            if let process {
                // Wait for worker shutdown even when the calling setup task is cancelled.
                await Task { @MainActor in await process.stop(timeout: 4) }.value
                process.completeSetup()
                if process === priorWorker {
                    process.setupTransition = false
                    if resumePrior { _ = try? process.start() }
                }
            }
            throw error
        }
    }

    private var verificationError: NSError {
        NSError(domain: "sumire.setup", code: 2, userInfo: [NSLocalizedDescriptionKey:
            String(localized: "setup.local.probe_failed", defaultValue: "Local text generation did not pass verification.", bundle: strings)])
    }

    private func verify(process: ServerProcess, key: String, variant: String, mtp: String) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = ContinuousClock.now + .seconds(150)
        let outputCap = tuning.generation.max_tokens
        guard let modelsURL = AppConfig.httpURL(host: process.host, port: process.port, path: "/v1/models"),
              let chatURL = AppConfig.httpURL(host: process.host, port: process.port, path: "/v1/chat/completions") else {
            throw verificationError
        }
        var models = URLRequest(url: modelsURL, timeoutInterval: 2)
        models.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let error = process.modelLoadError { throw NSError(domain: "sumire.setup", code: 3, userInfo: [NSLocalizedDescriptionKey: error]) }
            if case .failed(let error) = process.state { throw NSError(domain: "sumire.setup", code: 3, userInfo: [NSLocalizedDescriptionKey: error]) }
            if process.effectiveMTP == mtp,
               let (data, response) = try? await session.data(for: models),
               (response as? HTTPURLResponse)?.statusCode == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let items = object["data"] as? [[String: Any]],
               items.contains(where: { $0["id"] as? String == variant }) {
                var chat = URLRequest(url: chatURL, timeoutInterval: 45)
                chat.httpMethod = "POST"
                chat.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
                chat.setValue("application/json", forHTTPHeaderField: "Content-Type")
                chat.httpBody = try JSONSerialization.data(withJSONObject: [
                    "model": variant, "max_tokens": min(12, outputCap), "temperature": 0,
                    "repetition_penalty": 0.0,
                    "messages": [["role": "user", "content": "What is 1 + 1? Answer with only the number."]],
                ])
                let (result, reply) = try await session.data(for: chat)
                guard (reply as? HTTPURLResponse)?.statusCode == 200,
                      let object = try JSONSerialization.jsonObject(with: result) as? [String: Any],
                      let choices = object["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let content = (message["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      ["2", "2."].contains(content) else { throw verificationError }
                if mtp == "on" {
                    chat.httpBody = try JSONSerialization.data(withJSONObject: [
                        "model": variant, "max_tokens": min(24, outputCap), "temperature": 0,
                        "repetition_penalty": 0.0,
                        "messages": [["role": "user", "content": "Write the numbers 1 to 20 separated by spaces."]],
                    ])
                    let (_, draftProbe) = try await session.data(for: chat)
                    guard (draftProbe as? HTTPURLResponse)?.statusCode == 200 else { throw verificationError }
                    process.sampleDraftCalls()
                    let sampleDeadline = ContinuousClock.now + .seconds(3)
                    while process.sampledDraftCalls == nil && ContinuousClock.now < sampleDeadline {
                        try await Task.sleep(for: .milliseconds(80))
                    }
                    guard (process.sampledDraftCalls ?? 0) > 0 else { throw verificationError }
                }
                return
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        throw verificationError
    }
}
