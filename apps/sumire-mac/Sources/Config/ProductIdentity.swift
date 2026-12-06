// ProductIdentity — immutable product identifiers and constants.
// All product identity decisions are centralized here. No other file should
// hardcode bundle IDs, display names, ports, or keychain services.

import Foundation

struct ProductIdentity {
    // MARK: - Display

    /// The product display name. Never translated, never capitalized differently.
    static let displayName = "sumire"

    // MARK: - Bundle Identifiers

    /// Release bundle identifier.
    static let bundleID = "app.oriyu90.sumire"

    /// Development bundle identifier (used when DEBUG is defined).
    static let bundleIDDev = "app.oriyu90.sumire.dev"

    /// Effective bundle identifier for the current build configuration.
    static var effectiveBundleID: String {
        #if DEBUG
        return bundleIDDev
        #else
        return bundleID
        #endif
    }

    // MARK: - Network

    /// Default API port for release builds.
    static let defaultPort = 8124

    /// Default API port for development builds.
    static let defaultPortDev = 8125

    /// Effective default port for the current build configuration.
    static var effectiveDefaultPort: Int {
        #if DEBUG
        return defaultPortDev
        #else
        return defaultPort
        #endif
    }

    /// Default bind host (loopback only).
    static let defaultHost = "127.0.0.1"

    // MARK: - Keychain

    /// Keychain service name for API key storage.
    static let keychainService = "\(effectiveBundleID).api-key"

    // MARK: - Version

    /// App version from Info.plist (CFBundleShortVersionString).
    static var shortVersionString: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.1.0"
    }

    /// Build number from Info.plist (CFBundleVersion).
    static var buildVersionString: String {
        Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
    }

    /// Full version string for display (e.g., "sumire 0.1.0 (1)").
    static var fullVersionString: String {
        "\(displayName) \(shortVersionString) (\(buildVersionString))"
    }

    // MARK: - Update

    /// GitHub repository owner (set at build time via xcconfig or build script).
    /// Empty string means update checks are disabled.
    static var githubOwner: String {
        // Injected at build time via SUMIRE_GITHUB_OWNER xcconfig or env
        // For now, return empty to disable updates in development builds
        ""
    }

    /// GitHub repository name.
    static let githubRepo = "sumire"

    /// GitHub Releases API base URL.
    static var githubReleasesAPIURL: String {
        "https://api.github.com/repos/\(githubOwner)/\(githubRepo)/releases"
    }

    // MARK: - URL Scheme

    /// Custom URL scheme for inter-process communication (e.g., sumireapp://main).
    static let urlScheme = "sumireapp"

    // MARK: - User Agent

    /// User agent string for HTTP requests.
    static var userAgent: String {
        "\(displayName)/\(shortVersionString) (macOS; Apple Silicon)"
    }
}
