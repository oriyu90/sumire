import AppKit
import SwiftUI

@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    static let willCloseNotification = Notification.Name("SumireWelcomeWindowWillClose")

    private var window: NSWindow?
    private var session: SetupSession?
    private let services: AppServices
    private let didFinish: (AppConfig, ServerProcess?) -> Void

    init(services: AppServices, didFinish: @escaping (AppConfig, ServerProcess?) -> Void) {
        self.services = services
        self.didFinish = didFinish
    }

    func show() {
        let session = SetupSession(configured: AppConfig.hasExistingConfig)
        session.onResume = { [weak self] in
            guard let self else { return }
            self.didFinish(self.services.config, nil)
            self.window?.close()
        }
        session.onFinish = { [weak self] config, process in
            guard let self else { return }
            self.services.updateConfig(config)
            self.services.bind(server: process)
            self.didFinish(config, process)
            self.window?.close()
        }
        session.onClose = { [weak self] in self?.window?.close() }
        self.session = session
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 432),
                              styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.contentView = NSHostingView(rootView: StartupSetupFlow(session: session, chooseFolder: { [weak self] in
            self?.chooseFolder()
        }))
        window.delegate = self
        window.title = ProductIdentity.displayName
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    private func chooseFolder() {
        guard let window, let session else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = String(localized: "setup.folder.choose_prompt", defaultValue: "Choose", bundle: session.strings)
        panel.beginSheetModal(for: window) { [weak session] response in
            if response == .OK, let url = panel.url { session?.selectFolder(url) }
        }
    }

    func cancelIfOwning(_ sender: NSWindow) -> Bool {
        guard sender === window, let session else { return false }
        session.cancel(close: true)
        return true
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !cancelIfOwning(sender) }

    func windowWillClose(_ notification: Notification) {
        window = nil
        session = nil
        NotificationCenter.default.post(name: Self.willCloseNotification, object: nil)
    }
}

private struct StartupSetupFlow: View {
    @Bindable var session: SetupSession
    let chooseFolder: () -> Void

    private var strings: Bundle { session.strings }

    var body: some View {
        Group {
            if session.selectingLanguage { languageStep } else { modelStep }
        }
        .padding(24)
        .frame(width: 600, height: 432)
    }

    private var languageStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(String(localized: "setup.language.title", defaultValue: "Choose a language", bundle: strings), systemImage: "globe")
                .font(.title2.bold())
            Text(String(localized: "setup.language.detail", defaultValue: "Choose the language for sumire.", bundle: strings))
                .foregroundStyle(.secondary)
            Picker(String(localized: "setup.language.picker", defaultValue: "Language", bundle: strings), selection: $session.language) {
                ForEach(AppLanguage.allCases) { item in Text(item.nativeName).tag(item) }
            }
            .pickerStyle(.radioGroup)
            Spacer()
            HStack {
                Spacer()
                Button(String(localized: "welcome.cancel", defaultValue: "Cancel", bundle: strings), role: .cancel) { session.cancel(close: true) }
                    .keyboardShortcut(.cancelAction)
                Button(String(localized: "setup.language.continue", defaultValue: "Continue", bundle: strings), action: session.continueFromLanguage)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Label(String(localized: "setup.local.title", defaultValue: "Set up sumire", bundle: strings), systemImage: "shippingbox")
                .font(.title2.bold())
            Text(String(localized: "setup.folder.detail", defaultValue: "Choose a folder with an existing model, or download the selected model into an empty folder. You can continue setup while it downloads.", bundle: strings))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Picker(String(localized: "setup.model.variant", defaultValue: "Qwen4-35B-A3B Uncensored", bundle: strings), selection: Binding(
                    get: { session.variant }, set: session.selectVariant
                )) {
                    ForEach(LocalModelImport.supportedVariants, id: \.self) { variant in
                        let bytes = (try? LocalModelImport.bundledProfile(variant: variant))?.downloadBytes
                        let label = LocalModelImport.modelName(variant)
                        Text(bytes.map { "\(label) — \(Self.size($0))" } ?? label).tag(variant)
                    }
                }
                HStack {
                    Button(String(localized: "setup.folder.choose", defaultValue: "Choose Model Folder…", bundle: strings), action: chooseFolder)
                    if session.source != nil || session.downloadFolder != nil {
                        Button(String(localized: "setup.folder.default", defaultValue: "Use Default Location", bundle: strings), action: session.useDefaultFolder)
                    }
                }
                let locationLabel = session.source == nil
                    ? String(localized: "setup.folder.destination", defaultValue: "Download location", bundle: strings)
                    : String(localized: "setup.folder.existing", defaultValue: "Use existing model in place", bundle: strings)
                let path = (session.source ?? session.downloadRoot).path
                LabeledContent(locationLabel) {
                    Text(path).lineLimit(1).truncationMode(.middle).help(path)
                }
                .foregroundStyle(.secondary)
            }
            .disabled(!session.canChangeModel)
            Divider()
            Picker(String(localized: "settings.generation.mtp", defaultValue: "MTP (Multi-Token Prediction)", bundle: strings), selection: $session.mtp) {
                Text(String(localized: "settings.generation.mtp_off", defaultValue: "OFF — standard generation", bundle: strings)).tag("off")
                Text(String(localized: "settings.generation.mtp_on", defaultValue: "ON — use model MTP head", bundle: strings)).tag("on")
            }
            .disabled(session.finishing || session.cancelling)
            status
            Spacer(minLength: 0)
            HStack {
                Button(String(localized: "setup.language.back", defaultValue: "Back", bundle: strings), action: session.back)
                    .disabled(!session.canChangeModel)
                Spacer()
                Button(String(localized: "welcome.cancel", defaultValue: "Cancel", bundle: strings), role: .cancel) { session.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .disabled(session.cancelling)
                if session.source == nil, !session.installed, session.phase == .idle {
                    Button(String(localized: "setup.folder.download", defaultValue: "Start Download", bundle: strings), action: session.startDownload)
                        .disabled(session.profile == nil || session.cancelling)
                }
                Button(String(localized: "setup.finish", defaultValue: "Finish Setup", bundle: strings), action: session.finish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.canFinish)
            }
        }
    }

    @ViewBuilder private var status: some View {
        if session.cancelling {
            ProgressView(String(localized: "setup.cancelling", defaultValue: "Cancelling setup…", bundle: strings)).controlSize(.small)
        } else if let failure = session.failure {
            Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        } else if session.phase == .downloading, let total = session.profile?.downloadBytes, total > 0 {
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: Double(session.downloadBytes), total: Double(total)) {
                    Text(String(localized: "setup.download.progress", defaultValue: "Downloading and verifying model files…", bundle: strings))
                } currentValueLabel: {
                    Text("\(Self.size(session.downloadBytes)) / \(Self.size(total))").monospacedDigit()
                }
                if session.finishing {
                    Text(String(localized: "setup.finish.waiting", defaultValue: "Setup will finish automatically after the download.", bundle: strings))
                        .foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
        } else if session.phase == .checking {
            ProgressView(String(localized: "setup.local.checking", defaultValue: "Checking the existing model without copying files…", bundle: strings)).controlSize(.small)
        } else if session.phase == .probing {
            ProgressView(String(localized: "setup.local.probe", defaultValue: "Loading the model and testing local generation…", bundle: strings)).controlSize(.small)
        } else if session.installed {
            Label(String(localized: "setup.folder.ready", defaultValue: "Model files found. Finish setup to verify and start sumire.", bundle: strings), systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }
}
