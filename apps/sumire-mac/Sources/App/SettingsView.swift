import AppKit
import SwiftUI

/// Only expose settings that the alpha actually reads or can apply.
struct SettingsView: View {
    @Environment(AppServices.self) private var services
    @State private var selection: SettingsSection? = .general
    @State private var language = AppLanguage.current
    @State private var portText = ""
    @State private var autoStart = true
    @State private var loginState = LoginLaunch.Status.off
    @State private var idleMinutesText = "0"
    @State private var showDockIcon = false
    @State private var effectiveMTP: String?
    @State private var modelIsIdleUnloaded = false
    @State private var cacheDraft = SetupTuning.Cache()
    @State private var contextText = ""
    @State private var modelLoadError: String?
    @State private var currentServerState: ServerProcess.State = .stopped
    @State private var feedback: String?
    @State private var failed = false

    private var navigation: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selection) { section in
                Label(section.title, systemImage: section.icon).tag(section)
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 192)
            .navigationTitle("sumire")
        } detail: {
            Form {
                switch selection ?? .general {
                case .general: languageOptions; startup
                case .startup: startup
                case .appearance: appearance
                case .model, .storage: model
                case .generation: generation; contextSettings; cacheSettings
                case .connection: connection
                case .diagnostics: diagnostics
                case .maintenance: maintenance
                }
                if let feedback {
                    Label(feedback, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(failed ? Color.red : Color.secondary)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .formStyle(.grouped)
            .disabled(services.changingModel)
            .navigationTitle((selection ?? .general).title)
        }
    }

    var body: some View {
        observedNavigation
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
                loginState = LoginLaunch.status
            }
            .onReceive(NotificationCenter.default.publisher(for: ServerProcess.stateDidChangeNotification)) { note in
                if note.object as? ServerProcess === services.server { syncServerState() }
            }
    }

    private var observedNavigation: some View {
        navigation
            .onAppear(perform: loadDrafts)
            .onChange(of: services.config, syncChangedConfig)
            .onChange(of: services.requestedSection) { _, section in
                if let section { selection = section; feedback = nil }
            }
            .onChange(of: selection) { _, _ in feedback = nil }
    }

    private func loadDrafts() {
        portText = String(services.config.port)
        autoStart = services.config.autoStartOnLaunch
        loginState = LoginLaunch.status
        idleMinutesText = String(services.config.modelIdleMinutes ?? 0)
        showDockIcon = MenubarMetricPrefs.showDockIcon
        syncServerState()
        cacheDraft = savedCache
        contextText = String(savedContext)
        selection = services.requestedSection ?? .general
    }

    private func syncChangedConfig(_ old: AppConfig, _ new: AppConfig) {
        if old.port != new.port { portText = String(new.port) }
        if old.autoStartOnLaunch != new.autoStartOnLaunch { autoStart = new.autoStartOnLaunch }
        if old.modelIdleMinutes != new.modelIdleMinutes { idleMinutesText = String(new.modelIdleMinutes ?? 0) }
        if old.setupTuning?.cache != new.setupTuning?.cache { cacheDraft = savedCache }
        if old.setupTuning?.context.max_total_tokens != new.setupTuning?.context.max_total_tokens {
            contextText = String(savedContext)
        }
    }

    private func syncServerState() {
        currentServerState = services.server?.state ?? .stopped
        effectiveMTP = services.server?.effectiveMTP
        modelLoadError = services.server?.modelLoadError
        modelIsIdleUnloaded = services.server?.modelIsIdleUnloaded == true
    }

    private var languageOptions: some View {
        let bundle = language.bundle
        return Section(String(localized: "setup.language.picker", defaultValue: "Language", bundle: bundle)) {
            Picker(String(localized: "setup.language.picker", defaultValue: "Language", bundle: bundle), selection: $language) {
                ForEach(AppLanguage.allCases) { item in Text(item.nativeName).tag(item) }
            }
            .onChange(of: language) { _, choice in AppLanguage.select(choice) }
            Text(String(localized: "settings.language.menu_restart", defaultValue: "Menu bar items use this language the next time sumire opens.", bundle: bundle))
                .foregroundStyle(.secondary)
        }
    }

    private var startup: some View {
        let strings = AppLanguage.current.bundle
        let idleMinutes = AppConfig.validatedIdleMinutes(idleMinutesText)
        return Section(String(localized: "settings.startup.launch", defaultValue: "Launch", bundle: strings)) {
            Toggle(startupText(strings, "login.title", "Open sumire at Mac login"), isOn: Binding(
                get: { loginState.requested }, set: { changeLoginLaunch($0, strings: strings) }))
                .disabled(loginState == .unavailable)
            Text(LoginLaunch.notice(loginState, in: strings))
                .foregroundStyle(.secondary)
            if loginState != .unavailable {
                Button(startupText(strings, "login.open_settings", "Open Login Items")) { LoginLaunch.openSettings() }
            }
            Toggle(startupText(strings, "worker.title", "Start the local service when sumire opens"), isOn: $autoStart)
                .onChange(of: autoStart) { _, value in
                    guard value != services.config.autoStartOnLaunch else { return }
                    var next = services.config
                    next.autoStartOnLaunch = value
                    if !save(next) { autoStart = services.config.autoStartOnLaunch }
                }
            Text(String(localized: "settings.startup.next_app_launch", defaultValue: "This applies at the next app launch. Use the menu bar to start or stop the worker now.", bundle: AppLanguage.current.bundle))
                .foregroundStyle(.secondary)
            ModelIdleControls(text: $idleMinutesText, strings: strings)
            Text(startupText(strings, "idle.next_worker", "Saved changes apply the next time the local service starts."))
                .foregroundStyle(.secondary)
            Button(startupText(strings, "idle.save", "Save Unload Time")) {
                guard let idleMinutes else { return }
                var next = services.config
                next.modelIdleMinutes = idleMinutes
                _ = save(next)
            }
            .disabled(idleMinutes == nil || idleMinutes == (services.config.modelIdleMinutes ?? 0))
        }
    }

    private func changeLoginLaunch(_ enabled: Bool, strings: Bundle) {
        do {
            try LoginLaunch.apply(enabled)
            failed = false
            feedback = nil
        } catch {
            failed = true
            feedback = startupText(strings, "login.failed", "Could not change the login item. Check Login Items in System Settings or try again from sumire Settings.")
        }
        loginState = LoginLaunch.status
    }

    private var appearance: some View {
        Section(String(localized: "settings.appearance.dock", defaultValue: "Dock Icon")) {
            Toggle(String(localized: "settings.appearance.show_dock_icon", defaultValue: "Show Dock icon when no window is open"), isOn: $showDockIcon)
                .onChange(of: showDockIcon) { _, value in MenubarMetricPrefs.showDockIcon = value }
        }
    }

    private var model: some View {
        Section(String(localized: "settings.model.variant", defaultValue: "Model Variant", bundle: AppLanguage.current.bundle)) {
            LabeledContent(String(localized: "settings.model.installed_variant", defaultValue: "Configured model", bundle: AppLanguage.current.bundle), value: "Qwen4-35B-A3B \(LocalModelImport.modelName(services.config.selectedVariant))")
            LabeledContent(String(localized: "settings.storage.models", defaultValue: "Models"), value: services.config.modelsRoot.path)
            Button(String(localized: "settings.storage.open", defaultValue: "Open in Finder")) {
                NSWorkspace.shared.open(services.config.modelsRoot)
            }
            .disabled(!FileManager.default.fileExists(atPath: services.config.modelsRoot.path))
            Button(AppLanguage.current.bundle.localizedString(forKey: "setup.tuning.reconfigure", value: "Change Model, Location or Setup Options…", table: nil)) {
                services.showModelSetup?()
            }
        }
    }

    private var generation: some View {
        Section(String(localized: "settings.generation.mtp", defaultValue: "MTP (Multi-Token Prediction)", bundle: AppLanguage.current.bundle)) {
            Picker(String(localized: "settings.generation.mtp_next", defaultValue: "Mode on next worker start", bundle: AppLanguage.current.bundle), selection: Binding(
                get: { nextMTPOn ? "on" : "off" },
                set: { mode in
                    var next = services.config
                    next.mtpByVariant[next.selectedVariant] = mode
                    if save(next) {
                        feedback = String(localized: "settings.generation.mtp_saved", defaultValue: "MTP setting saved. Restart the worker to apply it.", bundle: AppLanguage.current.bundle)
                    }
                }
            )) {
                Text(String(localized: "settings.generation.mtp_off", defaultValue: "OFF — standard generation", bundle: AppLanguage.current.bundle)).tag("off")
                Text(String(localized: "settings.generation.mtp_on", defaultValue: "ON — use model MTP head", bundle: AppLanguage.current.bundle)).tag("on")
            }
            LabeledContent(String(localized: "settings.generation.mtp_effective", defaultValue: "Active mode", bundle: AppLanguage.current.bundle),
                           value: effectiveMTP.map { $0.uppercased() } ?? "—")
            Text(String(localized: "settings.generation.mtp_alpha_hint", defaultValue: "OFF is recommended on M1 Max. ON is opt-in and uses the selected checkpoint’s embedded draft head.", bundle: AppLanguage.current.bundle))
                .foregroundStyle(.secondary)
        }
    }

    private var nextMTPOn: Bool { services.config.mtpByVariant[services.config.selectedVariant] == "on" }
    private var savedCache: SetupTuning.Cache { services.config.setupTuning?.cache ?? .init() }

    private var savedContext: Int { services.config.setupTuning?.context.max_total_tokens ?? SetupTuning.Context.recommended }

    private var contextSettings: some View {
        let strings = AppLanguage.current.bundle
        let current = services.config.setupTuning ?? SetupTuning()
        let range = SetupTuning.Context.minimum...SetupTuning.Context.modelMaximum
        let draft = Int(contextText.trimmingCharacters(in: .whitespacesAndNewlines))
        let valid = draft.map { range.contains($0) && $0 > current.generation.max_tokens } ?? false
        return Section(String(localized: "settings.context.title", defaultValue: "Context Window", bundle: strings)) {
            TextField(String(localized: "setup.tuning.context", defaultValue: "Total context (tokens)", bundle: strings), text: $contextText)
                .monospacedDigit()
            HStack {
                Button("64K (65,536)") { contextText = String(SetupTuning.Context.memorySaving) }
                Button("256K (262,144)") { contextText = String(SetupTuning.Context.recommended) }
                Button("1M (1,048,576)") { contextText = String(SetupTuning.Context.modelMaximum) }
            }
            Text(tuningCopy(strings, "setup.tuning.context_memory_saving", "Choose 64K if you want to limit very long requests to keep their memory use down."))
                .font(.callout).foregroundStyle(.secondary)
            Text(String(localized: "settings.context.hint", defaultValue: "Total includes the input and the reserved output. Long requests use more memory and take longer. Changes apply on the next worker start.", bundle: strings))
                .foregroundStyle(.secondary)
            if !valid {
                Label(String(localized: "settings.context.invalid", defaultValue: "Enter 2,048 to 1,048,576 tokens, greater than the configured output limit.", bundle: strings), systemImage: "exclamationmark.triangle")
            }
            Button(String(localized: "settings.context.save", defaultValue: "Save Context Limit", bundle: strings)) {
                guard valid, let draft else { return }
                var next = services.config
                var tuning = current
                tuning.context.max_total_tokens = draft
                next.setupTuning = tuning
                _ = save(next)
            }
            .disabled(!valid || draft == savedContext)
        }
    }

    private var cacheSettings: some View {
        let strings = AppLanguage.current.bundle
        return Section(String(localized: "settings.cache.title", defaultValue: "Prompt Caches", bundle: strings)) {
            PromptCacheControls(cache: $cacheDraft, mtpOn: nextMTPOn, strings: strings)
            if !nextMTPOn {
                Text(String(localized: "settings.cache.next_start", defaultValue: "Saved cache settings apply the next time the worker starts. They do not change the running worker.", bundle: strings))
                    .foregroundStyle(.secondary)
                Button(String(localized: "settings.cache.save", defaultValue: "Save Cache Settings", bundle: strings)) {
                    guard !nextMTPOn, cacheDraft.isValid else { return }
                    var next = services.config
                    var tuning = next.setupTuning ?? SetupTuning()
                    tuning.cache = cacheDraft
                    next.setupTuning = tuning
                    if save(next) {
                        feedback = String(localized: "settings.cache.saved", defaultValue: "Cache settings saved. They apply on the next worker start.", bundle: strings)
                    }
                }
                .disabled(cacheDraft == savedCache || !cacheDraft.isValid)
            }
        }
    }

    private var connection: some View {
        Section(String(localized: "settings.connection.api", defaultValue: "API")) {
            LabeledContent(String(localized: "settings.connection.host", defaultValue: "Host"), value: endpointHost)
            if let url = AppConfig.httpURL(host: endpointHost, port: endpointPort, path: "/v1") {
                LabeledContent(AppLanguage.current.bundle.localizedString(forKey: "setup.wizard.connection", value: "Local API Connection", table: nil)) {
                    Text(url.absoluteString).textSelection(.enabled)
                }
            }
            TextField(String(localized: "settings.connection.next_port", defaultValue: "Port on next worker start"), text: $portText)
                .monospacedDigit()
                .disabled(portOverridden)
            Text(startupText(AppLanguage.current.bundle, "port.guide", "The port is the number other apps use to find sumire on your Mac. Keep 8124 unless it is already in use. Choose a free number from 1,024 to 65,535 if you need to change it."))
                .font(.callout).foregroundStyle(.secondary)
            Button(String(localized: "settings.connection.save_port", defaultValue: "Save Port")) { savePort() }
                .disabled(portOverridden || portText == String(services.config.port))
            if portOverridden {
                Text(AppLanguage.current.bundle.localizedString(forKey: "setup.wizard.port_override", value: "The launch environment overrides the port.", table: nil))
                    .foregroundStyle(.secondary)
            }
            Button(String(localized: "menubar.item.copy_url", defaultValue: "Copy API URL")) {
                if let url = AppConfig.httpURL(host: endpointHost, port: endpointPort, path: "/v1") { copy(url.absoluteString) }
            }
            Button(String(localized: "menubar.item.copy_api_key", defaultValue: "Copy API Key")) {
                // Only resolve a Keychain value after explicit user action.
                let override = ProcessInfo.processInfo.environment["SUMIRE_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
                guard let key = override ?? (try? APIKeyGenerator.load()) ?? services.config.apiKey, !key.isEmpty else {
                    failed = true
                    feedback = String(localized: "settings.connection.key_unavailable", defaultValue: "No local API key is available.")
                    return
                }
                copy(key)
            }
        }
    }

    private var diagnostics: some View {
        Section(String(localized: "settings.diagnostics.current", defaultValue: "Current State", bundle: AppLanguage.current.bundle)) {
            LabeledContent(String(localized: "settings.diagnostics.worker", defaultValue: "Worker", bundle: AppLanguage.current.bundle), value: serverLabel)
            if let problem = modelLoadError {
                Label(problem, systemImage: "exclamationmark.triangle")
            }
            Button(String(localized: "settings.diagnostics.open_fault_log", defaultValue: "Reveal Fault Log", bundle: AppLanguage.current.bundle)) {
                NSWorkspace.shared.activateFileViewerSelecting([SumirePaths.serverLogURL])
            }
            .disabled(!FileManager.default.fileExists(atPath: SumirePaths.serverLogURL.path))
        }
    }

    private var maintenance: some View {
        Section(String(localized: "settings.maintenance.version", defaultValue: "Version")) {
            LabeledContent("sumire", value: ProductIdentity.fullVersionString)
            Link(String(localized: "settings.maintenance.releases", defaultValue: "GitHub Releases"),
                 destination: URL(string: "https://github.com/oriyu90/sumire/releases")!)
            Text(String(localized: "settings.maintenance.alpha_no_updates", defaultValue: "Automatic updates and full removal are not available in this alpha."))
                .foregroundStyle(.secondary)
        }
    }

    private var portOverridden: Bool { ProcessInfo.processInfo.environment["SUMIRE_PORT"].flatMap(Int.init) != nil }
    private var useRunningEndpoint: Bool {
        if case .stopped = currentServerState { return false }
        return services.server?.isRunning == true
    }
    private var endpointPort: Int { (useRunningEndpoint ? services.server?.port : nil) ?? services.config.port }
    private var endpointHost: String { (useRunningEndpoint ? services.server?.host : nil) ?? services.config.host }
    private var serverLabel: String {
        switch currentServerState {
        case .stopped: return String(localized: "settings.worker.stopped", defaultValue: "Stopped")
        case .starting: return String(localized: "settings.worker.starting", defaultValue: "Starting")
        case .running:
            let strings = AppLanguage.current.bundle
            if modelLoadError != nil {
                return strings.localizedString(forKey: "setup.wizard.model_unavailable", value: "Model unavailable", table: nil)
            }
            if modelIsIdleUnloaded {
                return startupText(strings, "idle.model_waiting", "Model idle — reloads on next request")
            }
            if effectiveMTP == nil {
                return strings.localizedString(forKey: "setup.wizard.model_loading", value: "Loading model…", table: nil)
            }
            return String(localized: "settings.worker.running", defaultValue: "Running")
        case .stopping: return String(localized: "settings.worker.stopping", defaultValue: "Stopping")
        case .unresponsive: return String(localized: "settings.worker.unresponsive", defaultValue: "Unresponsive")
        case .failed, .blocked: return String(localized: "settings.worker.failed", defaultValue: "Needs attention")
        }
    }

    private func savePort() {
        guard !portOverridden, let port = AppConfig.validatedPort(portText) else {
            failed = true
            feedback = String(localized: "settings.connection.invalid_port", defaultValue: "Enter a port from 1024 to 65535.")
            return
        }
        var next = services.config
        next.port = port
        if save(next) {
            portText = String(port)
            feedback = String(localized: "settings.connection.port_saved", defaultValue: "Port saved. It will apply at the next worker start.")
        }
    }

    @discardableResult private func save(_ settings: AppConfig) -> Bool {
        do {
            try settings.save()
            services.updateConfig(settings)
            failed = false
            feedback = String(localized: "settings.saved", defaultValue: "Settings saved.")
            return true
        } catch {
            failed = true
            feedback = String(localized: "settings.save_failed", defaultValue: "Could not save settings.")
            return false
        }
    }

    private func copy(_ value: String) {
        NSPasteboard.general.clearContents()
        failed = !NSPasteboard.general.setString(value, forType: .string)
        feedback = failed ? String(localized: "settings.copy_failed", defaultValue: "Could not copy.")
                          : String(localized: "settings.copied", defaultValue: "Copied.")
    }
}

enum SettingsSection: String, CaseIterable, Identifiable {
    case general, startup, appearance, model, storage, generation, connection, diagnostics, maintenance
    var id: Self { self }
    var title: String {
        switch self {
        case .general: return String(localized: "settings.section.general", defaultValue: "General", bundle: AppLanguage.current.bundle)
        case .startup: return String(localized: "settings.section.startup", defaultValue: "Startup", bundle: AppLanguage.current.bundle)
        case .appearance: return String(localized: "settings.section.appearance", defaultValue: "Appearance", bundle: AppLanguage.current.bundle)
        case .model: return String(localized: "settings.section.model", defaultValue: "Model", bundle: AppLanguage.current.bundle)
        case .storage: return String(localized: "settings.section.storage", defaultValue: "Storage", bundle: AppLanguage.current.bundle)
        case .generation: return String(localized: "settings.section.generation", defaultValue: "Generation", bundle: AppLanguage.current.bundle)
        case .connection: return String(localized: "settings.section.connection", defaultValue: "Connection", bundle: AppLanguage.current.bundle)
        case .diagnostics: return String(localized: "settings.section.diagnostics", defaultValue: "Diagnostics", bundle: AppLanguage.current.bundle)
        case .maintenance: return String(localized: "settings.section.maintenance", defaultValue: "Maintenance", bundle: AppLanguage.current.bundle)
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .startup: return "power"
        case .appearance: return "paintpalette"
        case .model: return "shippingbox"
        case .storage: return "externaldrive"
        case .generation: return "text.bubble"
        case .connection: return "network"
        case .diagnostics: return "stethoscope"
        case .maintenance: return "wrench.and.screwdriver"
        }
    }
}
