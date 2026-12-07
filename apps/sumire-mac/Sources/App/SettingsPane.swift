import SwiftUI

// MARK: - Settings sidebar grouping
//
// docs/DESIGN.md: the settings workspace uses a grouped native sidebar for its
// existing destinations. Groups only re-organize the current navigation; every
// SettingsSection destination, its icon, and its pane keep working unchanged.

/// Native sidebar sections that group the existing `SettingsSection`
/// destinations. Order inside a group follows `SettingsSection.allCases`.
enum SettingsGroup: String, CaseIterable, Identifiable {
    case basics
    case model
    case service

    var id: String { rawValue }

    /// Section header shown above the group's rows. The English fallback keeps
    /// the sidebar readable until the key lands in every Localizable.strings.
    var title: String {
        switch self {
        case .basics:
            return String(localized: "settings.section.group.basics",
                          defaultValue: "Basics",
                          bundle: AppLanguage.current.bundle)
        case .model:
            return String(localized: "settings.section.group.model",
                          defaultValue: "Model",
                          bundle: AppLanguage.current.bundle)
        case .service:
            return String(localized: "settings.section.group.service",
                          defaultValue: "Service",
                          bundle: AppLanguage.current.bundle)
        }
    }

    /// The destinations inside this group.
    var sections: [SettingsSection] {
        switch self {
        case .basics: return [.general, .startup, .appearance]
        case .model: return [.model, .storage, .generation]
        case .service: return [.connection, .diagnostics]
        }
    }
}

extension SettingsSection {
    /// The sidebar group containing this destination. `nil` destinations are
    /// listed ungrouped after all groups (currently only Maintenance).
    var group: SettingsGroup? {
        SettingsGroup.allCases.first { $0.sections.contains(self) }
    }

    /// Ungrouped destinations, rendered after every grouped section.
    static var ungrouped: [SettingsSection] {
        allCases.filter { $0.group == nil }
    }

    /// One-line purpose shown under the pane heading so each destination says
    /// where the user is (BAMA mac-design: clear pane headings).
    var subtitle: String? {
        switch self {
        case .general:
            return String(localized: "settings.subtitle.general",
                          defaultValue: "App language and default behavior.",
                          bundle: AppLanguage.current.bundle)
        case .startup:
            return String(localized: "settings.subtitle.startup",
                          defaultValue: "How sumire starts and stops.",
                          bundle: AppLanguage.current.bundle)
        case .appearance:
            return String(localized: "settings.subtitle.appearance",
                          defaultValue: "Where sumire shows while running.",
                          bundle: AppLanguage.current.bundle)
        case .model:
            return String(localized: "settings.subtitle.model",
                          defaultValue: "The checkpoint sumire serves.",
                          bundle: AppLanguage.current.bundle)
        case .storage:
            return String(localized: "settings.subtitle.storage",
                          defaultValue: "Where model files live on this Mac.",
                          bundle: AppLanguage.current.bundle)
        case .generation:
            return String(localized: "settings.subtitle.generation",
                          defaultValue: "Options applied on the next worker start.",
                          bundle: AppLanguage.current.bundle)
        case .connection:
            return String(localized: "settings.subtitle.connection",
                          defaultValue: "How other apps reach the local API.",
                          bundle: AppLanguage.current.bundle)
        case .diagnostics:
            return String(localized: "settings.subtitle.diagnostics",
                          defaultValue: "Current worker state and logs.",
                          bundle: AppLanguage.current.bundle)
        case .maintenance:
            return String(localized: "settings.subtitle.maintenance",
                          defaultValue: "Version and update channel.",
                          bundle: AppLanguage.current.bundle)
        }
    }
}

// MARK: - Pane heading

/// Fixed pane heading above the grouped form (BAMA mac-design settings
/// pattern: one clear heading per pane). System typography and semantic colors
/// keep it legible in light and dark mode; the heading never scrolls with the
/// form content.
struct SettingsPaneHeader: View {
    let title: String
    var subtitle: String?

    init(title: String, subtitle: String? = nil) {
        self.title = title
        self.subtitle = subtitle
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        // 20 pt matches the grouped Form's content inset so the heading and
        // the rows below it share one leading edge.
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 8)
    }
}