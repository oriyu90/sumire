// AppDelegate — accessory app lifecycle, native status item, worker and setup.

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
    private var terminationInProgress = false
    private var terminationReady = false

    func requestQuit() {
        guard !terminationInProgress else { return }
        terminationInProgress = true
        server?.beginShutdown()
        controlServer?.stop()
        Task { @MainActor in
            await welcomeController?.prepareForTermination()
            await server?.stop(timeout: 6)
            terminationReady = true
            NSApp.terminate(nil)
        }
    }

    /// Bring the main Settings window forward. If SwiftUI hasn't materialised
    /// the NSWindow yet, send the `sumireapp://main` URL back to this bundle.
    func presentAppView() {
        guard !terminationInProgress else { return }
        guard services.setupComplete else { showPendingSetup(); return }
        NSApp.activate(ignoringOtherApps: true)
        if let main = mainAppViewWindow() {
            if main.isMiniaturized { main.deminiaturize(nil) }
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

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        SignalHandlers.shared.install { [weak self] in self?.requestQuit() }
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

        services.setupComplete = AppConfig.hasExistingConfig && AppLanguage.stored != nil
        menubar = makeMenubar()
        if services.setupComplete {
            bootstrapServer(config: config, shouldStart: config.autoStartOnLaunch)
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
        self.server = server
        services.bind(server: server)
        services.bootstrapFailure = nil
        menubar?.refresh()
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
                guard let finishedServer else {
                    self.bootstrapServer(config: config, shouldStart: config.autoStartOnLaunch)
                    return
                }
                self.bindServer(finishedServer)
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
                status: "stopped",
                state: server.state,
                server: server,
                message: "sumire stopped"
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
