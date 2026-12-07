// AppDelegate — application lifecycle, menubar, server bootstrap, signal handlers.
// The main Settings window is a SwiftUI `Window` scene declared in SumireApp.swift.

import AppKit
import SwiftUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var server: ServerProcess?
    private var menubar: MenubarController?
    private var controlServer: AppControlServer?
    let services = AppServices()

    private var welcomeController: WelcomeWindowController?
    private var welcomeCloseObserver: NSObjectProtocol?

    /// Set true by `requestQuit()` to permit real termination.
    /// The menubar's "Quit sumire" item flips this flag before terminating.
    private var explicitQuitRequested: Bool = false

    /// Set true by `hideWindowsAndDropDockIcon()` so willCloseNotification
    /// knows this close was app-initiated (Cmd-Q / Dock Quit) and should
    /// drop the Dock icon. When false, close came from red traffic-light button.
    private var dropDockIconOnNextClose: Bool = false

    /// "Show Dock Icon" preference. While true, every `.accessory` drop is
    /// suppressed so the Dock icon stays up with no window open.
    private var dockIconAlwaysVisible: Bool {
        MenubarMetricPrefs.showDockIcon
    }

    private var lastAppliedDockIconPref: Bool?

    func requestQuit() {
        explicitQuitRequested = true
        NSApp.terminate(nil)
    }

    /// Cmd-Q / Dock → Quit path: hide every titled window AND set
    /// `.accessory` so the Dock icon vanishes. Server + menubar stay alive.
    func hideWindowsAndDropDockIcon() {
        dropDockIconOnNextClose = true
        var hidAny = false
        for win in NSApp.windows where win.styleMask.contains(.titled) && win.isVisible {
            if welcomeController?.cancelIfOwning(win) == true { continue }
            win.close()
            if win.isVisible { win.orderOut(nil) }
            hidAny = hidAny || !win.isVisible
        }
        let stillVisible = NSApp.windows.contains { $0.styleMask.contains(.titled) && $0.isVisible }
        if !stillVisible, !dockIconAlwaysVisible {
            NSApp.setActivationPolicy(.accessory)
        }
        dropDockIconOnNextClose = false
        _ = hidAny
    }

    /// Bring the main Settings window forward. If SwiftUI hasn't materialised
    /// the NSWindow yet, send the `sumireapp://main` URL back to this bundle.
    func presentAppView() {
        guard services.setupComplete else { showPendingSetup(); return }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
        NSApp.activate(ignoringOtherApps: true)
        if let main = mainAppViewWindow() {
            main.titleVisibility = .hidden
            main.makeKeyAndOrderFront(nil)
            return
        }
        if let url = URL(string: "sumireapp://main") {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            configuration.createsNewApplicationInstance = false
            NSWorkspace.shared.open(
                [url],
                withApplicationAt: Bundle.main.bundleURL,
                configuration: configuration
            ) { _, error in
                if let error {
                    NSLog("sumire: failed to open main window: \(error)")
                }
            }
        }
    }

    private func mainAppViewWindow() -> NSWindow? {
        NSApp.windows.first { window in
            window.identifier?.rawValue.contains("main") == true
        }
    }

    nonisolated func applicationWillFinishLaunching(_ notification: Notification) {
        // Regular policy until status item registers; flip to Accessory after.
        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.regular)
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installWindowObservers()
        lastAppliedDockIconPref = dockIconAlwaysVisible
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(defaultsDidChange(_:)),
            name: UserDefaults.didChangeNotification,
            object: UserDefaults.standard
        )
        services.relaunchApp = { [weak self] in self?.relaunch() }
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

        let config = AppConfig.load()
        services.updateConfig(config)

        if AppConfig.hasExistingConfig && AppLanguage.stored != nil {
            services.setupComplete = true
            bootstrapServer(config: config)
            scheduleAccessoryPolicyFlip()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            presentWelcome()
        }
    }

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

    private func makeMenubar(
        server: ServerProcess?,
        config: AppConfig,
        lastError: Error? = nil
    ) -> MenubarController {
        MenubarController(
            server: server,
            config: config,
            updates: services.updates,
            lastError: lastError,
            client: services.client,
            openModelSettings: { [weak self] id in
                guard let self else { return }
                self.services.modelDetailID = id
                self.services.requestedSection = .model
                self.presentAppView()
            },
            openAppView: { [weak self] in self?.presentAppView() },
            openAppearanceSettings: { [weak self] in
                guard let self else { return }
                self.services.requestedSection = .appearance
                self.presentAppView()
            },
            openDiagnosticsSettings: { [weak self] in
                guard let self else { return }
                self.services.requestedSection = .diagnostics
            },
            requestQuit: { [weak self] in self?.requestQuit() }
        )
    }

    @objc nonisolated private func defaultsDidChange(_ note: Notification) {
        Task { @MainActor in
            self.applyDockIconPreference()
        }
    }

    private func applyDockIconPreference() {
        let pref = dockIconAlwaysVisible
        guard pref != lastAppliedDockIconPref else { return }
        lastAppliedDockIconPref = pref

        if pref {
            if NSApp.activationPolicy() != .regular {
                NSApp.setActivationPolicy(.regular)
            }
            return
        }
        let anyVisible = NSApp.windows.contains { $0.isVisible && isAppOwnedWindow($0) }
        if !anyVisible, NSApp.activationPolicy() != .accessory {
            NSApp.setActivationPolicy(.accessory)
        }
    }

    private func bootstrapServer(config: AppConfig) {
        do {
            let runtime = try PythonRuntime.resolve()
            let server = ServerProcess(
                runtime: runtime,
                bindAddress: config.bindAddress,
                port: config.port,
                basePath: URL(fileURLWithPath: config.basePath, isDirectory: true)
            )
            self.server = server
            self.menubar = makeMenubar(server: server, config: config)
            services.bind(server: server)

            SignalHandlers.shared.install { [weak server] in
                server?.reapSync()
            }

            if config.autoStartOnLaunch {
                switch try server.start() {
                case .started, .alreadyRunning:
                    break
                case .portConflict:
                    break
                }
            }
        } catch {
            self.menubar = makeMenubar(server: nil, config: config, lastError: error)
            NSLog("sumire: server bootstrap failed — \(error)")
        }
    }

    private func scheduleAccessoryPolicyFlip() {
        DispatchQueue.main.async { [weak self] in
            guard self?.dockIconAlwaysVisible != true else { return }
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate(ignoringOtherApps: true)
        }
    }

    // MARK: - Dock-icon toggle via NSWindow observers

    private func installWindowObservers() {
        let center = NotificationCenter.default
        center.addObserver(self,
                           selector: #selector(windowDidBecomeMainNotification(_:)),
                           name: NSWindow.didBecomeMainNotification,
                           object: nil)
        center.addObserver(self,
                           selector: #selector(windowWillCloseNotification(_:)),
                           name: NSWindow.willCloseNotification,
                           object: nil)
    }

    @objc private func windowDidBecomeMainNotification(_ notif: Notification) {
        guard let win = notif.object as? NSWindow, isAppOwnedWindow(win) else { return }
        if win.identifier?.rawValue.contains("main") == true,
           win.titleVisibility != .hidden {
            win.titleVisibility = .hidden
        }
        if NSApp.activationPolicy() != .regular {
            NSApp.setActivationPolicy(.regular)
        }
    }

    @objc private func windowWillCloseNotification(_ notif: Notification) {
        guard let win = notif.object as? NSWindow, isAppOwnedWindow(win) else { return }
        let shouldDropDockIcon = dropDockIconOnNextClose
        DispatchQueue.main.async {
            let stillVisible = NSApp.windows.contains { other in
                other !== win && other.isVisible && self.isAppOwnedWindow(other)
            }
            if !stillVisible, shouldDropDockIcon, !self.dockIconAlwaysVisible {
                NSApp.setActivationPolicy(.accessory)
            }
        }
    }

    private func isAppOwnedWindow(_ win: NSWindow) -> Bool {
        guard win.styleMask.contains(.titled) else { return false }
        guard !win.isExcludedFromWindowsMenu else { return false }
        return true
    }

    // MARK: - Welcome wizard

    func showPendingSetup() {
        guard !services.setupComplete else { return }
        welcomeController?.bringToFront()
    }

    private func showModelSetup() {
        guard services.setupComplete else { return }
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
                guard let finishedServer else {
                    self.bootstrapServer(config: config)
                    return
                }
                if self.server === finishedServer { return }
                self.server = finishedServer
                SignalHandlers.shared.install { [weak finishedServer] in
                    finishedServer?.reapSync()
                }
                self.menubar = self.makeMenubar(
                    server: finishedServer,
                    config: self.services.config
                )
            }
        )
        self.welcomeController = controller

        welcomeCloseObserver = NotificationCenter.default.addObserver(
            forName: WelcomeWindowController.willCloseNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.welcomeDidClose()
            }
        }

        controller.show()
    }

    private func welcomeDidClose() {
        if let observer = welcomeCloseObserver {
            NotificationCenter.default.removeObserver(observer)
            welcomeCloseObserver = nil
        }
        welcomeController = nil
        if services.changingModel {
            services.changingModel = false
            return
        }

        guard server != nil else {
            explicitQuitRequested = true
            NSApp.terminate(nil)
            return
        }

        scheduleAccessoryPolicyFlip()
    }

    func applicationWillTerminate(_ notification: Notification) {
        NotificationCenter.default.removeObserver(self)
        controlServer?.stop()
        controlServer = nil
        server?.reapSync(timeout: 8)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false  // Menubar app — never quit on window close
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if explicitQuitRequested { return .terminateNow }
        if Self.isSystemQuitEvent(NSAppleEventManager.shared().currentAppleEvent) {
            return .terminateNow
        }
        hideWindowsAndDropDockIcon()
        return .terminateCancel
    }

    nonisolated static func isSystemQuitEvent(_ event: NSAppleEventDescriptor?) -> Bool {
        guard let event,
              event.eventClass == AEEventClass(kCoreEventClass),
              event.eventID == AEEventID(kAEQuitApplication)
        else { return false }
        let keyword = AEKeyword(kAEQuitReason)
        guard let reason = event.attributeDescriptor(forKeyword: keyword)
            ?? event.paramDescriptor(forKeyword: keyword)
        else { return false }
        let systemReasons = [
            OSType(kAEQuitAll), OSType(kAEShutDown),
            OSType(kAERestart), OSType(kAEReallyLogOut),
        ]
        return systemReasons.contains(reason.typeCodeValue)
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
        guard let server else {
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
                status: "stopped",
                state: server.state,
                server: server,
                message: "sumire stopped"
            )

        case .restart:
            await server.stop()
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
        }
    }
}
