// MenubarController — native menu bar status item and menu.
//
// Grouped command hub (docs/DESIGN.md §3 order), top-down:
//   • Status header                     (colored, non-clickable)
//   ── server control ──
//   • Force Restart   (UNRESPONSIVE/ERROR/BLOCKED only)
//   • Stop Server     (RUNNING / STARTING / STOPPING / UNRESPONSIVE)
//   • Start Server    (STOPPED / IDLE / FAILED / BLOCKED)
//   ── connection ──
//   • Copy Connection (URL, Model ID, API Key submenu)
//   ── model / settings / diagnostics ──
//   • Model Settings… (opens the model pane with the current variant)
//   • Settings…       (Cmd-, — opens Settings window)
//   • State & Diagnostics (current state, recent faults, in-memory stats)
//   ── monitoring ──
//   • Overview        (configured model, API port, active MTP when known)
//   ── app ──
//   • Check for Updates (disabled if owner not set)
//   • About sumire
//   ──
//   • Quit sumire     (Cmd-Q)
//
// Server-control visibility and enablement, the status header states, the
// status item icon swap and the visibility/icon recovery all behave exactly
// as before; the Overview parent now opens a status submenu instead of
// being an inert enabled row.

import AppKit
import SwiftUI

@MainActor
final class MenubarController: NSObject {

    static let restoreIconRequestNotification = Notification.Name("SumireMenubarRestoreIconRequest")

    // MARK: - Inputs / state

    private let server: ServerProcess?
    private let config: AppConfig
    private let updates: UpdateController?
    private let bootstrapError: Error?
    private let client: SumireClient?
    private let openModelSettings: (String) -> Void
    private let openAppView: () -> Void
    private let openAppearanceSettings: () -> Void
    private let openDiagnosticsSettings: () -> Void
    private let requestQuit: () -> Void

    private var statusItem: NSStatusItem
    private let menu = NSMenu()

    private var metricsStore = MenubarMetricsStore()
    private var metricItemsController: MenubarMetricItemsController!
    private var visibilityWatcher: MenubarVisibilityWatcher?
    private var lastOverviewSignature: String?
    private var lastPresentedFailureMessage: String?
    private var lastPresentedPortConflictKey: String?

    // Strong refs to dynamic menu items
    private var statusHeader: NSMenuItem!
    private var startItem: NSMenuItem!
    private var stopItem: NSMenuItem!
    private var restartItem: NSMenuItem!
    private var overviewItem: NSMenuItem!
    private var copyConnectionItem: NSMenuItem!
    private var copyURLItem: NSMenuItem!
    private var copyModelIDItem: NSMenuItem!
    private var copyAPIKeyItem: NSMenuItem!
    private var modelSettingsItem: NSMenuItem!
    private var updateItem: NSMenuItem!
    private var settingsItem: NSMenuItem!
    private var diagnosticsItem: NSMenuItem!

    private let iconOutline: NSImage?
    private let iconFilled: NSImage?

    // MARK: - Init

    init(
        server: ServerProcess?,
        config: AppConfig,
        updates: UpdateController? = nil,
        lastError: Error? = nil,
        client: SumireClient? = nil,
        openModelSettings: @escaping (String) -> Void = { _ in },
        openAppView: @escaping () -> Void = {},
        openAppearanceSettings: @escaping () -> Void = {},
        openDiagnosticsSettings: @escaping () -> Void = {},
        requestQuit: @escaping () -> Void = { NSApp.terminate(nil) }
    ) {
        self.server = server
        self.config = config
        self.updates = updates
        self.bootstrapError = lastError
        self.client = client
        self.openModelSettings = openModelSettings
        self.openAppView = openAppView
        self.openAppearanceSettings = openAppearanceSettings
        self.openDiagnosticsSettings = openDiagnosticsSettings
        self.requestQuit = requestQuit

        self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)

        let menubarIconSize = NSSize(width: 18, height: 18)
        let fallback = NSImage(
            systemSymbolName: "sparkles",
            accessibilityDescription: "sumire"
        )

        let outline = NSImage(named: "MenubarOutline") ?? fallback
        outline?.size = menubarIconSize
        outline?.isTemplate = true
        self.iconOutline = outline

        let filled = NSImage(named: "MenubarFilled") ?? fallback
        filled?.size = menubarIconSize
        filled?.isTemplate = true
        self.iconFilled = filled

        super.init()

        statusItem.behavior = []
        statusItem.menu = menu
        statusItem.button?.image = outline
        statusItem.button?.setAccessibilityLabel("sumire")
        statusItem.button?.toolTip = "sumire"
        menu.autoenablesItems = false
        menu.delegate = self

        metricItemsController = MenubarMetricItemsController(
            store: metricsStore,
            openAppearanceSettings: { [weak self] in self?.openAppearanceSettings() },
            openDashboard: { [weak self] in self?.openAppView() }
        )

        buildMenu()
        refreshMenuState()

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(defaultsDidChange(_:)),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard
        )

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(restoreIconRequested(_:)),
            name: MenubarController.restoreIconRequestNotification,
            object: nil
        )

        if let server {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(serverStateChanged(_:)),
                name: ServerProcess.stateDidChangeNotification,
                object: server
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(serverPortConflict(_:)),
                name: ServerProcess.portConflictNotification,
                object: server
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(ipcConnected(_:)),
                name: ServerProcess.ipcConnectedNotification,
                object: server
            )
        }
        if let updates {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(updateStateChanged(_:)),
                name: UpdateController.stateDidChangeNotification,
                object: updates
            )
        }

        startVisibilityWatcher()
        applyMetricPreferences()

        if let bootstrapError {
            DispatchQueue.main.async { [weak self] in
                self?.presentServerFailureAlert(
                    message: String(describing: bootstrapError),
                    logURL: server?.serverLogURL ?? SumirePaths.serverLogURL
                )
            }
        }
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
    }

    // MARK: - Menu construction

    private func buildMenu() {
        menu.removeAllItems()

        // Group: status header (colored, non-clickable).
        statusHeader = NSMenuItem(
            title: String(localized: "menubar.header.loading",
                          defaultValue: "Server: …", bundle: AppLanguage.current.bundle,
                          comment: "Initial menubar header text before server state is known"),
            action: nil,
            keyEquivalent: ""
        )
        statusHeader.isEnabled = false
        menu.addItem(statusHeader)

        menu.addItem(.separator())

        // Group: server control. Visibility follows the state (refreshMenuState).
        restartItem = item(String(localized: "menubar.item.force_restart",
                                   defaultValue: "Force Restart",
                                   bundle: AppLanguage.current.bundle,
                                   comment: "Menubar item that force-restarts a stuck or failed server"),
                            action: #selector(forceRestartServer),
                            symbol: "arrow.clockwise.circle")
        menu.addItem(restartItem)

        stopItem = item(String(localized: "menubar.item.stop_server",
                                defaultValue: "Stop Server", bundle: AppLanguage.current.bundle,
                                comment: "Menubar item that stops the running server"),
                         action: #selector(stopServer),
                         symbol: "stop.circle")
        menu.addItem(stopItem)

        startItem = item(String(localized: "menubar.item.start_server",
                                 defaultValue: "Start Server", bundle: AppLanguage.current.bundle,
                                 comment: "Menubar item that starts the server"),
                          action: #selector(startServer),
                          symbol: "play.circle")
        menu.addItem(startItem)

        menu.addItem(.separator())

        // Group: connection. The parent carries the group icon; the copy
        // children stay plain (one symbol per related group).
        copyConnectionItem = NSMenuItem(
            title: String(localized: "menubar.item.copy_connection",
                           defaultValue: "Copy Connection",
                           bundle: AppLanguage.current.bundle,
                           comment: "Menubar parent item for copying connection info"),
            action: nil,
            keyEquivalent: ""
        )
        if let copyIcon = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil) {
            copyIcon.isTemplate = true
            copyConnectionItem.image = copyIcon
        }
        let copySubmenu = NSMenu()
        copySubmenu.autoenablesItems = false

        copyURLItem = item(String(localized: "menubar.item.copy_url",
                                   defaultValue: "Copy API URL",
                                   bundle: AppLanguage.current.bundle,
                                   comment: "Copy the API base URL to clipboard"),
                            action: #selector(copyAPIURL))
        copySubmenu.addItem(copyURLItem)

        copyModelIDItem = item(String(localized: "menubar.item.copy_model_id",
                                       defaultValue: "Copy Model ID",
                                       bundle: AppLanguage.current.bundle,
                                       comment: "Copy the current model ID to clipboard"),
                                action: #selector(copyModelID))
        copySubmenu.addItem(copyModelIDItem)

        copyAPIKeyItem = item(String(localized: "menubar.item.copy_api_key",
                                      defaultValue: "Copy API Key",
                                      bundle: AppLanguage.current.bundle,
                                      comment: "Copy the API key to clipboard"),
                               action: #selector(copyAPIKey))
        copySubmenu.addItem(copyAPIKeyItem)

        copyConnectionItem.submenu = copySubmenu
        menu.addItem(copyConnectionItem)

        menu.addItem(.separator())

        // Group: model, settings and diagnostics.
        modelSettingsItem = item(String(localized: "menubar.item.model_settings",
                                         defaultValue: "Model Settings…",
                                         bundle: AppLanguage.current.bundle,
                                         comment: "Menubar item that opens the model settings pane"),
                                  action: #selector(openModelSettingsPane),
                                  symbol: "cpu")
        menu.addItem(modelSettingsItem)

        settingsItem = item(String(localized: "menubar.item.settings",
                                    defaultValue: "Settings…", bundle: AppLanguage.current.bundle,
                                    comment: "Menubar item that opens the native settings window"),
                             action: #selector(openSettings),
                             symbol: "gearshape",
                             keyEquivalent: ",")
        menu.addItem(settingsItem)

        diagnosticsItem = item(String(localized: "menubar.item.diagnostics",
                                       defaultValue: "State & Diagnostics",
                                       bundle: AppLanguage.current.bundle,
                                       comment: "Menubar item that opens the diagnostics window"),
                                action: #selector(openDiagnostics),
                                symbol: "stethoscope")
        menu.addItem(diagnosticsItem)

        menu.addItem(.separator())

        // Group: status details. Overview uses observations already available
        // to the app, no extra HTTP requests or credential lookups.
        overviewItem = item(String(localized: "menubar.item.overview",
                                    defaultValue: "Overview", bundle: AppLanguage.current.bundle,
                                    comment: "Menubar item showing service and model details"),
                             action: nil,
                             symbol: "chart.bar")
        overviewItem.submenu = NSMenu()
        menu.addItem(overviewItem)

        menu.addItem(.separator())

        // Group: app maintenance.
        updateItem = item(String(localized: "menubar.item.update_available",
                                  defaultValue: "Check for Updates…",
                                  bundle: AppLanguage.current.bundle,
                                  comment: "Menubar item for checking updates"),
                           action: #selector(checkForUpdates),
                           symbol: "arrow.down.circle")
        menu.addItem(updateItem)

        let about = item(String(localized: "menubar.item.about",
                                 defaultValue: "About sumire", bundle: AppLanguage.current.bundle,
                                 comment: "Menubar item that opens the standard About window"),
                          action: #selector(showAbout),
                          symbol: "info.circle")
        menu.addItem(about)

        menu.addItem(.separator())

        let quit = item(String(localized: "menubar.item.quit",
                                defaultValue: "Quit sumire", bundle: AppLanguage.current.bundle,
                                comment: "Menubar item that terminates the app (Cmd-Q)"),
                         action: #selector(quitApp),
                         symbol: "power",
                         keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func item(
        _ title: String,
        action: Selector?,
        symbol: String? = nil,
        keyEquivalent: String = ""
    ) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = (action != nil) ? self : nil
        if let symbol,
           let img = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) {
            img.isTemplate = true
            item.image = img
        }
        return item
    }

    // MARK: - Refresh

    private func refreshMenuState() {
        let state = server?.state ?? .stopped
        let isRunning = serverIsRunning
        let isStarting: Bool
        if case .starting = state { isStarting = true } else { isStarting = false }
        let isStopping: Bool
        if case .stopping = state { isStopping = true } else { isStopping = false }
        let isUnresponsive: Bool
        if case .unresponsive = state { isUnresponsive = true } else { isUnresponsive = false }
        let isFailed: Bool
        if case .failed = state { isFailed = true } else { isFailed = false }
        let isBlocked: Bool
        if case .blocked = state { isBlocked = true } else { isBlocked = false }

        // Status header
        let (text, color) = headerDisplay(state)
        statusHeader.attributedTitle = NSAttributedString(
            string: text,
            attributes: [.foregroundColor: color]
        )

        // Server-control item visibility
        let liveLike = isRunning || isStarting || isStopping || isUnresponsive
        startItem.isHidden = liveLike || isBlocked
        stopItem.isHidden = !liveLike
        restartItem.isHidden = !(isFailed || isUnresponsive || isBlocked)

        let canControl = server?.setupTransition == false
        startItem.isEnabled = canControl && !liveLike && !isBlocked
        stopItem.isEnabled = canControl && liveLike && !isStopping
        restartItem.isEnabled = canControl

        // View configured model and port even when the service is stopped.
        overviewItem.isEnabled = true
        copyConnectionItem.isEnabled = canControl && isRunning
            && (server?.effectiveMTP != nil || server?.modelIsIdleUnloaded == true)

        // Settings always available
        settingsItem.isEnabled = true
        diagnosticsItem.isEnabled = true

        refreshUpdateMenuItem()

        // Icon swap
        let icon = state.isRunningLike ? iconFilled : iconOutline
        if statusItem.button?.image !== icon {
            statusItem.button?.image = icon
        }

        rebuildOverviewSubmenu()
    }

    private func refreshUpdateMenuItem() {
        guard let updates else {
            updateItem.isHidden = true
            return
        }
        // Show update item if auto-check is enabled or update available
        switch updates.state {
        case .available(let info), .ready(let info):
            updateItem.isHidden = false
            updateItem.isEnabled = info.dmgURL != nil
            updateItem.title = String(localized: "menubar.item.install_update_version",
                                      defaultValue: "Install sumire \(info.version)…",
                                      bundle: AppLanguage.current.bundle,
                                      comment: "Menubar update item when an app update is available")
        case .downloading(let pct):
            updateItem.isHidden = false
            updateItem.isEnabled = false
            updateItem.title = String(localized: "menubar.item.downloading_update",
                                      defaultValue: "Downloading update… \(pct)%",
                                      bundle: AppLanguage.current.bundle,
                                      comment: "Menubar update item while downloading")
        default:
            updateItem.isHidden = !updates.autoCheck
            updateItem.isEnabled = true
            updateItem.title = String(localized: "menubar.item.check_updates",
                                      defaultValue: "Check for Updates…",
                                      bundle: AppLanguage.current.bundle,
                                      comment: "Menubar update item when no update is available")
        }
    }

    private func headerDisplay(_ state: ServerProcess.State) -> (String, NSColor) {
        switch state {
        case .stopped:
            if let err = bootstrapError {
                return (
                    String(localized: "menubar.header.bootstrap_failed",
                           defaultValue: "Server: bootstrap failed (\(String(describing: err)))",
                           comment: "Menubar status header when server bootstrap failed"),
                    .systemRed
                )
            }
            return (
                String(localized: "menubar.header.stopped",
                       defaultValue: "sumire stopped", bundle: AppLanguage.current.bundle,
                       comment: "Menubar status header when server is stopped"),
                .secondaryLabelColor
            )
        case .starting:
            return (
                String(localized: "menubar.header.starting",
                       defaultValue: "Server: starting…", bundle: AppLanguage.current.bundle,
                       comment: "Menubar status header while server is starting"),
                .systemBlue
            )
        case .running:
            if let error = server?.modelLoadError { return (error, .systemRed) }
            if server?.modelIsIdleUnloaded == true {
                return (startupText(AppLanguage.current.bundle, "idle.model_waiting", "Model idle — reloads on next request"), .systemBlue)
            }
            guard server?.effectiveMTP != nil else {
                return (String(localized: "setup.wizard.model_loading", defaultValue: "Loading model…", bundle: AppLanguage.current.bundle), .systemBlue)
            }
            let port = MenubarController.displayPort(server: server, fallback: config.port)
            return (
                String(localized: "menubar.header.running",
                       defaultValue: "Server: running (port \(String(port)))",
                       comment: "Menubar status header when server is running"),
                .systemGreen
            )
        case .stopping:
            return (
                String(localized: "menubar.header.stopping",
                       defaultValue: "Server: stopping…", bundle: AppLanguage.current.bundle,
                       comment: "Menubar status header while server is stopping"),
                .systemOrange
            )
        case .unresponsive:
            return (
                String(localized: "menubar.header.unresponsive",
                       defaultValue: "Server: unresponsive (auto-recover or Force Restart)", bundle: AppLanguage.current.bundle,
                       comment: "Menubar status header when server is unresponsive"),
                .systemOrange
            )
        case .failed(let msg):
            return (
                String(localized: "menubar.header.failed",
                       defaultValue: "Server: failed — \(msg)",
                       comment: "Menubar status header when server failed"),
                .systemRed
            )
        case .blocked(let reasons):
            return (
                String(localized: "menubar.header.blocked",
                       defaultValue: "Server: blocked — \(reasons.joined(separator: ", "))",
                       comment: "Menubar status header when server is blocked"),
                .systemRed
            )
        }
    }

    // MARK: - Overview submenu

    /// Recomputes the Overview rows and rebuilds the submenu only when the
    /// rendered content actually changed, so an open submenu never flickers.
    private func rebuildOverviewSubmenu() {
        let rows = overviewRows()
        let signature = rows.joined(separator: "\n")
        guard signature != lastOverviewSignature else { return }
        lastOverviewSignature = signature

        let submenu = overviewItem.submenu ?? NSMenu()
        submenu.autoenablesItems = false
        submenu.removeAllItems()
        for text in rows {
            let row = NSMenuItem(title: text, action: nil, keyEquivalent: "")
            row.isEnabled = false // informational row
            submenu.addItem(row)
        }
        overviewItem.submenu = submenu
    }

    private func overviewRows() -> [String] {
        let strings = AppLanguage.current.bundle
        let currentConfig = AppConfig.load()
        let model = String(localized: "settings.model.installed_variant", defaultValue: "Configured model", bundle: strings)
        let port = String(localized: "setup.wizard.port", defaultValue: "API port", bundle: strings)
        var rows = [
            "\(model): Qwen4-35B-A3B \(LocalModelImport.modelName(currentConfig.selectedVariant))",
            "\(port): \(Self.displayPort(server: server, fallback: currentConfig.port))",
        ]
        if let mode = server?.effectiveMTP {
            rows.append(setupMTPModeLabel(strings, mode))
        }
        return rows
    }

    // MARK: - Status item lifecycle

    private func startVisibilityWatcher() {
        let watcher = MenubarVisibilityWatcher(initial: statusItem) { [weak self] in
            self?.recreateStatusItem() ?? NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        }
        watcher.scheduleInitialCheck(after: 3.0)
        self.visibilityWatcher = watcher
    }

    private func recreateStatusItem() -> NSStatusItem {
        NSStatusBar.system.removeStatusItem(statusItem)
        let newStatusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        newStatusItem.behavior = []
        newStatusItem.isVisible = true
        newStatusItem.menu = menu
        newStatusItem.button?.setAccessibilityLabel("sumire")
        newStatusItem.button?.toolTip = "sumire"
        statusItem = newStatusItem
        refreshMenuState()
        return newStatusItem
    }

    // MARK: - Notification handlers

    @objc private func serverStateChanged(_ note: Notification) {
        refreshMenuState()
        guard let server else { return }
        let ready: Bool
        if case .running = server.state { ready = true } else { ready = false }
        metricsStore.applyTick(live: nil, average: nil, alltime: nil, serverRunning: ready)
        metricItemsController.sync()

        if !server.setupTransition, case .failed(let message) = server.state,
           MenubarController.shouldShowGenericFailureAlert(message: message) {
            presentServerFailureAlert(message: message, logURL: server.serverLogURL)
        }
    }

    @objc private func serverPortConflict(_ note: Notification) {
        guard server?.setupTransition != true else { return }
        guard let conflict = note.userInfo?["conflict"] as? PortConflict else { return }
        let key = "\(conflict.pid.map { String($0) } ?? "unknown"):\(conflict.isSumire)"
        guard lastPresentedPortConflictKey != key else { return }
        lastPresentedPortConflictKey = key
        presentPortConflictAlert(conflict)
    }

    @objc private func ipcConnected(_ note: Notification) {
        // IPC handshake complete - worker is ready
        refreshMenuState()
    }

    @objc private func updateStateChanged(_ note: Notification) {
        refreshUpdateMenuItem()
    }

    @objc private func restoreIconRequested(_ note: Notification) {
        MenubarIconRecovery.restore { [weak self] in
            _ = self?.recreateStatusItem()
            self?.metricItemsController.rebuild()
        }
    }

    @objc nonisolated private func defaultsDidChange(_ note: Notification) {
        Task { @MainActor in
            self.applyMetricPreferences()
        }
    }

    private func applyMetricPreferences() {
        metricItemsController.sync()
    }

    // MARK: - Actions

    @objc private func startServer() {
        guard let server, !server.setupTransition else { return }
        do {
            switch try server.start() {
            case .started, .alreadyRunning:
                break
            case .portConflict:
                break
            }
        } catch {
            NSLog("sumire: start failed — \(error)")
        }
    }

    @objc private func stopServer() {
        guard let server, !server.setupTransition else { return }
        Task { @MainActor in
            await server.stop()
        }
    }

    @objc private func forceRestartServer() {
        guard let server, !server.setupTransition else { return }
        Task { @MainActor in
            do {
                _ = try await server.forceRestart()
            } catch {
                NSLog("sumire: force-restart failed — \(error)")
            }
        }
    }

    @objc private func copyAPIURL() {
        let active = server?.isRunning == true ? server : nil
        let next = AppConfig.load()
        guard let url = AppConfig.httpURL(host: active?.host ?? next.host, port: active?.port ?? next.port, path: "/v1") else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.absoluteString, forType: .string)
    }

    @objc private func copyModelID() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(AppConfig.load().selectedVariant, forType: .string)
    }

    @objc private func copyAPIKey() {
        let configured = ProcessInfo.processInfo.environment["SUMIRE_API_KEY"].flatMap { $0.isEmpty ? nil : $0 }
            ?? (try? APIKeyGenerator.load()) ?? config.apiKey
        guard let key = configured, !key.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(key, forType: .string)
    }

    @objc private func openSettings() {
        openAppView()
    }

    @objc private func openModelSettingsPane() {
        // Same source of truth as Copy Model ID: the freshly loaded config.
        openModelSettings(AppConfig.load().selectedVariant)
    }

    @objc private func openDiagnostics() {
        openDiagnosticsSettings()
        openAppView()
    }

    @objc private func checkForUpdates() {
        updates?.checkForUpdates()
    }

    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    @objc private func quitApp() {
        requestQuit()
    }

    // MARK: - Port conflict alert

    private func presentPortConflictAlert(_ conflict: PortConflict) {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        let port = MenubarController.displayPort(server: server, fallback: config.port)
        alert.messageText = String(localized: "menubar.alert.port_in_use.title",
                                   defaultValue: "Port \(String(port)) is in use.",
                                   comment: "Title of the port-conflict alert")
        let pidStr = conflict.pid.map {
            String(localized: "menubar.alert.pid_known",
                   defaultValue: "PID \(String($0))",
                   comment: "Substring describing a known PID")
        } ?? String(localized: "menubar.alert.pid_unknown",
                     defaultValue: "unknown PID",
                     comment: "Substring used when PID couldn't be determined")

        alert.informativeText = conflict.isSumire
            ? String(localized: "menubar.alert.port_in_use.sumire",
                     defaultValue: "Another sumire server is already running on this port (\(pidStr)). Stop it before starting a new instance, or change the port in Settings.",
                     comment: "Port-conflict alert body when conflicting process is another sumire instance")
            : String(localized: "menubar.alert.port_in_use.other",
                     defaultValue: "Another process (\(pidStr)) is listening on port \(String(port)). Choose a different port in Settings or terminate that process.",
                     comment: "Port-conflict alert body when an unrelated process owns the port")

        alert.addButton(withTitle: String(localized: "menubar.alert.open_settings", defaultValue: "Open Settings"))
        alert.addButton(withTitle: String(localized: "menubar.alert.dismiss", defaultValue: "Dismiss"))
        alert.window.level = .floating
        if alert.runModal() == .alertFirstButtonReturn { openAppView() }
        lastPresentedPortConflictKey = nil
    }

    private func presentServerFailureAlert(message: String, logURL: URL) {
        guard lastPresentedFailureMessage != message else { return }
        lastPresentedFailureMessage = message

        NSApp.activate(ignoringOtherApps: true)
        let logTail = MenubarController.recentLogTail(from: logURL)
        let accessHint = MenubarController.accessFailureHint(message: message, logTail: logTail)

        var parts = [
            String(localized: "menubar.alert.server_failed.body",
                   defaultValue: "The server process exited before it became healthy.",
                   comment: "Introductory body text for server startup failure alert"),
            message,
        ]
        if let accessHint { parts.append(accessHint) }
        parts.append(
            String(localized: "menubar.alert.server_failed.log_path",
                   defaultValue: "Log: \(logURL.path)",
                   comment: "Server startup failure alert line showing the log path")
        )

        let alert = NSAlert()
        alert.messageText = String(localized: "menubar.alert.server_failed.title",
                                   defaultValue: "sumire Server Failed to Start",
                                   comment: "Title for server startup failure alert")
        alert.informativeText = parts.joined(separator: "\n\n")
        alert.addButton(withTitle: String(localized: "menubar.alert.open_log",
                                           defaultValue: "Open Log",
                                           comment: "Button that opens the server log file"))
        alert.addButton(withTitle: String(localized: "menubar.alert.open_settings",
                                           defaultValue: "Open Settings",
                                           comment: "Button that opens the sumire settings window"))
        alert.addButton(withTitle: String(localized: "menubar.alert.dismiss",
                                           defaultValue: "Dismiss",
                                           comment: "Button that dismisses an alert"))
        alert.window.level = .floating

        switch alert.runModal() {
        case .alertFirstButtonReturn:
            MenubarController.openLogFile(logURL)
        case .alertSecondButtonReturn:
            openAppView()
        default:
            break
        }
    }

    // MARK: - Helpers

    var serverIsRunning: Bool {
        if case .running = server?.state { return true }
        if case .unresponsive = server?.state { return true }
        return server?.isRunning == true
    }

    static func displayPort(server: ServerProcess?, fallback: Int) -> Int {
        server?.port ?? fallback
    }

    static func displayHost(server: ServerProcess?, fallback: String) -> String {
        server?.host ?? fallback
    }

    static func shouldShowGenericFailureAlert(message: String) -> Bool {
        let lower = message.lowercased()
        return !lower.contains("in use")
    }

    static func recentLogTail(from url: URL, maxLines: Int = 20) -> String? {
        guard FileManager.default.fileExists(atPath: url.path),
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) else { return nil }
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        return lines.suffix(maxLines).joined(separator: "\n")
    }

    static func accessFailureHint(message: String, logTail: String?) -> String? {
        let lower = message.lowercased()
        if lower.contains("permission denied") || lower.contains("operation not permitted") {
            return String(localized: "menubar.alert.access_hint",
                           defaultValue: "This may be a Full Disk Access or folder permission issue. Check System Settings → Privacy & Security → Full Disk Access.",
                           comment: "Hint shown when server failure looks like a permission issue")
        }
        return nil
    }

    static func openLogFile(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

// MARK: - NSMenuDelegate

extension MenubarController: NSMenuDelegate {
    func menuWillOpen(_ menu: NSMenu) {
        // Refresh dynamic items before menu opens
        if menu === self.menu {
            refreshMenuState()
        }
    }
}