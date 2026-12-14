import Observation

@MainActor
@Observable
final class AppServices {
    var config = AppConfig.load()
    var setupComplete = false
    var bootstrapFailure: String?
    var changingModel = false
    var showModelSetup: (() -> Void)?
    var server: ServerProcess?
    var dashboardHistory = DashboardHistory()
    var uninstalling = false
    var requestUninstall: ((UninstallPlan.Mode) -> Void)?
    let updates = UpdateController()
    var requestedSection: SettingsSection?
    var relaunchApp: (() -> Void)?

    func updateConfig(_ newConfig: AppConfig) {
        config = newConfig
    }
}
