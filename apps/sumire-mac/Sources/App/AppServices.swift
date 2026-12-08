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
    let updates = UpdateController()
    var requestedSection: SettingsSection?
    var relaunchApp: (() -> Void)?

    func updateConfig(_ newConfig: AppConfig) {
        config = newConfig
    }
}
