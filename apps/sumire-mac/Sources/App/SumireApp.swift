// SwiftUI shell. The main Settings window is a `Window` scene managed by SwiftUI.
// AppDelegate stays in charge of the menubar + server bootstrap + Welcome wizard.

import Darwin
import SwiftUI

@main
enum SumireEntryPoint {
    static func main() {
        do {
            if let request = try UpdateInstaller.workerRequest(from: CommandLine.arguments) {
                exit(UpdateInstaller.runWorker(request))
            }
        } catch {
            NSLog("sumire: invalid updater worker invocation: %@", error.localizedDescription)
            exit(EXIT_FAILURE)
        }

        SumireApp.main()
    }
}

struct SumireApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Window(String(localized: "app.settings.open", defaultValue: "Settings", bundle: AppLanguage.current.bundle), id: "main") {
            if appDelegate.services.setupComplete {
                SettingsView().environment(appDelegate.services)
            } else {
                ContentUnavailableView {
                    Label(String(localized: "setup.wizard.incomplete", defaultValue: "Finish the initial setup first.", bundle: AppLanguage.current.bundle), systemImage: "shippingbox")
                } actions: {
                    Button(String(localized: "setup.wizard.show_setup", defaultValue: "Show Setup", bundle: AppLanguage.current.bundle)) {
                        appDelegate.showPendingSetup()
                    }
                }
                .frame(minWidth: 400, minHeight: 240)
            }
        }
        .defaultLaunchBehavior(.suppressed)
        .handlesExternalEvents(matching: ["main"])
        .defaultSize(width: 880, height: 620)
        .windowResizability(.contentMinSize)
        // Replace the system "Quit sumire" command (Cmd-Q from the in-app menu).
        // Cmd-Q hides every visible window AND drops the Dock icon — same path
        // as Dock → Quit (`applicationShouldTerminate`). The menubar status
        // item's "Quit sumire" remains the only in-app path to fully terminate.
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .appSettings) {
                Button(String(localized: "app.settings.command", defaultValue: "Settings…", bundle: AppLanguage.current.bundle)) {
                    appDelegate.presentAppView()
                }
                .keyboardShortcut(",", modifiers: .command)
            }
            CommandGroup(replacing: .appTermination) {
                Button(String(localized: "app.command.close_window",
                              defaultValue: "Close Window",
                              comment: "App menu command that hides all windows and drops the Dock icon")) {
                    appDelegate.hideWindowsAndDropDockIcon()
                }
                .keyboardShortcut("q", modifiers: .command)
            }
        }
    }
}
