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
    @State private var effectiveMTP: String?
    @State private var modelIsIdleUnloaded = false
    @State private var cacheDraft = SetupTuning.Cache()
    @State private var contextText = ""
    @State private var outputLimitText = ""
    @State private var modelLoadError: String?
    @State private var currentServerState: ServerProcess.State = .stopped
    @State private var feedback: String?
    @State private var failed = false

    private var currentSection: SettingsSection { selection ?? .general }

    private var navigation: some View {
        NavigationSplitView {
            // Grouped native sidebar (docs/DESIGN.md): the same destinations,
            // icons and selection wrapped in native section headers.
            List(selection: $selection) {
                ForEach(SettingsGroup.allCases) { group in
                    Section(group.title) {
                        ForEach(group.sections) { section in
                            Label(section.title, systemImage: section.icon).tag(section)
                        }
                    }
                }
                ForEach(SettingsSection.ungrouped) { section in
                    Label(section.title, systemImage: section.icon).tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 176, ideal: 192)
            .navigationTitle("sumire")
        } detail: {
            VStack(spacing: 0) {
                SettingsPaneHeader(title: currentSection.title, subtitle: currentSection.subtitle)
                Form {
                    switch currentSection {
                    case .general: quickStart; languageOptions
                    case .startup: loginSection; workerSection
                    case .model: model
                    case .storage: storage
                    case .generation: outputSettings; contextSettings; generation; cacheSettings
                    case .dashboard: dashboard
                    case .connection: connection
                    case .diagnostics: diagnostics
                    case .maintenance: maintenance; uninstallControls
                    }
                }
                .formStyle(.grouped)
                .disabled(services.changingModel || services.uninstalling)
                if let feedback {
                    Divider()
                    Label(feedback, systemImage: failed ? "exclamationmark.triangle" : "checkmark.circle")
                        .foregroundStyle(failed ? Color.red : Color.secondary)
                        .font(.callout)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 8)
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            // Readability floor for the pane; the host window's defaultSize
            // and contentMinSize resizability govern the actual size.
            .frame(minWidth: 480)
            .navigationTitle(currentSection.title)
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
                // A nil request does nothing; applying also consumes the
                // request so pressing the same menu item again re-shows the pane.
                guard let section else { return }
                selection = section
                feedback = nil
                services.requestedSection = nil
            }
            .onChange(of: selection) { _, _ in feedback = nil }
    }

    private func loadDrafts() {
        portText = String(services.config.port)
        autoStart = services.config.autoStartOnLaunch
        loginState = LoginLaunch.status
        idleMinutesText = String(services.config.modelIdleMinutes ?? 0)
        syncServerState()
        cacheDraft = savedCache
        contextText = String(savedContext)
        outputLimitText = String(savedOutputLimit)
        // Consume a pending deep-link request exactly once, including one
        // queued before the window opened. Clearing to nil lets the same menu
        // item re-fire later. Without a request, retain this window's selection.
        if let requested = services.requestedSection {
            selection = requested
            services.requestedSection = nil
        }
    }

    private func syncChangedConfig(_ old: AppConfig, _ new: AppConfig) {
        if old.port != new.port { portText = String(new.port) }
        if old.autoStartOnLaunch != new.autoStartOnLaunch { autoStart = new.autoStartOnLaunch }
        if old.modelIdleMinutes != new.modelIdleMinutes { idleMinutesText = String(new.modelIdleMinutes ?? 0) }
        if old.setupTuning?.cache != new.setupTuning?.cache { cacheDraft = savedCache }
        if old.setupTuning?.generation.max_tokens != new.setupTuning?.generation.max_tokens {
            outputLimitText = String(savedOutputLimit)
        }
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

    private var quickStart: some View {
        let strings = AppLanguage.current.bundle
        return Section(tuningCopy(strings, "settings.basics.title", "Get Started")) {
            LabeledContent(tuningCopy(strings, "settings.basics.server", "Local server"), value: serverLabel)
            Text(tuningCopy(strings, "settings.basics.menu_guide", "Click the sumire icon at the top of your screen to start or stop the server. Closing Settings leaves sumire running in the menu bar."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Button(SettingsSection.dashboard.title) { selection = .dashboard }
        }
    }

    private var languageOptions: some View {
        let bundle = language.bundle
        return Section(header: Text(String(localized: "setup.language.picker", defaultValue: "Language", bundle: bundle)),
                       footer: Text(String(localized: "settings.language.guide", defaultValue: "Menu bar labels change immediately. If a window still shows the old language, close and reopen it.", bundle: bundle))) {
            Picker(String(localized: "setup.language.picker", defaultValue: "Language", bundle: bundle), selection: $language) {
                ForEach(AppLanguage.allCases) { item in Text(item.nativeName).tag(item) }
            }
            .onChange(of: language) { _, choice in AppLanguage.select(choice) }
        }
    }

    /// Login-item rows only; the worker controls live in `workerSection` so
    /// each box carries one concern (BAMA mac-design settings rows).
    private var loginSection: some View {
        let strings = AppLanguage.current.bundle
        return Section(String(localized: "settings.startup.launch", defaultValue: "Launch", bundle: strings)) {
            Toggle(startupText(strings, "login.title", "Open sumire at Mac login"), isOn: Binding(
                get: { loginState.requested }, set: { changeLoginLaunch($0, strings: strings) }))
                .toggleStyle(.switch)
                .disabled(loginState == .unavailable)
            Text(LoginLaunch.notice(loginState, in: strings))
                .foregroundStyle(.secondary)
            if loginState != .unavailable {
                Button(startupText(strings, "login.open_settings", "Open Login Items")) { LoginLaunch.openSettings() }
            }
        }
    }

    /// Autostart and idle-unload controls; the applicability note moved to the
    /// section footer (BAMA: help text belongs in the footer, not a row).
    private var workerSection: some View {
        let strings = AppLanguage.current.bundle
        let idleMinutes = AppConfig.validatedIdleMinutes(idleMinutesText)
        return Section(header: Text(String(localized: "settings.startup.worker", defaultValue: "Worker", bundle: strings)),
                       footer: Text(String(localized: "settings.startup.next_app_launch", defaultValue: "This applies at the next app launch. Use the menu bar to start or stop the worker now.", bundle: AppLanguage.current.bundle))) {
            Toggle(startupText(strings, "worker.title", "Start the local service when sumire opens"), isOn: $autoStart)
                .toggleStyle(.switch)
                .onChange(of: autoStart) { _, value in
                    guard value != services.config.autoStartOnLaunch else { return }
                    var next = services.config
                    next.autoStartOnLaunch = value
                    if !save(next) { autoStart = services.config.autoStartOnLaunch }
                }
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

    private var model: some View {
        Section(String(localized: "settings.model.variant", defaultValue: "Model Variant", bundle: AppLanguage.current.bundle)) {
            LabeledContent(String(localized: "settings.model.installed_variant", defaultValue: "Configured model", bundle: AppLanguage.current.bundle), value: "Qwen4-35B-A3B \(LocalModelImport.modelName(services.config.selectedVariant))")
            Button(AppLanguage.current.bundle.localizedString(forKey: "setup.tuning.reconfigure", value: "Change Model, Location or Setup Options…", table: nil)) {
                services.showModelSetup?()
            }
        }
    }

    /// Storage destination rows split out of `model`: Model reconfigures the
    /// checkpoint, Storage opens where it lives. Same controls and deep links.
    private var storage: some View {
        let strings = AppLanguage.current.bundle
        return Section(String(localized: "settings.storage.files", defaultValue: "Model Files", bundle: strings)) {
            LabeledContent(String(localized: "settings.storage.models", defaultValue: "Models", bundle: strings)) {
                Text(services.config.modelsRoot.path)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                    .help(services.config.modelsRoot.path)
            }
            Button(String(localized: "settings.storage.open", defaultValue: "Open in Finder", bundle: strings)) {
                NSWorkspace.shared.open(services.config.modelsRoot)
            }
            .disabled(!FileManager.default.fileExists(atPath: services.config.modelsRoot.path))
        }
    }

    private var generation: some View {
        Section(header: Text(String(localized: "settings.generation.mtp", defaultValue: "MTP (Multi-Token Prediction)", bundle: AppLanguage.current.bundle)),
                footer: Text(String(localized: "settings.generation.mtp_alpha_hint", defaultValue: "OFF is recommended on M1 Max. ON is opt-in and uses the selected checkpoint’s embedded draft head.", bundle: AppLanguage.current.bundle))) {
            // Two choices: radio buttons per BAMA mac-design settings rows.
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
            .pickerStyle(.radioGroup)
            LabeledContent(String(localized: "settings.generation.mtp_effective", defaultValue: "Active mode", bundle: AppLanguage.current.bundle),
                           value: effectiveMTP.map { $0.uppercased() } ?? "—")
        }
    }

    private var nextMTPOn: Bool { services.config.mtpByVariant[services.config.selectedVariant] == "on" }
    private var savedCache: SetupTuning.Cache { services.config.setupTuning?.cache ?? .init() }

    private var savedContext: Int { services.config.setupTuning?.context.max_total_tokens ?? SetupTuning.Context.recommended }
    private var savedOutputLimit: Int { services.config.setupTuning?.generation.max_tokens ?? SetupTuning.Generation.recommendedOutput }

    private var outputSettings: some View {
        let strings = AppLanguage.current.bundle
        let draft = Int(outputLimitText.trimmingCharacters(in: .whitespacesAndNewlines))
        let range = SetupTuning.Generation.outputRange
        let recommended = SetupTuning.Generation.recommendedOutput
        let valid = draft.map(range.contains) ?? false
        return Section(header: Text(tuningCopy(strings, "settings.output.title", "Answer Length")),
                       footer: Text(tuningCopy(strings, "settings.output.apply", "Applies the next time the server starts. To apply now, choose Restart Server in the menu bar."))) {
            TextField(tuningCopy(strings, "setup.tuning.output", "Output token limit"), text: $outputLimitText)
                .monospacedDigit()
            Text(outputLimitCaption(strings))
                .font(.callout).foregroundStyle(.secondary)
            if !valid {
                Label(tuningCopy(strings, "settings.output.invalid", "Enter a whole number within the range above."), systemImage: "exclamationmark.triangle")
            }
            HStack {
                Button(tuningCopy(strings, "settings.output.recommended", "Use Remaining Context")) { outputLimitText = String(recommended) }
                Button(tuningCopy(strings, "settings.output.save", "Save Output Limit")) {
                    guard valid, let draft else { return }
                    var next = services.config
                    var tuning = next.setupTuning ?? SetupTuning()
                    tuning.generation.max_tokens = draft
                    next.setupTuning = tuning
                    _ = save(next)
                }
                .disabled(!valid || draft == savedOutputLimit)
            }
        }
    }

    private var contextSettings: some View {
        let strings = AppLanguage.current.bundle
        let current = services.config.setupTuning ?? SetupTuning()
        let range = SetupTuning.Context.minimum...SetupTuning.Context.modelMaximum
        let draft = Int(contextText.trimmingCharacters(in: .whitespacesAndNewlines))
        let valid = draft.map(range.contains) ?? false
        return Section(header: Text(String(localized: "settings.context.title", defaultValue: "Context Window", bundle: strings)),
                       footer: Text(String(localized: "settings.context.hint", defaultValue: "Total includes the input and the reserved output. Long requests use more memory and take longer. Changes apply on the next worker start.", bundle: strings))) {
            TextField(String(localized: "setup.tuning.context", defaultValue: "Total context (tokens)", bundle: strings), text: $contextText)
                .monospacedDigit()
            ContextPresetButtons { contextText = String($0) }
            Text(tuningCopy(strings, "setup.tuning.context_memory_saving", "Start with 262,144. A larger window can increase memory use and processing time."))
                .font(.callout).foregroundStyle(.secondary)
            if !valid {
                Label(tuningCopy(strings, "settings.context.range", "Enter 262,144 to 1,048,576 tokens."), systemImage: "exclamationmark.triangle")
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

    private var dashboard: some View {
        let strings = AppLanguage.current.bundle
        let apiURL = AppConfig.httpURL(host: endpointHost, port: endpointPort, path: "/v1")?.absoluteString
        let modelID = (useRunningEndpoint ? services.server?.selectedVariant : nil) ?? services.config.selectedVariant
        return Group {
            Section(tuningCopy(strings, "dashboard.connection", "Connection Details")) {
                LabeledContent(tuningCopy(strings, "settings.basics.server", "Local server"), value: serverLabel)
                LabeledContent("API URL") {
                    Text(apiURL ?? "—").textSelection(.enabled)
                }
                if let apiURL {
                    Button(tuningCopy(strings, "menubar.item.copy_url", "Copy API URL")) { copy(apiURL) }
                }
                LabeledContent(tuningCopy(strings, "settings.connection.model_id", "Model ID")) {
                    Text(modelID).textSelection(.enabled)
                }
                Button(tuningCopy(strings, "menubar.item.copy_model_id", "Copy Model ID")) { copy(modelID) }
                LabeledContent(tuningCopy(strings, "dashboard.key", "API key")) {
                    Text("••••••••").accessibilityLabel(tuningCopy(strings, "dashboard.key.hidden", "Hidden"))
                }
                Button(tuningCopy(strings, "menubar.item.copy_api_key", "Copy API Key")) {
                    guard let key = try? APIKeyGenerator.effectiveKey(fallback: services.config.apiKey) else {
                        failed = true
                        feedback = tuningCopy(strings, "settings.connection.key_unavailable", "No local API key is available.")
                        return
                    }
                    copy(key)
                }
            }
            Section(header: Text(tuningCopy(strings, "dashboard.recent", "Last 24 Hours")),
                    footer: Text(tuningCopy(strings, "dashboard.metric.note", "Completed requests only. Prefill includes the first decode step. History is kept in memory until you quit sumire."))) {
                TimelineView(.everyMinute) { _ in
                    let recent = services.dashboardHistory.summary()
                    LabeledContent(tuningCopy(strings, "dashboard.decode", "Average decode"), value: speed(recent.decodeRate))
                    LabeledContent(tuningCopy(strings, "dashboard.prefill", "Average prefill"), value: speed(recent.prefillRate))
                    LabeledContent(tuningCopy(strings, "dashboard.requests", "Completed requests"), value: recent.requests.formatted())
                    LabeledContent(tuningCopy(strings, "dashboard.cache", "Cached input share"), value: recent.cachedShare?.formatted(.percent.precision(.fractionLength(1))) ?? "—")
                }
            }
        }
    }

    private func speed(_ value: Double?) -> String {
        value.map { $0.formatted(.number.precision(.fractionLength(1))) + " tok/s" } ?? "—"
    }

    private var connection: some View {
        let strings = AppLanguage.current.bundle
        return Section(header: Text(String(localized: "settings.connection.api", defaultValue: "API")),
                footer: Text(startupText(strings, "port.guide", "The port is the number other apps use to find sumire on your Mac. Keep 8124 unless it is already in use. Choose a free number from 1,024 to 65,535 if you need to change it."))) {
            Button(SettingsSection.dashboard.title) { selection = .dashboard }
            LabeledContent(String(localized: "settings.connection.host", defaultValue: "Host"), value: endpointHost)
            TextField(String(localized: "settings.connection.next_port", defaultValue: "Port on next worker start"), text: $portText)
                .monospacedDigit()
                .disabled(portOverridden)
            Button(String(localized: "settings.connection.save_port", defaultValue: "Save Port")) { savePort() }
                .disabled(portOverridden || portText == String(services.config.port))
            if portOverridden {
                Text(AppLanguage.current.bundle.localizedString(forKey: "setup.wizard.port_override", value: "The launch environment overrides the port.", table: nil))
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var diagnostics: some View {
        Section(String(localized: "settings.diagnostics.current", defaultValue: "Current State", bundle: AppLanguage.current.bundle)) {
            LabeledContent(String(localized: "settings.diagnostics.worker", defaultValue: "Worker", bundle: AppLanguage.current.bundle), value: serverLabel)
            if let problem = workerProblem {
                Label(problem, systemImage: "exclamationmark.triangle")
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Text(nextStepForProblem)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(String(localized: "settings.diagnostics.open_fault_log", defaultValue: "Reveal Fault Log", bundle: AppLanguage.current.bundle)) {
                NSWorkspace.shared.activateFileViewerSelecting([SumirePaths.serverLogURL])
            }
            .disabled(!FileManager.default.fileExists(atPath: SumirePaths.serverLogURL.path))
        }
    }

    private var workerProblem: String? {
        let strings = AppLanguage.current.bundle
        if let issue = services.bootstrapFailure ?? modelLoadError { return issue }
        switch currentServerState {
        case .failed(let message): return message
        case .blocked: return tuningCopy(strings, "settings.diagnostics.restart_budget", "The server stopped retrying after repeated worker exits.")
        case .unresponsive: return tuningCopy(strings, "settings.diagnostics.timeout", "The local server is not responding.")
        default: return nil
        }
    }

    private var nextStepForProblem: String {
        let strings = AppLanguage.current.bundle
        if workerProblem?.localizedCaseInsensitiveContains("in use") == true {
            return tuningCopy(strings, "settings.diagnostics.port_hint", "Another service is using this port. Choose a free port in Connection, then retry from the menu bar.")
        }
        if modelLoadError != nil {
            return tuningCopy(strings, "settings.diagnostics.model_hint", "Check the model folder in Model settings, then restart the server from the menu bar.")
        }
        return tuningCopy(strings, "settings.diagnostics.retry_hint", "Retry or restart from the menu bar. If the problem returns, reveal the fault log below.")
    }

    private var maintenance: some View {
        Section(header: Text(String(localized: "settings.maintenance.version", defaultValue: "Version")),
                footer: Text(tuningCopy(AppLanguage.current.bundle, "settings.maintenance.no_auto_updates", "Automatic updates are not available in this alpha."))) {
            LabeledContent("sumire", value: ProductIdentity.fullVersionString)
            Link(String(localized: "settings.maintenance.releases", defaultValue: "GitHub Releases"),
                 destination: URL(string: "https://github.com/oriyu90/sumire/releases")!)
        }
    }

    private var uninstallControls: some View {
        let strings = AppLanguage.current.bundle
        return Section(header: Text(tuningCopy(strings, "uninstall.section", "Uninstall")),
                       footer: Text(tuningCopy(strings, "uninstall.hint", "Use the installed copy of sumire. Imported original models are never removed."))) {
            Button(tuningCopy(strings, "uninstall.keep", "Uninstall sumire (Keep Models)…"), role: .destructive) {
                services.requestUninstall?(.keepModels)
            }
            Button(tuningCopy(strings, "uninstall.models", "Uninstall sumire and Managed Models…"), role: .destructive) {
                services.requestUninstall?(.removeModels)
            }
        }
        .disabled(services.requestUninstall == nil)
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
        case .stopped:
            return services.bootstrapFailure == nil
                ? String(localized: "settings.worker.stopped", defaultValue: "Stopped", bundle: AppLanguage.current.bundle)
                : String(localized: "settings.worker.failed", defaultValue: "Needs attention", bundle: AppLanguage.current.bundle)
        case .starting:
            return services.server?.isRecovering == true
                ? tuningCopy(AppLanguage.current.bundle, "menubar.status.recovering", "Recovering after a worker exit…")
                : String(localized: "settings.worker.starting", defaultValue: "Starting", bundle: AppLanguage.current.bundle)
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
    case general, startup, model, storage, generation, dashboard, connection, diagnostics, maintenance
    var id: Self { self }
    var title: String {
        switch self {
        case .general: return String(localized: "settings.section.general", defaultValue: "General", bundle: AppLanguage.current.bundle)
        case .startup: return String(localized: "settings.section.startup", defaultValue: "Startup", bundle: AppLanguage.current.bundle)
        case .model: return String(localized: "settings.section.model", defaultValue: "Model", bundle: AppLanguage.current.bundle)
        case .storage: return String(localized: "settings.section.storage", defaultValue: "Storage", bundle: AppLanguage.current.bundle)
        case .generation: return String(localized: "settings.section.generation", defaultValue: "Generation", bundle: AppLanguage.current.bundle)
        case .dashboard: return tuningCopy(AppLanguage.current.bundle, "dashboard.title", "Dashboard")
        case .connection: return String(localized: "settings.section.connection", defaultValue: "Connection", bundle: AppLanguage.current.bundle)
        case .diagnostics: return String(localized: "settings.section.diagnostics", defaultValue: "Diagnostics", bundle: AppLanguage.current.bundle)
        case .maintenance: return String(localized: "settings.section.maintenance", defaultValue: "Maintenance", bundle: AppLanguage.current.bundle)
        }
    }
    var icon: String {
        switch self {
        case .general: return "gearshape"
        case .startup: return "power"
        case .model: return "shippingbox"
        case .storage: return "externaldrive"
        case .generation: return "text.bubble"
        case .dashboard: return "chart.bar.xaxis"
        case .connection: return "network"
        case .diagnostics: return "stethoscope"
        case .maintenance: return "wrench.and.screwdriver"
        }
    }
}
