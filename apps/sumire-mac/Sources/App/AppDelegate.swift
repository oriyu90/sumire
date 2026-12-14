// AppDelegate — accessory app lifecycle, native status item, worker and setup.

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var server: ServerProcess? { services.server }
    private var menubar: MenubarController?
    private var controlServer: AppControlServer?
    let services = AppServices()

    private var welcomeController: WelcomeWindowController?
    private var settingsWindow: NSWindow?
    private var pendingSettingsURL = false
    #if DEBUG
    private var runtimeDiagnostics: RuntimeDiagnostics?
    #endif
    private var terminationInProgress = false
    private var terminationReady = false

    func requestQuit() {
        guard !terminationInProgress else { return }
        terminationInProgress = true
        server?.beginShutdown()
        controlServer?.stop()
        Task { @MainActor in
            await welcomeController?.prepareForTermination()
            await server?.stop()
            terminationReady = true
            NSApp.terminate(nil)
        }
    }

    @objc func presentAppView() {
        guard !terminationInProgress else { return }
        if let welcomeController { welcomeController.bringToFront(); return }
        guard services.setupComplete else { showPendingSetup(); return }
        let window = settingsWindow ?? makeSettingsWindow()
        window.title = tuningCopy(AppLanguage.current.bundle, "app.settings.open", "Settings")
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    private func makeSettingsWindow() -> NSWindow {
        let host = NSHostingController(rootView: SettingsView().environment(services))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.tabbingMode = .disallowed
        window.isReleasedWhenClosed = false
        window.contentMinSize = NSSize(width: 656, height: 420)
        window.setContentSize(NSSize(width: 880, height: 620))
        window.center()
        settingsWindow = window
        return window
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard urls.contains(where: {
            $0.scheme == ProductIdentity.urlScheme && $0.host == "main"
        }) else { return }
        if menubar == nil { pendingSettingsURL = true }
        else { presentAppView() }
    }

    private func updateActivationPolicy() {
        let policy: NSApplication.ActivationPolicy = welcomeController == nil ? .accessory : .regular
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
        #if DEBUG
        publishRuntimeDiagnostics()
        #endif
    }

    private func installMainMenu() {
        let menu = NSMenu()
        let application = NSMenuItem()
        let actions = NSMenu()
        application.submenu = actions
        menu.addItem(application)
        let settings = NSMenuItem(title: tuningCopy(AppLanguage.current.bundle, "app.settings.command", "Settings…"),
                                  action: #selector(presentAppView), keyEquivalent: ",")
        settings.target = self
        actions.addItem(settings)
        actions.addItem(.separator())
        actions.addItem(withTitle: tuningCopy(AppLanguage.current.bundle, "menubar.item.quit", "Quit sumire"),
                        action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        let edit = NSMenuItem()
        let editActions = NSMenu(title: String(localized: "Edit"))
        edit.submenu = editActions
        menu.addItem(edit)
        editActions.addItem(withTitle: String(localized: "Undo"), action: Selector("undo:"), keyEquivalent: "z")
        let redo = editActions.addItem(withTitle: String(localized: "Redo"), action: Selector("redo:"), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        editActions.addItem(.separator())
        editActions.addItem(withTitle: String(localized: "Cut"), action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editActions.addItem(withTitle: String(localized: "Copy"), action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editActions.addItem(withTitle: String(localized: "Paste"), action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editActions.addItem(withTitle: String(localized: "Select All"), action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        let window = NSMenuItem()
        let windowActions = NSMenu(title: String(localized: "Window"))
        window.submenu = windowActions
        menu.addItem(window)
        windowActions.addItem(withTitle: String(localized: "Close"),
                              action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        NSApp.mainMenu = menu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        #if DEBUG
        runtimeDiagnostics = RuntimeDiagnostics.make()
        if runtimeDiagnostics != nil {
            NotificationCenter.default.addObserver(self, selector: #selector(runtimeStateChanged(_:)),
                                                   name: ServerProcess.stateDidChangeNotification, object: nil)
        }
        #endif
        SignalHandlers.shared.install { [weak self] in self?.requestQuit() }
        services.relaunchApp = { [weak self] in self?.relaunch() }
        if Bundle.main.bundleIdentifier == ProductIdentity.bundleID, LoginLaunch.available {
            services.requestUninstall = { [weak self] mode in self?.confirmUninstall(mode) }
        }
        services.showModelSetup = { [weak self] in self?.showModelSetup() }
        services.updates.setTerminateForUpdate { [weak self] in
            self?.requestQuit()
        }
        services.updates.setPresentUpdateConfirmation { [weak self] in
            self?.presentAppView()
        }
        if !isRunningUnitTests, SumirePaths.isolatedDebugRoot == nil {
            startControlServer()
        }

        let config = services.config

        services.setupComplete = AppConfig.hasExistingConfig && AppLanguage.stored != nil
        menubar = makeMenubar()
        if services.setupComplete {
            bootstrapServer(config: config, shouldStart: config.autoStartOnLaunch)
        } else {
            presentWelcome()
        }
        updateActivationPolicy()
        if pendingSettingsURL { presentAppView() }
    }

    #if DEBUG
    @objc private func runtimeStateChanged(_ notification: Notification) {
        if notification.object as? ServerProcess === server { publishRuntimeDiagnostics() }
    }

    private func publishRuntimeDiagnostics() {
        runtimeDiagnostics?.publish(server: server, policy: NSApp.activationPolicy())
    }
    #endif

    private func startControlServer() {
        let control = AppControlServer()
        control.handler = self
        do {
            try control.start()
            self.controlServer = control
        } catch {
            NSLog("sumire: app-control server failed to start — \(error)")
        }
    }

    private var isRunningUnitTests: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    private func makeMenubar() -> MenubarController {
        MenubarController(
            services: services,
            openSetup: { [weak self] in self?.showPendingSetup() },
            openSettings: { [weak self] section in
                guard let self else { return }
                self.services.requestedSection = section
                self.presentAppView()
            },
            retryBootstrap: { [weak self] in
                guard let self, !self.terminationInProgress, self.services.setupComplete, self.server == nil else { return }
                self.bootstrapServer(config: self.services.config, shouldStart: true)
            },
            quit: { [weak self] in self?.requestQuit() }
        )
    }

    private func bindServer(_ server: ServerProcess) {
        services.server?.onGenerationCompleted = nil
        server.onGenerationCompleted = { [weak self] sample in
            self?.services.dashboardHistory.record(sample)
        }
        services.server = server
        services.bootstrapFailure = nil
        menubar?.refresh()
        #if DEBUG
        publishRuntimeDiagnostics()
        #endif
    }

    private func bootstrapServer(config: AppConfig, shouldStart: Bool) {
        do {
            let server = ServerProcess(
                runtime: try PythonRuntime.resolve(),
                bindAddress: config.bindAddress,
                port: config.port,
                basePath: URL(fileURLWithPath: config.basePath, isDirectory: true)
            )
            bindServer(server)
            if shouldStart { _ = try server.start() }
        } catch {
            if server == nil { services.bootstrapFailure = error.localizedDescription }
            menubar?.refresh()
            NSLog("sumire: server bootstrap failed — \(error)")
        }
    }

    // MARK: - Welcome wizard

    func showPendingSetup() {
        guard !terminationInProgress, !services.setupComplete else { return }
        if let welcomeController {
            welcomeController.bringToFront()
        } else {
            presentWelcome()
        }
    }

    private func showModelSetup() {
        guard !terminationInProgress, services.setupComplete else { return }
        if let welcomeController { welcomeController.bringToFront(); return }
        services.changingModel = true
        presentWelcome(reconfiguring: true)
    }

    private func presentWelcome(reconfiguring: Bool = false) {
        let controller = WelcomeWindowController(
            services: services, reconfiguring: reconfiguring,
            didFinish: { [weak self] config, finishedServer in
                guard let self else { return }
                self.services.setupComplete = true
                // The wizard saved the new location and tuning on disk; keep the in-memory copy in step.
                self.services.updateConfig(config)
                guard let finishedServer else {
                    self.bootstrapServer(config: config, shouldStart: config.autoStartOnLaunch)
                    return
                }
                self.bindServer(finishedServer)
            },
            didClose: { [weak self] in self?.welcomeDidClose() }
        )
        self.welcomeController = controller
        updateActivationPolicy()
        controller.show()
    }

    private func welcomeDidClose() {
        welcomeController = nil
        updateActivationPolicy()
        services.changingModel = false
        menubar?.refresh()
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        controlServer?.stop()
        controlServer = nil
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        guard !flag else { return true }
        presentAppView()
        return false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if terminationReady { return .terminateNow }
        // AppKit runs a nested modal loop for .terminateLater. A Swift task
        // queued onto the main executor here can starve in that loop, e.g.
        // when quitting from a main-queue callback. Return before draining.
        requestQuit()
        return .terminateCancel
    }

    private func confirmUninstall(_ mode: UninstallPlan.Mode) {
        guard !terminationInProgress, !services.changingModel, let settingsWindow else { return }
        let strings = AppLanguage.current.bundle
        let plan: UninstallPlan
        do {
            guard Bundle.main.bundleIdentifier == ProductIdentity.bundleID,
                  URL(fileURLWithPath: services.config.basePath).standardizedFileURL.path == SumirePaths.applicationSupportRoot.path
            else { throw UninstallPlan.Failure.unsupportedLocation }
            let profiles = try LocalModelImport.supportedVariants.map {
                try LocalModelImport.bundledProfile(variant: $0)
            }
            plan = try UninstallPlan.make(
                mode: mode, app: Bundle.main.bundleURL,
                appDirectories: [URL(fileURLWithPath: "/Applications"), SumirePaths.homeDirectory.appendingPathComponent("Applications")],
                root: SumirePaths.applicationSupportRoot, cache: SumirePaths.cachesRoot,
                modelRoots: services.config.modelDirs.filter { $0.hasPrefix("/") }.map { URL(fileURLWithPath: $0) },
                profiles: profiles
            )
        } catch {
            showUninstallMessage(tuningCopy(strings, "uninstall.not_safe", "No files were moved. Use an installed copy and the standard app data location. If any targets have been moved or linked, remove them manually instead."))
            return
        }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = mode == .keepModels
            ? tuningCopy(strings, "uninstall.keep", "Uninstall sumire (Keep Models)…")
            : tuningCopy(strings, "uninstall.models", "Uninstall sumire and Managed Models…")
        var details = tuningCopy(strings, "uninstall.confirm", "The app and its settings and caches will move to the Trash. Its API key and login registration will be removed. The Trash will not be emptied.")
        if mode == .keepModels {
            details += "\n\n" + tuningCopy(strings, "uninstall.keeps", "All model files will be kept.")
        } else {
            details += "\n\n" + tuningCopy(strings, "uninstall.preserves_originals", "Imported original models and externally stored downloads that cannot be verified will be kept.")
            if !plan.models.isEmpty { details += "\n" + plan.models.map { $0.url.path }.joined(separator: "\n") }
        }
        alert.informativeText = details
        let cancel = alert.addButton(withTitle: tuningCopy(strings, "uninstall.cancel", "Cancel"))
        cancel.keyEquivalent = "\u{1b}"
        let remove = alert.addButton(withTitle: tuningCopy(strings, "uninstall.action", "Move to Trash"))
        remove.hasDestructiveAction = true
        remove.keyEquivalent = ""
        alert.beginSheetModal(for: settingsWindow) { [weak self] response in
            if response == .alertSecondButtonReturn {
                Task { @MainActor in await self?.uninstall(plan) }
            }
        }
    }

    private func uninstall(_ plan: UninstallPlan) async {
        guard !terminationInProgress, !services.changingModel else { return }
        terminationInProgress = true
        services.uninstalling = true
        server?.beginShutdown()
        await server?.stop()
        let strings = AppLanguage.current.bundle
        do {
            guard server == nil || server?.state == .stopped else { throw UninstallPlan.Failure.workerRunning }
            try plan.perform(trash: { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) },
                             removeRegistration: {
                try LoginLaunch.apply(false)
                try APIKeyGenerator.delete()
                UserDefaults.standard.removePersistentDomain(forName: ProductIdentity.bundleID)
            })
            controlServer?.stop()
            terminationReady = true
            NSApp.terminate(nil)
        } catch {
            terminationInProgress = false
            services.uninstalling = false
            showUninstallMessage(tuningCopy(strings, "uninstall.incomplete", "Uninstall did not finish. Some items may already be in the Trash. Check the Trash and Login Items before retrying. Quit and reopen sumire if you want to use the server again."))
        }
    }

    private func showUninstallMessage(_ message: String) {
        guard let settingsWindow else { return }
        let alert = NSAlert()
        alert.messageText = ProductIdentity.displayName
        alert.informativeText = message
        alert.addButton(withTitle: tuningCopy(AppLanguage.current.bundle, "uninstall.ok", "OK"))
        alert.beginSheetModal(for: settingsWindow)
    }

    func relaunch() {
        let script = """
            i=0; while /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null && [ $i -lt 300 ]; \
            do /bin/sleep 0.2; i=$((i+1)); done; \
            /bin/kill -0 \(ProcessInfo.processInfo.processIdentifier) 2>/dev/null || /usr/bin/open "$0"
            """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, Bundle.main.bundlePath]
        do {
            try helper.run()
        } catch {
            NSLog("sumire: relaunch helper failed to start: \(error)")
            return
        }
        requestQuit()
    }
}

// MARK: - AppControlHandling

protocol AppControlHandling: Sendable {
    func handleAppControl(_ command: AppControlServer.Command) async -> AppControlServer.Response
}

extension AppDelegate: AppControlHandling {
    func handleAppControl(_ command: AppControlServer.Command) async -> AppControlServer.Response {
        guard !terminationInProgress, let server else {
            return AppControlServer.Response(
                status: "unavailable",
                state: .stopped,
                server: nil,
                message: "Managed server is unavailable. Complete the sumire first-run setup in the app."
            )
        }

        if server.setupTransition && command != .status {
            return AppControlServer.Response(status: "unavailable", state: server.state, server: server,
                                             message: "Model setup is testing the new configuration.")
        }
        switch command {
        case .status:
            return AppControlServer.Response(status: "ok", state: server.state, server: server, message: nil)

        case .start:
            do {
                switch try server.start() {
                case .started:
                    return AppControlServer.Response(status: "starting", state: server.state, server: server, message: nil)
                case .alreadyRunning:
                    return AppControlServer.Response(status: "running", state: server.state, server: server, message: nil)
                case .portConflict(let conflict):
                    let pid = conflict.pid.map(String.init) ?? "unknown"
                    return AppControlServer.Response(
                        status: "port_conflict",
                        state: server.state,
                        server: server,
                        message: "Port \(server.port) is in use by PID \(pid)."
                    )
                }
            } catch {
                return AppControlServer.Response(
                    status: "error",
                    state: server.state,
                    server: server,
                    message: String(describing: error)
                )
            }

        case .stop:
            await server.stop()
            return AppControlServer.Response(
                status: server.state == .stopped ? "stopped" : "unavailable",
                state: server.state,
                server: server,
                message: server.state == .stopped ? "sumire stopped" : "The worker has not stopped."
            )

        case .restart:
            do {
                switch try await server.restart() {
                case .started:
                    return AppControlServer.Response(status: "starting", state: server.state, server: server, message: nil)
                case .alreadyRunning:
                    return AppControlServer.Response(status: "running", state: server.state, server: server, message: nil)
                case .portConflict(let conflict):
                    let pid = conflict.pid.map(String.init) ?? "unknown"
                    return AppControlServer.Response(
                        status: "port_conflict",
                        state: server.state,
                        server: server,
                        message: "Port \(server.port) is in use by PID \(pid)."
                    )
                }
            } catch {
                return AppControlServer.Response(
                    status: "error",
                    state: server.state,
                    server: server,
                    message: String(describing: error)
                )
            }
        }
    }
}
