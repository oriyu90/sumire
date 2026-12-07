// AppLanguage — UI language selection for sumire's setup and interface.
//
// The first-run setup asks for a language before the model step. The choice is
// persisted in UserDefaults and drives every localized lookup:
//
//     String(localized: key, defaultValue: en, bundle: AppLanguage.current.bundle)
//
// `bundle` resolves the `<raw>.lproj` folder that Scripts/build.sh stages into
// the app's Contents/Resources. Production storage is isolated per debug root
// (SumirePaths.isolatedDebugRoot) so QA runs never rewrite the user's real
// selection; tests pass an explicit suite via stored(in:) / select(_:in:).

import Foundation

enum AppLanguage: String, CaseIterable, Identifiable, Hashable {
    case english = "en"
    case japanese = "ja"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"
    case brazilianPortuguese = "pt-BR"
    case europeanPortuguese = "pt-PT"

    // MARK: - Identity

    /// Stable identity for `ForEach` and `.id(language)` in onboarding.
    var id: String { rawValue }

    /// The language's own name, shown verbatim in the picker.
    var nativeName: String {
        switch self {
        case .english: return "English"
        case .japanese: return "日本語"
        case .simplifiedChinese: return "简体中文"
        case .traditionalChinese: return "繁體中文"
        case .brazilianPortuguese: return "Português (Brasil)"
        case .europeanPortuguese: return "Português (Portugal)"
        }
    }

    // MARK: - Storage

    /// UserDefaults key holding the selected language's raw value.
    static let storageKey = "appLanguage"

    /// Posted by `select(_:)` so SwiftUI/AppKit surfaces can re-render in the
    /// newly selected language.
    static let selectionDidChange = Notification.Name("AppLanguage.selectionDidChange")

    /// Production storage: the isolated-debug suite keyed by
    /// SumirePaths.isolatedDebugRoot when set, else the standard domain.
    /// Computed — no shared mutable state — so Swift 6 test targets can use
    /// the API without concurrency complaints.
    private static var productionDefaults: UserDefaults {
        if let root = SumirePaths.isolatedDebugRoot {
            return UserDefaults(suiteName: isolatedSuiteName(for: root)) ?? .standard
        }
        return .standard
    }

    /// The persisted choice in production storage, or nil when none was made.
    static var stored: AppLanguage? { stored(in: productionDefaults) }

    /// The persisted choice in an explicit suite, or nil when none was made.
    static func stored(in defaults: UserDefaults) -> AppLanguage? {
        guard let raw = defaults.string(forKey: storageKey) else { return nil }
        return AppLanguage(rawValue: raw)
    }

    /// Effective language in production storage: the persisted choice,
    /// otherwise the best OS match. Assigning persists via `select(_:)`.
    static var current: AppLanguage {
        get { stored ?? preferred }
        set { select(newValue) }
    }

    /// Persist the choice in production storage and notify observers.
    static func select(_ language: AppLanguage) {
        select(language, in: productionDefaults)
    }

    /// Persist the choice in an explicit suite and notify observers.
    static func select(_ language: AppLanguage, in defaults: UserDefaults) {
        defaults.set(language.rawValue, forKey: storageKey)
        NotificationCenter.default.post(name: selectionDidChange, object: language)
    }

    // MARK: - OS matching

    /// Best match for `Locale.preferredLanguages`; `.english` as the fallback.
    static var preferred: AppLanguage {
        for identifier in Locale.preferredLanguages {
            if let match = language(matching: identifier) { return match }
        }
        return .english
    }

    /// Map one BCP-47 identifier to a supported language, nil when unmatched.
    /// Pure so tests can exercise zh script and pt region subtags directly.
    static func language(matching identifier: String) -> AppLanguage? {
        let normalized = identifier.lowercased()
        if normalized.hasPrefix("ja") { return .japanese }
        if normalized.hasPrefix("en") { return .english }
        if normalized.hasPrefix("zh") {
            let traditional = normalized.contains("hant")
                || normalized.hasSuffix("-tw") || normalized.hasSuffix("-hk") || normalized.hasSuffix("-mo")
            return traditional ? .traditionalChinese : .simplifiedChinese
        }
        if normalized.hasPrefix("pt") {
            let european = normalized.contains("pt-pt") || normalized.hasSuffix("-pt")
            return european ? .europeanPortuguese : .brazilianPortuguese
        }
        return nil
    }

    // MARK: - Resources

    /// Bundle holding this language's Localizable.strings.
    ///
    /// Resolves `<raw>.lproj` under the app bundle's Resources (staged by
    /// Scripts/build.sh). Falls back to `Bundle.main` when the folder is
    /// absent, so a missing translation degrades to the English defaults.
    var bundle: Bundle {
        guard let resourceURL = Bundle.main.resourceURL else { return .main }
        let lprojURL = resourceURL.appendingPathComponent("\(rawValue).lproj", isDirectory: true)
        guard FileManager.default.fileExists(atPath: lprojURL.path),
              let localized = Bundle(url: lprojURL) else { return .main }
        return localized
    }

    // MARK: - Private

    /// Deterministic, filesystem-safe suite name keyed by an isolated debug
    /// root, so repeated QA runs reuse one stable file and never touch the
    /// standard domain.
    private static func isolatedSuiteName(for root: URL) -> String {
        var hash: UInt64 = 0xcbf29ce484222325 // FNV-1a offset basis
        for byte in root.path.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x00000100000001b3
        }
        let leaf = root.lastPathComponent.isEmpty ? "root" : root.lastPathComponent
        return "appLanguage.\(leaf).\(String(hash, radix: 16))"
    }
}
