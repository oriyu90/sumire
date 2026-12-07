import AppKit
import SwiftUI

@MainActor
final class WelcomeWindowController: NSObject, NSWindowDelegate {
    static let willCloseNotification = Notification.Name("SumireWelcomeWindowWillClose")

    private var window: NSWindow?
    private var session: SetupSession?
    private let services: AppServices
    private let reconfiguring: Bool
    private let didFinish: (AppConfig, ServerProcess?) -> Void

    init(services: AppServices, reconfiguring: Bool, didFinish: @escaping (AppConfig, ServerProcess?) -> Void) {
        self.services = services
        self.reconfiguring = reconfiguring
        self.didFinish = didFinish
    }

    func show() {
        let session = SetupSession(configured: !reconfiguring && AppConfig.hasExistingConfig,
                                   priorConfig: reconfiguring ? services.config : nil,
                                   priorWorker: reconfiguring ? services.server : nil,
                                   launchAtLogin: LoginLaunch.status.requested)
        session.onResume = { [weak self] in
            guard let self else { return }
            self.didFinish(self.services.config, nil)
            self.window?.close()
        }
        session.onFinish = { [weak self, weak session] config, process in
            guard let self else { return }
            let strings = session?.strings ?? AppLanguage.current.bundle
            var loginNotice: (String, Bool)?
            if let requested = session?.launchAtLoginChange {
                do {
                    try LoginLaunch.apply(requested)
                    if LoginLaunch.status == .needsApproval {
                        loginNotice = (LoginLaunch.notice(.needsApproval, in: strings), true)
                    }
                } catch {
                    loginNotice = (startupText(strings, "login.failed", "Could not change the login item. Check Login Items in System Settings or try again from sumire Settings."), true)
                }
            }
            self.services.updateConfig(config)
            self.services.bind(server: process)
            self.didFinish(config, process)
            self.window?.close()
            if let (message, offerSettings) = loginNotice {
                LoginLaunch.showSetupNotice(message, offerSettings: offerSettings, in: strings)
            }
        }
        session.onClose = { [weak self] in self?.window?.close() }
        self.session = session
        let visibleFrame = NSScreen.main?.visibleFrame.size ?? NSSize(width: 864, height: 688)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0,
                                                  width: min(864, visibleFrame.width - 32),
                                                  height: min(624, visibleFrame.height - 64)),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.contentMinSize = NSSize(width: 704, height: 464)
        window.contentView = NSHostingView(rootView: StartupSetupFlow(session: session, chooseFolder: { [weak self] in
            self?.chooseFolder()
        }))
        window.delegate = self
        window.title = ProductIdentity.displayName
        window.titlebarSeparatorStyle = .line
        window.isReleasedWhenClosed = false
        window.center()
        self.window = window
        bringToFront()
    }

    func bringToFront() {
        window?.makeKeyAndOrderFront(nil)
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

    func prepareForTermination() async {
        guard let session else { return }
        session.cancel(close: true)
        await session.waitForOperation()
    }

    private func cancelIfOwning(_ sender: NSWindow) -> Bool {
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
        HStack(spacing: 0) {
            if !session.configured {
                stepRail
                Divider()
            }
            VStack(spacing: 0) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        pageHeading
                        page
                    }
                    .frame(maxWidth: 640, alignment: .leading)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(maxWidth: .infinity)
                }
                .id(session.step)
                Divider()
                VStack(alignment: .leading, spacing: 12) {
                    status
                    footer
                }
                .frame(maxWidth: 640)
                .padding(.horizontal, 24)
                .padding(.vertical, 12)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(minWidth: 704, minHeight: 464)
    }

    /// Pages the user actually walks through. Reconfiguration starts at the
    /// model page, so the language page is not part of that count.
    private var visibleSteps: [SetupSession.Step] {
        session.reconfiguring ? SetupSession.Step.allCases.filter { $0 != .language } : SetupSession.Step.allCases
    }

    private var stepPosition: Int { visibleSteps.firstIndex(of: session.step) ?? 0 }

    private func stepLabel(_ step: SetupSession.Step) -> (title: String, icon: String) {
        switch step {
        case .language: (text("setup.language.picker", "Language"), "globe")
        case .model: (text("setup.wizard.model", "Model"), "shippingbox")
        case .generation: (text("setup.wizard.generation", "Generation"), "slider.horizontal.3")
        case .memory: (text("setup.tuning.cache", "Memory and caches"), "memorychip")
        case .context: (text("setup.tuning.prefill", "Prefill and context"), "text.alignleft")
        case .queue: (text("setup.tuning.queue", "Concurrency and queue"), "hourglass")
        case .startup: (text("setup.wizard.startup", "Startup"), "power")
        case .connection: (text("setup.wizard.connection", "Local API connection"), "network")
        case .review: (text("setup.design.review", "Review"), "checklist")
        }
    }

    // A read-only map, not a second navigation system. Back and Continue are
    // the only ways to move, so page validation cannot be skipped.
    private var stepRail: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(session.reconfiguring ? text("setup.design.reconfigure", "Model setup")
                         : text("setup.design.title", "Set Up sumire"))
                        .font(.headline)
                        .accessibilityAddTraits(.isHeader)
                    Text(String(format: text("setup.design.position", "Step %1$lld of %2$lld"),
                                Int64(stepPosition + 1), Int64(visibleSteps.count)))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 8)
                VStack(alignment: .leading, spacing: 4) {
                    ForEach(visibleSteps, id: \.self) { step in
                        stepRow(step)
                    }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 20)
        }
        .frame(width: 196)
        .background(.regularMaterial)
    }

    private func stepRow(_ step: SetupSession.Step) -> some View {
        let item = stepLabel(step)
        let current = step == session.step
        let complete = step.rawValue < session.step.rawValue
        return HStack(spacing: 8) {
            Image(systemName: item.icon)
                .foregroundStyle(current ? Color.accentColor : Color.secondary)
                .frame(width: 16)
            Text(item.title)
                .fontWeight(current ? .semibold : .regular)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            if complete {
                Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            }
        }
        .padding(8)
        .background {
            if current {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color(nsColor: .unemphasizedSelectedContentBackgroundColor))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(item.title)
        .accessibilityValue(current ? text("setup.design.current", "Current step")
                            : complete ? text("setup.design.done", "Completed") : "")
    }

    private var pageHeading: some View {
        let item = stepLabel(session.step)
        let title = switch session.step {
        case .language: text("setup.language.title", "Choose a Language")
        case .model: text("setup.local.title", "Choose a Model")
        case .review: text("setup.wizard.review", "Review Your Setup")
        default: item.title
        }
        return VStack(alignment: .leading, spacing: 8) {
            Image(systemName: item.icon)
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)
            Text(title)
                .font(.title.bold())
                .accessibilityAddTraits(.isHeader)
        }
    }

    @ViewBuilder private var page: some View {
        switch session.step {
        case .language: languageStep
        case .model: modelStep
        case .generation: GenerationTuningPage(session: session)
        case .memory: MemoryTuningPage(session: session)
        case .context: ContextTuningPage(session: session)
        case .queue: QueueTuningPage(session: session)
        case .startup: startupStep
        case .connection: connectionStep
        case .review: reviewStep
        }
    }

    private var languageStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "setup.language.detail", defaultValue: "Choose the language for sumire.", bundle: strings))
                .foregroundStyle(.secondary)
            Picker(String(localized: "setup.language.picker", defaultValue: "Language", bundle: strings), selection: $session.language) {
                ForEach(AppLanguage.allCases) { item in Text(item.nativeName).tag(item) }
            }
            .pickerStyle(.radioGroup)
        }
    }

    private var modelStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(String(localized: "setup.folder.detail", defaultValue: "Choose a folder with an existing model, or a download location for the selected model.", bundle: strings))
                .foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                Picker(String(localized: "setup.model.variant", defaultValue: "Qwen4-35B-A3B Uncensored", bundle: strings), selection: Binding(
                    get: { session.variant }, set: session.selectVariant
                )) {
                    ForEach(session.availableVariants, id: \.self) { variant in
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
                LabeledContent(locationLabel) {
                    Text(modelPath).lineLimit(2).truncationMode(.middle).help(modelPath)
                }
                .foregroundStyle(.secondary)
            }
            .disabled(!session.canChangeModel)
            if session.folderProblem {
                Label(text("setup.tuning.folder_error", "The selected folder could not be checked. Select another folder or check its permissions."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            } else if session.source != nil || session.installed {
                Label(text("setup.tuning.found", "A compatible model was found. No download is needed."), systemImage: "checkmark.circle")
                    .foregroundStyle(.secondary)
            } else if session.phase == .downloading {
                Text(text("setup.wizard.model_locked", "The model and location are fixed while this download is running. You can still move between other steps."))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var startupTitle: String {
        startupText(strings, "worker.title", "Start the local service when sumire opens")
    }

    private var startupStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 8) {
                Toggle(startupText(strings, "login.title", "Open sumire at Mac login"), isOn: $session.launchAtLogin)
                    .disabled(!LoginLaunch.available)
                Text(LoginLaunch.available
                     ? startupText(strings, "login.guide", "Optional. This opens the menu bar app when you sign in to the Mac. macOS may ask you to approve it.")
                     : LoginLaunch.notice(.unavailable, in: strings))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                Toggle(startupTitle, isOn: $session.autoStart)
                Text(startupText(strings, "worker.guide", "Keep this on if you want the API to be ready automatically whenever sumire opens. Turn it off to start the service from the menu bar yourself. Setup will test the service once either way."))
                    .foregroundStyle(.secondary)
            }
            .padding(.bottom, 4)
            Divider()
            ModelIdleControls(text: $session.idleMinutesText, strings: strings)
        }
    }

    private var connectionStep: some View {
        VStack(alignment: .leading, spacing: 16) {
            Toggle(text("setup.tuning.lan", "Allow API access from the local network"), isOn: $session.lan)
                .disabled(session.hostOverride != nil)
            if session.lan {
                Label(text("setup.tuning.lan_warning", "Binds to all IPv4 interfaces. API traffic and credentials are not encrypted. Use only on a trusted network; do not forward this port to the internet."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
            if session.hostOverride != nil {
                Text(text("setup.tuning.host_override", "The launch environment overrides the bind address.")).foregroundStyle(.secondary)
            }
            if session.keyIsOverridden {
                Text(text("setup.tuning.key_override", "The launch environment provides the API key.")).foregroundStyle(.secondary)
            } else {
                Picker(text("setup.tuning.key", "API key"), selection: $session.keyChoice) {
                    Text(keyChoiceLabel(.keepOrGenerate)).tag(SetupSession.KeyChoice.keepOrGenerate)
                    Text(keyChoiceLabel(.generate)).tag(SetupSession.KeyChoice.generate)
                    Text(keyChoiceLabel(.custom)).tag(SetupSession.KeyChoice.custom)
                }
                if session.keyChoice == .custom {
                    SecureField(text("setup.tuning.key_custom", "Use a key I supply"), text: $session.customKey)
                        .textFieldStyle(.roundedBorder)
                    Text(text("setup.tuning.key_requirements", "Use 32–256 printable ASCII characters without spaces. Choose a strong random key."))
                        .font(.callout).foregroundStyle(session.validCustomKey ? Color.secondary : Color.red)
                }
                Text(text("setup.tuning.key_detail", "The API always requires a key. It is stored in Keychain and can be copied in Settings → Connection after setup."))
                    .foregroundStyle(.secondary)
            }
            Divider()
            LabeledContent(text("setup.wizard.port", "API port")) {
                HStack(spacing: 8) {
                    TextField(text("setup.wizard.port", "API port"), text: $session.portText)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder).monospacedDigit()
                        .disabled(session.portOverride != nil)
                        .frame(width: 104)
                    if session.portOverride == nil {
                        Button(text("setup.wizard.default_port", "Use Default Port"), action: session.resetPort)
                    }
                }
            }
            Text(startupText(strings, "port.guide", "The port is the number other apps use to find sumire on your Mac. Keep 8124 unless it is already in use. Choose a free number from 1,024 to 65,535 if you need to change it."))
                .font(.callout).foregroundStyle(.secondary)
            if session.portOverride != nil {
                Text(text("setup.wizard.port_override", "The launch environment overrides the port."))
                    .foregroundStyle(.secondary)
            }
            if session.port == nil {
                Label(String(localized: "settings.connection.invalid_port", defaultValue: "Enter a port from 1024 to 65535.", bundle: strings), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            } else if session.portInUse {
                Label(String(localized: "setup.local.port_conflict", defaultValue: "The local API port is already in use.", bundle: strings), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            } else if let url = session.apiURL {
                Text(url.absoluteString).textSelection(.enabled).font(.system(.body, design: .monospaced))
                if session.lan {
                    Text(text("setup.tuning.lan_endpoint", "On another device, replace 127.0.0.1 with this Mac’s LAN IP address."))
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func keyChoiceLabel(_ choice: SetupSession.KeyChoice) -> String {
        switch choice {
        case .keepOrGenerate: text("setup.tuning.key_keep", "Keep existing or generate automatically")
        case .generate: text("setup.tuning.key_new", "Generate a new key")
        case .custom: text("setup.tuning.key_custom", "Use a key I supply")
        }
    }

    private var reviewStep: some View {
        let options = session.tuning
        return VStack(alignment: .leading, spacing: 12) {
            Text(text("setup.wizard.review_detail", "Your choices are saved only after the model passes a local generation test."))
                .foregroundStyle(.secondary)
            if session.reconfiguring {
                Text(text("setup.wizard.switch_detail", "The current model stays available during download. It stops briefly when sumire tests the new settings."))
                    .foregroundStyle(.secondary)
            }
            if !session.validTuning {
                Label(text("setup.tuning.invalid", "Check the ranges and leave room for the prompt in the context limit."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            reviewGroup(text("setup.wizard.model", "Model")) {
                Text(session.modelLabel).font(.headline)
                LabeledContent(locationLabel) { Text(modelPath).lineLimit(2).truncationMode(.middle).help(modelPath) }
            }
            reviewGroup(text("setup.design.runtime", "Generation and Memory")) {
                LabeledContent(setupMTPTitle(strings), value: setupMTPModeLabel(strings, session.mtp))
                LabeledContent(text("setup.tuning.sampling", "Generated text defaults")) {
                    Text("T \(options.generation.temperature.formatted()) · P \(options.generation.top_p.formatted()) · K \(options.generation.top_k) · RP \(options.generation.repetition_penalty.formatted()) · \(options.generation.max_tokens) tok")
                }
                LabeledContent(text("setup.tuning.ngram", "Keep Qwen4 N-gram in RAM"), value: options.cache.ngram_in_ram ? "RAM" : "mmap")
                LabeledContent(text("setup.tuning.cache", "Memory and caches"), value: "Hot: \(session.mtp == "off" && options.cache.hot_cache_enabled ? "\(options.cache.hot_cache_mib) MiB" : "OFF") · SSD: \(session.mtp == "off" && options.cache.ssd_cache_enabled ? "\(options.cache.ssd_cache_gib) GiB" : "OFF")")
                LabeledContent(text("setup.tuning.context", "Total context (tokens)"), value: options.context.max_total_tokens.formatted())
                LabeledContent(text("setup.tuning.chunk", "Prefill chunk (tokens)"), value: options.context.prefill_step_size.formatted())
                LabeledContent(text("setup.tuning.queue", "Concurrency and queue"), value: "\(session.mtp == "on" ? 1 : options.admission.max_active_requests) + \(options.admission.max_waiting_requests) · \(options.admission.queue_timeout_seconds) s")
            }
            reviewGroup(text("setup.wizard.startup", "Startup")) {
                LabeledContent(startupText(strings, "login.title", "Open sumire at Mac login"), value: session.launchAtLogin ? "ON" : "OFF")
                LabeledContent(startupTitle, value: session.autoStart ? "ON" : "OFF")
                if let minutes = session.idleMinutes {
                    LabeledContent(startupText(strings, "idle.label", "Unload after (minutes)"),
                                   value: minutes == 0 ? startupText(strings, "idle.always", "Keep in memory") : minutes.formatted())
                }
            }
            reviewGroup(text("setup.wizard.connection", "Local API Connection")) {
                LabeledContent(text("setup.tuning.lan", "Allow API access from the local network"), value: session.lan ? "ON" : "OFF")
                LabeledContent(text("setup.tuning.key", "API key"), value: session.keyIsOverridden
                    ? text("setup.tuning.key_override_short", "Provided by launch environment") : keyChoiceLabel(session.keyChoice))
                if let url = session.apiURL {
                    LabeledContent(text("setup.design.endpoint", "API address"), value: url.absoluteString)
                }
            }
        }
    }

    private func reviewGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8, content: content)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 4)
        } label: {
            Text(title).font(.headline).accessibilityAddTraits(.isHeader)
        }
    }

    private var modelPath: String { (session.source ?? session.downloadRoot).path }
    private var locationLabel: String {
        session.source == nil
            ? String(localized: "setup.folder.destination", defaultValue: "Download location", bundle: strings)
            : String(localized: "setup.folder.existing", defaultValue: "Use existing model in place", bundle: strings)
    }

    private var footer: some View {
        HStack {
            if session.step != .language && !(session.reconfiguring && session.step == .model) {
                Button(String(localized: "setup.language.back", defaultValue: "Back", bundle: strings), action: session.back)
                    .disabled(!session.canGoBack)
            }
            Spacer(minLength: 8)
            Button(String(localized: "welcome.cancel", defaultValue: "Cancel", bundle: strings), role: .cancel) {
                session.cancel(close: session.reconfiguring || (session.step == .language && session.phase == .idle && !session.downloadFailed))
            }
            .keyboardShortcut(.cancelAction)
            .disabled(session.cancelling)
            if session.step == .review {
                if session.finishing && session.phase == .downloading {
                    Button(text("setup.wizard.edit", "Edit Choices"), action: session.editWhileWaiting)
                }
                Button(String(localized: "setup.finish", defaultValue: "Finish Setup", bundle: strings), action: session.finish)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.canFinish)
            } else {
                Button(nextTitle, action: session.next)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!session.canAdvance)
            }
        }
    }

    private var nextTitle: String {
        if session.step == .model, session.source == nil, !session.installed, session.phase != .downloading {
            return text("setup.wizard.download_next", "Download and Continue")
        }
        return String(localized: "setup.language.continue", defaultValue: "Continue", bundle: strings)
    }

    @ViewBuilder private var status: some View {
        if session.cancelling {
            ProgressView(String(localized: "setup.cancelling", defaultValue: "Cancelling setup…", bundle: strings)).controlSize(.small)
        } else if let failure = session.failure {
            HStack {
                Label(failure, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                if session.downloadFailed && !session.selectingLanguage {
                    Button(text("setup.wizard.retry", "Retry Download"), action: session.startDownload)
                }
            }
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
            ProgressView(text("setup.wizard.checking", "Checking model files…")).controlSize(.small)
        } else if session.phase == .probing {
            ProgressView(String(localized: "setup.local.probe", defaultValue: "Loading the model and testing local generation…", bundle: strings)).controlSize(.small)
        } else if session.phase == .ready || (session.step != .language && session.installed) {
            Label(text("setup.wizard.model_ready", "Model files are ready."), systemImage: "checkmark.circle").foregroundStyle(.secondary)
        }
    }

    private func text(_ key: String, _ fallback: String) -> String {
        strings.localizedString(forKey: key, value: fallback, table: nil)
    }

    private static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .decimal)
    }
}
