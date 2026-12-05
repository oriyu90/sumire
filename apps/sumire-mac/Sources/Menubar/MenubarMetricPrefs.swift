// MenubarMetricPrefs — user preferences for menubar metrics display.
// Stored in UserDefaults.

import Foundation

enum MenubarMetricPrefs {
    private static let defaults = UserDefaults.standard
    private static let prefix = "SumireMenubarMetric."

    static var enabledMetrics: Set<String> {
        get {
            let raw = defaults.stringArray(forKey: prefix + "enabledMetrics") ?? ["liv", "avg", "all", "cpu", "gpu", "mem"]
            return Set(raw)
        }
        set {
            defaults.set(Array(newValue), forKey: prefix + "enabledMetrics")
        }
    }

    static var showDockIcon: Bool {
        get { defaults.bool(forKey: prefix + "showDockIcon") }
        set { defaults.set(newValue, forKey: prefix + "showDockIcon") }
    }

    static var refreshInterval: TimeInterval {
        get {
            let val = defaults.double(forKey: prefix + "refreshInterval")
            return val > 0 ? val : 2.0
        }
        set { defaults.set(newValue, forKey: prefix + "refreshInterval") }
    }

    static var modelLibraryScope: ModelLibraryScope {
        get {
            let raw = defaults.string(forKey: prefix + "modelLibraryScope") ?? "loaded"
            return ModelLibraryScope(rawValue: raw) ?? .loaded
        }
        set { defaults.set(newValue.rawValue, forKey: prefix + "modelLibraryScope") }
    }

    enum ModelLibraryScope: String, CaseIterable {
        case loaded = "loaded"
        case favorites = "favorites"
        case all = "all"
    }
}
