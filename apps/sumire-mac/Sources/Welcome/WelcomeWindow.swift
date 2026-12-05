// WelcomeWindow — first-run setup wizard (9 steps).
// Shows language, machine diagnostics, model selection, storage, memory/cache,
// generation/MTP, connection, download/verify, launch verification.

import AppKit
import Combine
import SwiftUI

final class WelcomeState: ObservableObject {
    @Published var config = AppConfig.default
    @Published var server: ServerProcess?
    @Published var currentStep = 0
}

final class WelcomeWindowController {
    static let willCloseNotification = Notification.Name("SumireWelcomeWindowWillClose")

    private var window: NSWindow?
    private let services: AppServices
    private let existingServer: ServerProcess?
    private let didFinish: (AppConfig, ServerProcess?) -> Void
    private let state = WelcomeState()

    init(services: AppServices, server: ServerProcess?, didFinish: @escaping (AppConfig, ServerProcess?) -> Void) {
        self.services = services
        self.existingServer = server
        self.didFinish = didFinish
    }

    func show() {
        let state = self.state
        let hosting = NSHostingView(rootView: WelcomeWizardView(
            config: Binding(get: { state.config }, set: { state.config = $0 }),
            server: Binding(get: { state.server }, set: { state.server = $0 }),
            currentStep: Binding(get: { state.currentStep }, set: { state.currentStep = $0 }),
            onFinish: { [weak self] finalConfig, finalServer in
                self?.didFinish(finalConfig, finalServer)
                self?.close()
            },
            onCancel: { [weak self] in
                self?.close()
            }
        ))
        hosting.frame = NSRect(x: 0, y: 0, width: 640, height: 520)

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.contentView = hosting
        window.title = "sumire"
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("WelcomeWindow")
        window.level = .floating
        self.window = window

        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func close() {
        window?.close()
        window = nil
        NotificationCenter.default.post(name: Self.willCloseNotification, object: nil)
    }
}

// MARK: - Wizard View

struct WelcomeWizardView: View {
    @Binding var config: AppConfig
    @Binding var server: ServerProcess?
    @Binding var currentStep: Int
    let onFinish: (AppConfig, ServerProcess?) -> Void
    let onCancel: () -> Void

    private let steps = WelcomeStep.allCases

    var body: some View {
        VStack(spacing: 0) {
            // Progress bar
            ProgressView(value: Double(currentStep + 1), total: Double(steps.count))
                .progressViewStyle(.linear)
                .padding(.horizontal, 24)
                .padding(.top, 16)

            // Step content
            Group {
                if steps.indices.contains(currentStep) {
                    steps[currentStep].view(config: $config, server: $server)
                }
            }
            .animation(.easeInOut(duration: 0.2), value: currentStep)

            // Navigation
            HStack {
                Button(String(localized: "welcome.back", defaultValue: "Back")) {
                    if currentStep > 0 { currentStep -= 1 }
                }
                .disabled(currentStep == 0)
                .keyboardShortcut("[", modifiers: .command)

                Spacer()

                if currentStep == steps.count - 1 {
                    Button(String(localized: "welcome.finish", defaultValue: "Finish")) {
                        onFinish(config, server)
                    }
                    .buttonStyle(SumireButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                } else {
                    Button(String(localized: "welcome.next", defaultValue: "Next")) {
                        if currentStep < steps.count - 1 { currentStep += 1 }
                    }
                    .buttonStyle(SumireButtonStyle(prominent: true))
                    .keyboardShortcut("]", modifiers: .command)
                }

                Button(String(localized: "welcome.cancel", defaultValue: "Cancel"), role: .cancel) {
                    onCancel()
                }
            }
            .padding(24)
        }
        .frame(width: 640, height: 520)
    }
}

// MARK: - Steps

enum WelcomeStep: String, CaseIterable, Identifiable {
    case language = "language"
    case diagnostics = "diagnostics"
    case model = "model"
    case storage = "storage"
    case memory = "memory"
    case generation = "generation"
    case connection = "connection"
    case download = "download"
    case verify = "verify"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .language: return String(localized: "welcome.step.language", defaultValue: "Language")
        case .diagnostics: return String(localized: "welcome.step.diagnostics", defaultValue: "Machine Diagnostics")
        case .model: return String(localized: "welcome.step.model", defaultValue: "Model Selection")
        case .storage: return String(localized: "welcome.step.storage", defaultValue: "Storage Locations")
        case .memory: return String(localized: "welcome.step.memory", defaultValue: "Memory & Cache")
        case .generation: return String(localized: "welcome.step.generation", defaultValue: "Generation & MTP")
        case .connection: return String(localized: "welcome.step.connection", defaultValue: "Connection")
        case .download: return String(localized: "welcome.step.download", defaultValue: "Download & Verify")
        case .verify: return String(localized: "welcome.step.verify", defaultValue: "Launch Verification")
        }
    }

    var systemImage: String {
        switch self {
        case .language: return "globe"
        case .diagnostics: return "cpu"
        case .model: return "shippingbox"
        case .storage: return "externaldrive"
        case .memory: return "memorychip"
        case .generation: return "text.bubble"
        case .connection: return "network"
        case .download: return "arrow.down.circle"
        case .verify: return "checkmark.circle"
        }
    }

    @ViewBuilder
    func view(config: Binding<AppConfig>, server: Binding<ServerProcess?>) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Image(systemName: systemImage)
                        .font(.title2)
                        .foregroundStyle(Color.accentColor)
                    Text(title)
                        .font(.title2.bold())
                    Spacer()
                }

                Divider()

                content(config: config, server: server)

                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func content(config: Binding<AppConfig>, server: Binding<ServerProcess?>) -> some View {
        switch self {
        case .language:
            LanguageStepView(config: config)
        case .diagnostics:
            DiagnosticsStepView(config: config)
        case .model:
            ModelStepView(config: config)
        case .storage:
            StorageStepView(config: config)
        case .memory:
            MemoryStepView(config: config)
        case .generation:
            GenerationStepView(config: config)
        case .connection:
            ConnectionStepView(config: config)
        case .download:
            DownloadStepView(config: config, server: server)
        case .verify:
            VerifyStepView(config: config, server: server)
        }
    }
}

// MARK: - Step Views (Stubs)

struct LanguageStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.language.desc", defaultValue: "Select your preferred language. This applies to all sumire interfaces."))
                .foregroundStyle(.secondary)

            Picker(String(localized: "welcome.language.select", defaultValue: "Language"), selection: .constant("ja")) {
                Text("日本語").tag("ja")
                Text("English").tag("en")
                Text("中文 (简体)").tag("zh-Hans")
                Text("中文 (繁體)").tag("zh-Hant")
                Text("Português (Brasil)").tag("pt-BR")
                Text("Português (Portugal)").tag("pt-PT")
            }
            .pickerStyle(.radioGroup)
        }
    }
}

struct DiagnosticsStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.diagnostics.desc", defaultValue: "Verifying your Mac meets the requirements for running sumire."))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 8) {
                DiagnosticRow(label: "Chip", value: "Apple M1 Max", status: .ok)
                DiagnosticRow(label: "Memory", value: "64 GB", status: .ok)
                DiagnosticRow(label: "macOS", value: "15.0+", status: .ok)
                DiagnosticRow(label: "Metal", value: "Supported", status: .ok)
                DiagnosticRow(label: "Free Space", value: "120 GB", status: .ok)
            }
        }
    }
}

struct DiagnosticRow: View {
    let label: String
    let value: String
    let status: Status

    enum Status { case ok, warning, fail }

    var body: some View {
        HStack {
            Text(label)
                .foregroundStyle(.secondary)
                .frame(width: 100, alignment: .leading)
            Text(value)
            Spacer()
            Image(systemName: statusIcon)
                .foregroundStyle(statusColor)
        }
    }

    var statusIcon: String {
        switch status { case .ok: return "checkmark.circle.fill"; case .warning: return "exclamationmark.triangle.fill"; case .fail: return "xmark.circle.fill" }
    }
    var statusColor: Color {
        switch status { case .ok: return .green; case .warning: return .orange; case .fail: return .red }
    }
}

struct ModelStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.model.desc", defaultValue: "Choose which model variant to use. Both are Qwen4-35B-A3B with MTP heads."))
                .foregroundStyle(.secondary)

            VStack(spacing: 12) {
                ModelOptionCard(
                    id: "oq4e",
                    name: "Qwen4-35B-A3B oQ4e-mtp",
                    size: "33 GB",
                    quantization: "4-bit affine, group 64",
                    mtp: true,
                    recommended: true,
                    selected: config.selectedVariant == "oq4e"
                ) { config.selectedVariant = "oq4e" }

                ModelOptionCard(
                    id: "oq2_5e",
                    name: "Qwen4-35B-A3B oQ2.5e-mtp",
                    size: "26 GB",
                    quantization: "2.5-bit mixed precision",
                    mtp: true,
                    recommended: false,
                    selected: config.selectedVariant == "oq2_5e"
                ) { config.selectedVariant = "oq2_5e" }
            }
        }
    }
}

struct ModelOptionCard: View {
    let id: String
    let name: String
    let size: String
    let quantization: String
    let mtp: Bool
    let recommended: Bool
    let selected: Bool
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(spacing: 16) {
                Image(systemName: selected ? "largecircle.fill.circle" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(name).font(.headline)
                        if recommended {
                            Text(String(localized: "welcome.model.recommended", defaultValue: "Recommended"))
                                .font(.caption)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.15))
                                .foregroundStyle(Color.accentColor)
                                .clipShape(Capsule())
                        }
                    }
                    Text("Size: \(size) • \(quantization)").font(.caption).foregroundStyle(.secondary)
                    if mtp {
                        Text(String(localized: "welcome.model.mtp_included", defaultValue: "Includes MTP head")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
            }
            .padding(16)
            .background(selected ? Color.accentColor.opacity(0.08) : Color(NSColor.controlBackgroundColor))
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(selected ? Color.accentColor : Color(NSColor.separatorColor), lineWidth: selected ? 2 : 1)
            )
        }
        .buttonStyle(.plain)
    }
}

struct StorageStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.storage.desc", defaultValue: "Configure where models, N-gram data, and caches are stored. All paths are within sumire's private Application Support and Caches directories."))
                .foregroundStyle(.secondary)

            VStack(spacing: 12) {
                StoragePathRow(label: "Models", path: "~/Library/Application Support/sumire/Models", editable: true)
                StoragePathRow(label: "N-gram", path: "~/Library/Application Support/sumire/Ngram", editable: true)
                StoragePathRow(label: "SSD Cache", path: "~/Library/Caches/sumire/Prefix", editable: true)
                StoragePathRow(label: "Download Cache", path: "~/Library/Caches/sumire/Download", editable: false)
                StoragePathRow(label: "HF Cache", path: "~/Library/Caches/sumire/HuggingFace", editable: false)
            }
        }
    }
}

struct StoragePathRow: View {
    let label: String
    let path: String
    let editable: Bool

    var body: some View {
        HStack {
            Text(label).frame(width: 80, alignment: .leading).foregroundStyle(.secondary)
            Text(path).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
            Spacer()
            if editable {
                Button("Change") {}
            } else {
                Text(String(localized: "welcome.storage.fixed", defaultValue: "Fixed"))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
        }
        .padding(12)
        .background(Color(NSColor.controlBackgroundColor))
        .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

struct MemoryStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.memory.desc", defaultValue: "Configure memory usage. sumire runs entirely in unified memory — model weights, KV cache, and workspaces all share the same pool."))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                Picker("Policy", selection: .constant("reserve")) {
                    Text("Automatic — use as much as possible").tag("auto")
                    Text("Reserve for other apps (default: 16 GiB)").tag("reserve")
                    Text("Explicit limit").tag("explicit")
                }
                .pickerStyle(.radioGroup)

                HStack {
                    Text("Reserve for other apps:").frame(width: 200, alignment: .leading)
                    Stepper("16 GiB", value: .constant(16), in: 4...48, step: 4)
                }

                Divider()

                Text("Estimated peak memory breakdown:").font(.headline)
                MemoryBreakdownRow(label: "Model weights (active)", value: "28 GiB")
                MemoryBreakdownRow(label: "N-gram (SSD mmap)", value: "~2 GiB RAM")
                MemoryBreakdownRow(label: "KV cache (hot)", value: "4 GiB")
                MemoryBreakdownRow(label: "Prefill workspace", value: "2 GiB")
                MemoryBreakdownRow(label: "MLX buffers / Python", value: "3 GiB")
                Divider()
                MemoryBreakdownRow(label: "Total estimate", value: "39 GiB", bold: true)
            }
        }
    }
}

struct MemoryBreakdownRow: View {
    let label: String
    let value: String
    var bold: Bool = false

    var body: some View {
        HStack {
            Text(label).foregroundStyle(bold ? .primary : .secondary)
            Spacer()
            Text(value).font(bold ? .body.bold() : .body).foregroundStyle(bold ? .primary : .secondary)
        }
    }
}

struct GenerationStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.generation.desc", defaultValue: "Configure generation behavior. MTP (Multi-Token Prediction) uses the model's built-in draft head to predict multiple tokens per step."))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                Text("Context limit: 32,768 tokens").font(.body)
                Text("Default max output: 8,192 tokens").font(.body)
                Text("Concurrent requests: 1").font(.body)
                Text("Max waiting: 8").font(.body)

                Divider()

                VStack(alignment: .leading, spacing: 12) {
                    Text("MTP per variant:").font(.headline)

                    VStack(alignment: .leading, spacing: 8) {
                        MTPToggle(variant: "oQ4e-mtp", isOn: .constant(false))
                        MTPToggle(variant: "oQ2.5e-mtp", isOn: .constant(false))
                    }

                    Text(String(localized: "welcome.generation.mtp_note", defaultValue: "MTP ON adds draft/verify overhead. On M1 Max 64GB, OFF is recommended for both models."))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct MTPToggle: View {
    let variant: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading) {
                Text(variant).font(.body)
                Text(isOn ? "ON — use model MTP head" : "OFF — standard generation")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .toggleStyle(.switch)
    }
}

struct ConnectionStepView: View {
    @Binding var config: AppConfig
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.connection.desc", defaultValue: "Configure the local API endpoint. An API key will be generated and stored in Keychain."))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                LabeledContent("Host") { Text("127.0.0.1").font(.system(.body, design: .monospaced)) }
                LabeledContent("Port") { Text("8124").font(.system(.body, design: .monospaced)) }
                LabeledContent("API Key") { Text("•••••••••••••••• (generated on first start)").font(.system(.body, design: .monospaced)) }

                Toggle("Launch at login", isOn: .constant(true))
                Toggle("Auto-restart worker on crash", isOn: .constant(true))
            }
        }
    }
}

struct DownloadStepView: View {
    @Binding var config: AppConfig
    @Binding var server: ServerProcess?
    @State private var progress: Double = 0
    @State private var status = "Ready to download"

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.download.desc", defaultValue: "Download the selected model variant. Downloads are resumable and verified against SHA-256."))
                .foregroundStyle(.secondary)

            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text(config.selectedVariant == "oq4e" ? "oQ4e-mtp (33 GB)" : "oQ2.5e-mtp (26 GB)")
                        .font(.headline)
                    Spacer()
                    Text("\(Int(progress * 100))%").foregroundStyle(.secondary)
                }

                ProgressView(value: progress)
                    .frame(height: 8)

                Text(status).font(.caption).foregroundStyle(.secondary)

                HStack {
                    Button("Start Download") { startDownload() }
                        .buttonStyle(SumireButtonStyle(prominent: true))
                        .disabled(progress > 0 && progress < 1)
                    Button("Pause") {}.disabled(true)
                    Button("Cancel") {}.disabled(true)
                }
            }

            Text(String(localized: "welcome.download.note", defaultValue: "Uses Hugging Face hub. Downloads to sumire's private cache — no shared HF cache used."))
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    func startDownload() {
        status = "Downloading..."
        // Simulate progress
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { timer in
            if progress < 1.0 {
                progress += 0.1
            } else {
                timer.invalidate()
                status = "Download complete. Verifying..."
            }
        }
    }
}

struct VerifyStepView: View {
    @Binding var config: AppConfig
    @Binding var server: ServerProcess?
    @State private var checks: [(String, Bool)] = [
        ("Model files present", false),
        ("Config & index valid", false),
        ("Tokenizer loads", false),
        ("Metal kernels compatible", false),
        ("MTP head loads", false),
        ("KV cache works", false),
        ("Short probe generation", false),
    ]
    @State private var currentCheck = 0
    @State private var allPassed = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "welcome.verify.desc", defaultValue: "Running verification checks with the selected configuration."))
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                ForEach(checks.indices, id: \.self) { i in
                    HStack {
                        Image(systemName: checks[i].1 ? "checkmark.circle.fill" : (i == currentCheck ? "arrow.triangle.2.circlepath" : "circle"))
                            .foregroundStyle(checks[i].1 ? .green : (i == currentCheck ? .accentColor : .secondary))
                        Text(checks[i].0)
                        Spacer()
                    }
                    .padding(.vertical, 4)
                }
            }

            if allPassed {
                VStack(spacing: 12) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 48))
                        .foregroundStyle(.green)
                    Text(String(localized: "welcome.verify.success", defaultValue: "All checks passed. sumire is ready to use."))
                        .font(.headline)
                    Text("API: http://127.0.0.1:8124\nModel: \(config.selectedVariant)\nAPI Key: (in Keychain)")
                        .font(.system(.caption, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                .padding()
            } else {
                Text(String(localized: "welcome.verify.running", defaultValue: "Running checks..."))
                    .foregroundStyle(.secondary)
            }
        }
        .onAppear { runChecks() }
    }

    func runChecks() {
        // Simulate checks
        Timer.scheduledTimer(withTimeInterval: 0.8, repeats: true) { timer in
            if currentCheck < checks.count {
                checks[currentCheck].1 = true
                currentCheck += 1
            } else {
                timer.invalidate()
                allPassed = true
            }
        }
    }
}
