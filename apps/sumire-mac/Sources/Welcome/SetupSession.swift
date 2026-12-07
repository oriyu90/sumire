import Foundation
import Observation

/// The first-run draft. No configuration or language preference is committed until the probe passes.
@MainActor @Observable
final class SetupSession {
    enum Phase: Equatable { case idle, downloading, ready, checking, probing }

    let configured: Bool
    var language: AppLanguage
    private(set) var selectingLanguage = true
    private(set) var variant = LocalModelImport.variant
    var mtp = "off"
    private(set) var source: URL?
    private(set) var downloadFolder: URL?
    private(set) var phase = Phase.idle
    private(set) var downloadBytes: Int64 = 0
    private(set) var finishing = false
    private(set) var cancelling = false
    private(set) var failure: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var attempt: UUID?
    @ObservationIgnored private var closeAfterCancel = false
    @ObservationIgnored var onResume: (() -> Void)?
    @ObservationIgnored var onFinish: ((AppConfig, ServerProcess) -> Void)?
    @ObservationIgnored var onClose: (() -> Void)?

    init(configured: Bool) {
        self.configured = configured
        language = configured ? (AppLanguage.stored ?? .preferred) : .preferred
    }

    var strings: Bundle { language.bundle }
    var profile: LocalModelImport.Profile? { try? LocalModelImport.bundledProfile(variant: variant) }
    var downloadRoot: URL {
        downloadFolder?.appendingPathComponent("sumire-models", isDirectory: true) ?? SumirePaths.modelsDir
    }
    var installed: Bool {
        guard source == nil, let profile,
              let destination = try? LocalModelImport.destination(profile: profile, modelsRoot: downloadRoot) else { return false }
        return FileManager.default.fileExists(atPath: destination.path)
    }
    var canChangeModel: Bool { !cancelling && (phase == .idle || phase == .ready) }
    var canFinish: Bool { profile != nil && !cancelling && !finishing && (canChangeModel || phase == .downloading) }

    func continueFromLanguage() {
        if configured {
            AppLanguage.select(language)
            onResume?()
        } else {
            selectingLanguage = false
        }
    }

    func back() {
        guard canChangeModel else { return }
        selectingLanguage = true
    }

    func selectVariant(_ choice: String) {
        guard canChangeModel, choice != variant else { return }
        variant = choice
        source = nil
        resetStatus()
    }

    func selectFolder(_ url: URL) {
        guard canChangeModel, !selectingLanguage else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let folder = url.resolvingSymlinksInPath()
        let profiles = LocalModelImport.supportedVariants.compactMap { try? LocalModelImport.bundledProfile(variant: $0) }
        if let match = try? LocalModelImport.identify(folder, profiles: profiles) {
            variant = match.variant
            source = folder
            downloadFolder = nil
        } else {
            source = nil
            downloadFolder = folder == SumirePaths.modelsDir.resolvingSymlinksInPath() ? nil : folder
        }
        resetStatus()
    }

    func useDefaultFolder() {
        guard canChangeModel else { return }
        source = nil
        downloadFolder = nil
        resetStatus()
    }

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
        selectingLanguage = true
        variant = LocalModelImport.variant
        mtp = "off"
        source = nil
        downloadFolder = nil
        resetStatus()
    }

    private func resetStatus() {
        phase = .idle
        downloadBytes = 0
        failure = nil
        finishing = false
        cancelling = false
    }

    func startDownload() {
        guard canChangeModel, source == nil, !installed, let profile else { return }
        let root = downloadRoot
        downloadBytes = 0
        phase = .downloading
        run { [self] id in
            let report: ModelDownload.Progress = { [weak self] bytes, _ in
                Task { @MainActor in
                    guard let self, self.attempt == id, self.phase == .downloading, !self.cancelling else { return }
                    self.downloadBytes = max(self.downloadBytes, bytes)
                }
            }
            try await Self.background {
                try await ModelDownload.install(profile, in: root, discardOnCancel: true, progress: report)
            }
            try Task.checkCancellation()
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
                    if let error = error as? ModelDownload.Failure { failure = error.message(in: strings) }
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

    private func finalize(profile: LocalModelImport.Profile, modelsRoot: URL, source: URL?) async throws {
        var importRoot: URL?
        var process: ServerProcess?
        var committed = false
        let fm = FileManager.default
        defer {
            if !committed, let importRoot { try? fm.removeItem(at: importRoot) }
        }
        do {
            phase = .checking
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
            var config = AppConfig.default
            config.selectedVariant = profile.variant
            config.modelDirs = [root.path]
            config.mtpByVariant[profile.variant] = requestedMTP
            let env = ProcessInfo.processInfo.environment
            config.port = env["SUMIRE_PORT"].flatMap(Int.init) ?? config.port
            let override = env["SUMIRE_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            let storedKey: String?
            if let override { storedKey = override }
            else {
                do { storedKey = try APIKeyGenerator.load() }
                catch APIKeyGenerator.KeychainError.itemNotFound { storedKey = nil }
            }
            let key = try storedKey ?? APIKeyGenerator.generateKey()
            let worker = ServerProcess(runtime: try PythonRuntime.resolve(), port: config.port)
            process = worker
            guard case .started = try worker.start(setupVariant: profile.variant, setupMTP: requestedMTP,
                                                   setupModelsRoot: root, setupAPIKey: key) else {
                throw NSError(domain: "sumire.setup", code: 1, userInfo: [NSLocalizedDescriptionKey:
                    String(localized: "setup.local.port_conflict", defaultValue: "The local API port is already in use.", bundle: strings)])
            }
            phase = .probing
            try await verify(process: worker, key: key, variant: profile.variant, mtp: requestedMTP)
            try Task.checkCancellation()
            if storedKey == nil { try APIKeyGenerator.store(key) }
            try config.save()
            AppLanguage.select(language)
            worker.completeSetup()
            committed = true
            onFinish?(config, worker)
        } catch {
            if let process {
                // Wait for worker shutdown even when the calling setup task is cancelled.
                await Task { @MainActor in await process.stop(timeout: 4) }.value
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
                    "model": variant, "max_tokens": 12, "temperature": 0,
                    "messages": [["role": "user", "content": "What is 1 + 1? Answer with only the number."]],
                ])
                let (result, reply) = try await session.data(for: chat)
                guard (reply as? HTTPURLResponse)?.statusCode == 200,
                      let object = try JSONSerialization.jsonObject(with: result) as? [String: Any],
                      let choices = object["choices"] as? [[String: Any]],
                      let message = choices.first?["message"] as? [String: Any],
                      let content = (message["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                      ["2", "2."].contains(content) else { throw verificationError }
                return
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        throw verificationError
    }
}
