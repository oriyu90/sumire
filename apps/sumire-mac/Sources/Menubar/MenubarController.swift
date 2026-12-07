// The status item is created before setup and remains the app's control surface.
import AppKit

@MainActor
final class MenubarController: NSObject, NSMenuDelegate {
    private let services: AppServices
    private let openSetup: () -> Void
    private let openSettings: (SettingsSection?) -> Void
    private let retryBootstrap: () -> Void
    private let quit: () -> Void

    private var statusItem: NSStatusItem
    private let menu = NSMenu()
    private var watcher: MenubarVisibilityWatcher?
    private var header: NSMenuItem!
    private var setup: NSMenuItem!
    private var start: NSMenuItem!
    private var stop: NSMenuItem!
    private var restart: NSMenuItem!
    private var controlsDivider: NSMenuItem!
    private var connection: NSMenuItem!
    private var copyConnection: NSMenuItem!
    private var model: NSMenuItem!
    private var settings: NSMenuItem!
    private var diagnostics: NSMenuItem!
    private var settingsDivider: NSMenuItem!

    init(services: AppServices, openSetup: @escaping () -> Void,
         openSettings: @escaping (SettingsSection?) -> Void, retryBootstrap: @escaping () -> Void,
         quit: @escaping () -> Void) {
        self.services = services
        self.openSetup = openSetup
        self.openSettings = openSettings
        self.retryBootstrap = retryBootstrap
        self.quit = quit
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        super.init()

        menu.autoenablesItems = false
        menu.delegate = self
        attachMenu()
        buildMenu()
        refresh()
        let center = NotificationCenter.default
        for name in [ServerProcess.stateDidChangeNotification, ServerProcess.ipcConnectedNotification] {
            center.addObserver(self, selector: #selector(workerChanged(_:)), name: name, object: nil)
        }
        center.addObserver(self, selector: #selector(languageChanged(_:)), name: AppLanguage.selectionDidChange, object: nil)
        let watcher = MenubarVisibilityWatcher { [weak self] in
            guard let self, !self.statusItem.isVisible else { return }
            self.restoreIcon()
        }
        self.watcher = watcher
        watcher.start()
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    private func title(_ key: String, _ fallback: String) -> String {
        tuningCopy(AppLanguage.current.bundle, key, fallback)
    }

    private func attachMenu() {
        statusItem.behavior = [] // not user-removable by dragging
        statusItem.isVisible = true
        statusItem.menu = menu
        statusItem.button?.setAccessibilityLabel(SumirePaths.isolatedDebugRoot == nil ? "sumire" : "sumire QA")
    }

    private func restoreIcon() {
        NSStatusBar.system.removeStatusItem(statusItem)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        attachMenu()
        refresh()
    }

    private func buildMenu() {
        menu.removeAllItems()
        header = NSMenuItem(title: "", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        setup = item("menubar.action.setup", "Continue Setup…", #selector(showSetup), "shippingbox")
        start = item("menubar.item.start_server", "Start Server", #selector(startServer), "play.circle")
        stop = item("menubar.item.stop_server", "Stop Server", #selector(stopServer), "stop.circle")
        restart = item("menubar.action.restart", "Restart Server", #selector(restartServer), "arrow.clockwise.circle")
        controlsDivider = .separator()
        menu.addItem(controlsDivider)

        connection = item("menubar.action.connect", "Connect Another App…", #selector(showConnection), "link")
        copyConnection = item("menubar.item.copy_connection", "Copy Connection", nil, "doc.on.doc")
        let copyMenu = NSMenu()
        copyMenu.autoenablesItems = false
        copyConnection.submenu = copyMenu
        _ = item("menubar.item.copy_url", "Copy API URL", #selector(copyURL), in: copyMenu)
        _ = item("menubar.item.copy_model_id", "Copy Model ID", #selector(copyModelID), in: copyMenu)
        _ = item("menubar.item.copy_api_key", "Copy API Key", #selector(copyKey), in: copyMenu)
        model = item("menubar.item.model_settings", "Model Settings…", #selector(showModel), "cpu")
        settings = item("menubar.item.settings", "Settings…", #selector(showSettings), "gearshape", shortcut: ",")
        diagnostics = item("menubar.action.diagnostics", "Status and Troubleshooting…", #selector(showDiagnostics), "stethoscope")
        settingsDivider = .separator()
        menu.addItem(settingsDivider)
        _ = item("menubar.item.about", "About sumire", #selector(showAbout), "info.circle")
        _ = item("menubar.item.quit", "Quit sumire", #selector(quitApp), "power", shortcut: "q")
    }

    private func item(_ key: String, _ fallback: String, _ action: Selector?, _ symbol: String? = nil,
                      shortcut: String = "", in destination: NSMenu? = nil) -> NSMenuItem {
        let row = NSMenuItem(title: title(key, fallback), action: action, keyEquivalent: shortcut)
        if action != nil { row.target = self }
        if let symbol { row.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) }
        (destination ?? menu).addItem(row)
        return row
    }

    func refresh() {
        let configured = services.setupComplete
        let worker = services.server
        let state = worker?.state ?? .stopped
        let busy = services.changingModel || worker?.setupTransition == true
        let issue = issueNeedsAttention(state, worker: worker)
        setup.isHidden = configured
        for row in [start, stop, restart, controlsDivider, connection, copyConnection, model, settings, diagnostics, settingsDivider] {
            row?.isHidden = !configured
        }
        start.title = issue ? title("menubar.action.retry", "Retry Starting Server") : title("menubar.item.start_server", "Start Server")
        start.isEnabled = configured && !busy && canStart(state)
        stop.isEnabled = configured && !busy && canStop(state)
        restart.isEnabled = configured && !busy && worker != nil && canRestart(state)
        copyConnection.isEnabled = !busy
        model.isEnabled = !busy
        diagnostics.title = issue ? title("menubar.action.recovery", "Show Problem and Next Steps…")
            : title("menubar.action.diagnostics", "Status and Troubleshooting…")
        let status = statusTitle(state, worker: worker)
        header.title = status
        statusItem.button?.toolTip = "sumire — \(status)"
        let symbol = issue ? "exclamationmark.circle" : "sparkles"
        let asset = worker?.effectiveMTP != nil || worker?.modelIsIdleUnloaded == true ? "MenubarFilled" : "MenubarOutline"
        let icon = (issue ? nil : NSImage(named: asset)) ?? NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        if let icon {
            icon.isTemplate = true
            icon.size = NSSize(width: 18, height: 18)
            statusItem.button?.image = icon
        } else {
            statusItem.button?.title = "S"
        }
    }

    private func canStart(_ state: ServerProcess.State) -> Bool {
        switch state {
        case .stopped, .failed, .blocked: return true
        default: return false
        }
    }

    private func canStop(_ state: ServerProcess.State) -> Bool {
        switch state {
        case .starting, .running, .unresponsive: return true
        default: return false
        }
    }

    private func canRestart(_ state: ServerProcess.State) -> Bool {
        switch state {
        case .running, .unresponsive: return true
        default: return false
        }
    }

    private func issueNeedsAttention(_ state: ServerProcess.State, worker: ServerProcess?) -> Bool {
        if services.bootstrapFailure != nil || worker?.modelLoadError != nil { return true }
        switch state {
        case .failed, .blocked, .unresponsive: return true
        default: return false
        }
    }

    private func statusTitle(_ state: ServerProcess.State, worker: ServerProcess?) -> String {
        if !services.setupComplete { return title("menubar.status.setup", "Setup is not complete") }
        if services.changingModel || worker?.setupTransition == true { return title("menubar.status.testing", "Testing model settings…") }
        if issueNeedsAttention(state, worker: worker) { return title("menubar.status.attention", "Local server needs attention") }
        switch state {
        case .stopped: return title("menubar.header.stopped", "Local server stopped")
        case .starting:
            return worker?.isRecovering == true ? title("menubar.status.recovering", "Recovering after a worker exit…")
                : title("menubar.header.starting", "Starting local server…")
        case .stopping: return title("menubar.header.stopping", "Stopping local server…")
        case .running:
            if worker?.modelIsIdleUnloaded == true { return startupText(AppLanguage.current.bundle, "idle.model_waiting", "Model idle — reloads on next request") }
            if worker?.effectiveMTP == nil { return title("setup.wizard.model_loading", "Loading model…") }
            return title("menubar.status.ready", "Ready to connect")
        default: return title("menubar.status.attention", "Local server needs attention")
        }
    }

    func menuWillOpen(_ menu: NSMenu) { if menu === self.menu { refresh() } }

    @objc private nonisolated func workerChanged(_ note: Notification) {
        let worker = note.object as? ServerProcess
        Task { @MainActor in
            if worker === self.services.server { self.refresh() }
        }
    }

    @objc private nonisolated func languageChanged(_ note: Notification) {
        Task { @MainActor in
            self.buildMenu()
            self.refresh()
        }
    }

    @objc private func showSetup() { openSetup() }
    @objc private func showSettings() { openSettings(nil) }
    @objc private func showConnection() { openSettings(.connection) }
    @objc private func showModel() { openSettings(.model) }
    @objc private func showDiagnostics() { openSettings(.diagnostics) }
    @objc private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }
    @objc private func quitApp() { quit() }

    @objc private func startServer() {
        guard !services.changingModel else { return }
        guard let worker = services.server else { retryBootstrap(); return }
        do {
            if case .blocked = worker.state {
                Task { @MainActor in _ = try? await worker.restart(force: true); refresh() }
            } else {
                _ = try worker.start()
            }
        } catch {
            NSLog("sumire: manual start failed — %@", error.localizedDescription)
        }
        refresh()
    }

    @objc private func stopServer() {
        guard !services.changingModel, let worker = services.server else { return }
        Task { @MainActor in await worker.stop(); refresh() }
    }

    @objc private func restartServer() {
        guard !services.changingModel, let worker = services.server, !worker.setupTransition else { return }
        Task { @MainActor in
            do {
                let force: Bool
                if case .unresponsive = worker.state { force = true } else { force = false }
                _ = try await worker.restart(force: force)
            } catch {
                NSLog("sumire: manual restart failed — %@", error.localizedDescription)
            }
            refresh()
        }
    }

    @objc private func copyURL() {
        let worker = services.server
        let config = services.config
        let active = worker?.isRunning == true ? worker : nil
        if let url = AppConfig.httpURL(host: active?.host ?? config.host, port: active?.port ?? config.port, path: "/v1") {
            copy(url.absoluteString)
        }
    }

    @objc private func copyModelID() { copy(services.config.selectedVariant) }

    @objc private func copyKey() {
        // Never read the Keychain or display a secret merely to build a menu.
        if let key = try? APIKeyGenerator.effectiveKey(fallback: services.config.apiKey) {
            copy(key)
        } else {
            openSettings(.connection)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
