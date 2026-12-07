import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    static let willCloseNotification = Notification.Name("SumireWelcomeWindowWillClose")

    private var window: NSWindow?
    private let services: AppServices
    private let didFinish: (AppConfig, ServerProcess?) -> Void

    init(services: AppServices, server: ServerProcess?, didFinish: @escaping (AppConfig, ServerProcess?) -> Void) {
        self.services = services
        self.didFinish = didFinish
        super.init()
    }

    func show() {
        let view = LocalSetupView(onFinish: { [weak self] config, process in
            guard let self else { return }
            self.services.updateConfig(config)
            self.services.bind(server: process)
            self.didFinish(config, process)
            self.window?.close()
        }, onCancel: { [weak self] in self?.window?.close() })
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 396),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: view)
        window.delegate = self
        window.title = ProductIdentity.displayName
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        NotificationCenter.default.post(name: Self.willCloseNotification, object: nil)
    }
}

private struct LocalSetupView: View {
    @State private var variant = LocalModelImport.variant
    @State private var source: URL?
    @State private var downloadBytes: Int64?
    @State private var downloadID: UUID?
    @State private var mtp = "off"
    @State private var choosing = false
    @State private var task: Task<Void, Never>?
    @State private var stage: String?
    @State private var failure: String?

    let onFinish: (AppConfig, ServerProcess) -> Void
    let onCancel: () -> Void

    private var profile: LocalModelImport.Profile? { try? LocalModelImport.bundledProfile(variant: variant) }

    private var installed: Bool {
        guard let profile, let folder = try? LocalModelImport.destination(profile: profile, modelsRoot: SumirePaths.modelsDir) else { return false }
        return FileManager.default.fileExists(atPath: folder.path)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(String(localized: "setup.local.title", defaultValue: "Set up sumire"), systemImage: "shippingbox")
                .font(.title2.bold())
            Text(String(localized: "setup.download.detail", defaultValue: "Choose an official studio-rizi model to download from Hugging Face. No account or local model folder is required. Once installed, inference runs locally."))
                .foregroundStyle(.secondary)
            Picker(String(localized: "setup.model.variant", defaultValue: "Qwen4-35B-A3B Uncensored"), selection: $variant) {
                ForEach(LocalModelImport.supportedVariants, id: \.self) { selection in
                    let bytes = (try? LocalModelImport.bundledProfile(variant: selection))?.downloadBytes
                    let label = LocalModelImport.modelName(selection)
                    Text(bytes.map { "\(label) — \(Self.size($0))" } ?? label).tag(selection)
                }
            }
            .disabled(task != nil)
            .onChange(of: variant) { _, _ in source = nil; failure = nil }
            if !installed {
                HStack {
                    Button(String(localized: "setup.local.optional", defaultValue: "Use an Existing Model Folder…")) { choosing = true }
                    if let source {
                        Text(source.lastPathComponent).lineLimit(1).truncationMode(.middle)
                        Button(String(localized: "setup.download.use_official", defaultValue: "Use Download Instead")) { self.source = nil; failure = nil }
                    }
                }
                .disabled(task != nil)
            }
            Picker(String(localized: "settings.generation.mtp", defaultValue: "MTP (Multi-Token Prediction)"), selection: $mtp) {
                Text(String(localized: "settings.generation.mtp_off", defaultValue: "OFF — standard generation")).tag("off")
                Text(String(localized: "settings.generation.mtp_on", defaultValue: "ON — use model MTP head")).tag("on")
            }
            .disabled(task != nil)
            if let bytes = downloadBytes, let total = profile?.downloadBytes, total > 0 {
                ProgressView(value: Double(bytes), total: Double(total)) {
                    Text(String(localized: "setup.download.progress", defaultValue: "Downloading and verifying model files…"))
                } currentValueLabel: {
                    Text("\(Self.size(bytes)) / \(Self.size(total))").monospacedDigit()
                }
                .controlSize(.small)
            } else if let stage { ProgressView(stage).controlSize(.small) }
            if let failure { Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red) }
            Spacer()
            HStack {
                Spacer()
                Button(String(localized: "welcome.cancel", defaultValue: "Cancel"), role: .cancel) {
                    if let task { task.cancel() } else { onCancel() }
                }
                Button(source == nil && !installed
                       ? String(localized: "setup.download.start", defaultValue: "Download and Start")
                       : String(localized: "setup.local.start", defaultValue: "Verify and Start")) {
                    task = Task { await setup() }
                }
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .disabled(task != nil || profile == nil)
            }
        }
        .padding(24)
        .frame(width: 560, height: 396)
        .fileImporter(isPresented: $choosing, allowedContentTypes: [.folder]) { result in
            switch result {
            case .success(let url):
                source = url
                failure = nil
            case .failure(let error):
                failure = error.localizedDescription
            }
        }
        .onDisappear { task?.cancel() }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }

    @MainActor
    private func setup() async {
        var pending: ServerProcess?
        failure = nil
        defer { task = nil; stage = nil; downloadID = nil; downloadBytes = nil }
        do {
            let profile = try LocalModelImport.bundledProfile(variant: variant)
            let modelsRoot = SumirePaths.modelsDir
            let destination = try LocalModelImport.destination(profile: profile, modelsRoot: modelsRoot)
            if !FileManager.default.fileExists(atPath: destination.path) {
                if let source {
                    stage = String(localized: "setup.local.copying", defaultValue: "Copying and checking model files…")
                    let copy = Task.detached(priority: .userInitiated) {
                        let accessed = source.startAccessingSecurityScopedResource()
                        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
                        try LocalModelImport.copy(from: source, to: modelsRoot, profile: profile)
                    }
                    try await withTaskCancellationHandler { try await copy.value } onCancel: { copy.cancel() }
                } else {
                    let id = UUID()
                    downloadID = id
                    downloadBytes = 0
                    let report: ModelDownload.Progress = { bytes, _ in
                        Task { @MainActor in
                            guard downloadID == id else { return }
                            downloadBytes = max(downloadBytes ?? 0, bytes)
                        }
                    }
                    let install = Task.detached(priority: .userInitiated) {
                        try await ModelDownload.install(profile, in: modelsRoot, progress: report)
                    }
                    try await withTaskCancellationHandler { try await install.value } onCancel: { install.cancel() }
                    downloadID = nil
                    downloadBytes = nil
                }
            } else {
                try LocalModelImport.validate(destination, profile: profile)
            }
            try Task.checkCancellation()
            var config = AppConfig.default
            config.selectedVariant = profile.variant
            let requestedMTP = mtp
            config.mtpByVariant[profile.variant] = requestedMTP
            config.port = ProcessInfo.processInfo.environment["SUMIRE_PORT"].flatMap(Int.init) ?? config.port
            let key = try ProcessInfo.processInfo.environment["SUMIRE_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
                ?? APIKeyGenerator.getOrCreate()
            let process = ServerProcess(runtime: try PythonRuntime.resolve(), port: config.port)
            pending = process
            guard case .started = try process.start(setupVariant: profile.variant, setupMTP: requestedMTP) else { throw SetupError.portConflict }
            stage = String(localized: "setup.local.probe", defaultValue: "Loading the model and testing local generation…")
            try await verify(process: process, key: key, variant: profile.variant, mtp: requestedMTP)
            try Task.checkCancellation()
            try config.save()  // Persist only after a real authenticated inference succeeded.
            pending = nil
            onFinish(config, process)
        } catch {
            if let pending { await pending.stop(timeout: 4) }
            if !Task.isCancelled { failure = error.localizedDescription }
        }
    }

    private enum SetupError: LocalizedError {
        case portConflict, failed(String), verification
        var errorDescription: String? {
            switch self {
            case .portConflict: return String(localized: "setup.local.port_conflict", defaultValue: "The local API port is already in use.")
            case .failed(let reason): return reason
            case .verification: return String(localized: "setup.local.probe_failed", defaultValue: "Local text generation did not pass verification.")
            }
        }
    }

    @MainActor
    private func verify(process: ServerProcess, key: String, variant: String, mtp: String) async throws {
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let deadline = ContinuousClock.now + .seconds(150)
        guard let modelsURL = AppConfig.httpURL(host: process.host, port: process.port, path: "/v1/models"),
              let chatURL = AppConfig.httpURL(host: process.host, port: process.port, path: "/v1/chat/completions") else {
            throw SetupError.verification
        }
        var models = URLRequest(url: modelsURL, timeoutInterval: 2)
        models.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            if let error = process.modelLoadError { throw SetupError.failed(error) }
            if case .failed(let error) = process.state { throw SetupError.failed(error) }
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
                      ["2", "2."].contains(content) else { throw SetupError.verification }
                return
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        throw SetupError.verification
    }
}
