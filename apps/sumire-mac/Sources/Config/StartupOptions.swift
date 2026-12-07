import AppKit
import ServiceManagement
import SwiftUI

func startupText(_ strings: Bundle, _ key: String, _ fallback: String) -> String {
    strings.localizedString(forKey: key, value: fallback, table: "Startup")
}

/// macOS owns the login item; settings.json is not the source of truth.
@MainActor
enum LoginLaunch {
    enum Status: Equatable {
        case off, enabled, needsApproval, unavailable

        var requested: Bool { self == .enabled || self == .needsApproval }
    }

    static var available: Bool {
        #if DEBUG
        return false // No login-item writes from a debug/isolated build.
        #else
        let bundle = Bundle.main.bundleURL
        // A mounted DMG or a translocated copy is not a durable login item.
        guard bundle.pathExtension == "app",
              let readOnly = try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]).volumeIsReadOnly else { return false }
        return !readOnly
        #endif
    }

    static var status: Status {
        guard available else { return .unavailable }
        switch SMAppService.mainApp.status {
        case .enabled: return .enabled
        case .requiresApproval: return .needsApproval
        case .notRegistered, .notFound: return .off
        @unknown default: return .unavailable
        }
    }

    /// Only call for an explicit user's choice, never automatically at launch.
    static func apply(_ enabled: Bool) throws {
        let before = status
        guard before != .unavailable else { throw CocoaError(.featureUnsupported) }
        guard before.requested != enabled else { return }
        if enabled { try SMAppService.mainApp.register() }
        else { try SMAppService.mainApp.unregister() }
        guard status.requested == enabled else { throw CocoaError(.featureUnsupported) }
    }

    static func notice(_ status: Status, in strings: Bundle) -> String {
        switch status {
        case .off: return startupText(strings, "login.off", "Off")
        case .enabled: return startupText(strings, "login.on", "Enabled")
        case .needsApproval:
            return startupText(strings, "login.approval", "Allow sumire in System Settings → General → Login Items & Extensions to finish enabling launch at login.")
        case .unavailable:
            return startupText(strings, "login.unavailable", "Open the installed copy of sumire to change this option.")
        }
    }

    static func showSetupNotice(_ text: String, offerSettings: Bool, in strings: Bundle) {
        let alert = NSAlert()
        alert.messageText = startupText(strings, "login.title", "Open sumire at Mac login")
        alert.informativeText = text
        alert.addButton(withTitle: startupText(strings, "login.ok", "OK"))
        if offerSettings {
            alert.addButton(withTitle: startupText(strings, "login.open_settings", "Open Login Items"))
        }
        if alert.runModal() == .alertSecondButtonReturn, offerSettings { SMAppService.openSystemSettingsLoginItems() }
    }

    static func openSettings() { SMAppService.openSystemSettingsLoginItems() }
}

struct ModelIdleControls: View {
    @Binding var text: String
    let strings: Bundle

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            LabeledContent(startupText(strings, "idle.label", "Unload after (minutes)")) {
                TextField(startupText(strings, "idle.label", "Unload after (minutes)"), text: $text)
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .frame(width: 88)
                    .monospacedDigit()
            }
            HStack(spacing: 8) {
                Button(startupText(strings, "idle.always", "Keep in memory")) { text = "0" }
                Button(startupText(strings, "idle.fifteen", "15 minutes")) { text = "15" }
                Button(startupText(strings, "idle.sixty", "60 minutes")) { text = "60" }
            }
            .buttonStyle(.bordered)
            Text(startupText(strings, "idle.guide", "0 keeps the model in memory while the service is running (default). Try 15 minutes if you need memory back for other apps. An answer in progress is not interrupted. Your next request reloads the model, so its first answer will take longer."))
                .font(.callout).foregroundStyle(.secondary)
            if AppConfig.validatedIdleMinutes(text) == nil {
                Label(startupText(strings, "idle.invalid", "Enter a whole number from 0 to 1,440 minutes (24 hours)."), systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.red)
            } else {
                Text(startupText(strings, "idle.range", "Range: 0–1,440 minutes (24 hours). Model files are not deleted."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}
