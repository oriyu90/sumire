// SumirePaths — single source of truth for all sumire-owned filesystem locations.
// This is the ONLY path resolver in the native layer. No fallbacks to ~/.omlx,
// Application Support/oMLX, shared HF caches, or any oMLX-owned paths.
//
// Product identity:
//   Display name: sumire (untranslated, all languages)
//   Bundle ID:    app.oriyu90.sumire (dev: app.oriyu90.sumire.dev)
//   Data root:    ~/Library/Application Support/sumire/
//   Cache root:   ~/Library/Caches/sumire/
//   API port:     8124 (dev: 8125)
//   Keychain:     app.oriyu90.sumire.api-key

import Foundation

enum SumirePaths {
    // MARK: - Constants

    static let bundleID = "app.oriyu90.sumire"
    static let bundleIDDev = "app.oriyu90.sumire.dev"
    static let displayName = "sumire"
    static let defaultPort = 8124
    static let defaultPortDev = 8125
    static let keychainService = "app.oriyu90.sumire.api-key"

    // MARK: - Root resolution

    /// The effective bundle ID (dev or release). Determined at launch from build config.
    static var effectiveBundleID: String {
        #if DEBUG
        return bundleIDDev
        #else
        return bundleID
        #endif
    }

    /// The effective default API port (dev or release).
    static var effectiveDefaultPort: Int {
        #if DEBUG
        return defaultPortDev
        #else
        return defaultPort
        #endif
    }

    /// User's home directory.
    static var homeDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
    }

    /// Data root directory name. Debug builds use "sumire-dev" so a development
    /// run never touches the release root.
    static let rootName: String = {
        #if DEBUG
        return "sumire-dev"
        #else
        return "sumire"
        #endif
    }()

    /// Explicit scratch root for debug-only bundle smoke tests.
    static var isolatedDebugRoot: URL? {
        #if DEBUG
        if let path = ProcessInfo.processInfo.environment["SUMIRE_DEBUG_ROOT"], path.hasPrefix("/") {
            let root = URL(fileURLWithPath: path, isDirectory: true).resolvingSymlinksInPath()
            let marker = root.appendingPathComponent(".sumire-debug-smoke")
            if root.lastPathComponent == "sumire-dev", FileManager.default.fileExists(atPath: marker.path) {
                return root
            }
        }
        #endif
        return nil
    }

    /// Application Support root: ~/Library/Application Support/sumire/
    static var applicationSupportRoot: URL {
        if let isolatedDebugRoot { return isolatedDebugRoot }
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory, in: .userDomainMask
        ).first ?? homeDirectory.appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent(rootName, isDirectory: true)
    }

    /// Caches root: ~/Library/Caches/sumire/
    static var cachesRoot: URL {
        if let isolatedDebugRoot { return isolatedDebugRoot.appendingPathComponent("Caches", isDirectory: true) }
        let base = FileManager.default.urls(
            for: .cachesDirectory, in: .userDomainMask
        ).first ?? homeDirectory.appendingPathComponent("Library/Caches", isDirectory: true)
        return base.appendingPathComponent(rootName, isDirectory: true)
    }

    // MARK: - Application Support subdirectories

    static var configDir: URL { applicationSupportRoot.appendingPathComponent("Config", isDirectory: true) }
    static var stateDir: URL { applicationSupportRoot.appendingPathComponent("State", isDirectory: true) }
    static var ownershipDir: URL { applicationSupportRoot.appendingPathComponent("Ownership", isDirectory: true) }
    static var modelsDir: URL { applicationSupportRoot.appendingPathComponent("Models", isDirectory: true) }
    static var ngramDir: URL { applicationSupportRoot.appendingPathComponent("Ngram", isDirectory: true) }
    static var runtimeDir: URL { applicationSupportRoot.appendingPathComponent("Runtime", isDirectory: true) }
    static var operationsDir: URL { applicationSupportRoot.appendingPathComponent("Operations", isDirectory: true) }
    static var logsDir: URL { applicationSupportRoot.appendingPathComponent("Logs", isDirectory: true) }

    // MARK: - Caches subdirectories

    static var prefixCacheDir: URL { cachesRoot.appendingPathComponent("Prefix", isDirectory: true) }
    static var downloadCacheDir: URL { cachesRoot.appendingPathComponent("Download", isDirectory: true) }
    static var hfCacheDir: URL { cachesRoot.appendingPathComponent("HuggingFace", isDirectory: true) }
    static var runtimeCacheDir: URL { cachesRoot.appendingPathComponent("Runtime", isDirectory: true) }
    static var diagnosticsCacheDir: URL { cachesRoot.appendingPathComponent("Diagnostics", isDirectory: true) }
    static var updatesCacheDir: URL { cachesRoot.appendingPathComponent("Updates", isDirectory: true) }

    // MARK: - Key files

    static var serverLogURL: URL { logsDir.appendingPathComponent("server.log") }
    static var startupNoticeURL: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("sumire-startup-\(UUID().uuidString).txt")
    }
    static var eventStoreDir: URL { stateDir.appendingPathComponent("Events", isDirectory: true) }
    static var diagnosticSessionDir: URL { diagnosticsCacheDir.appendingPathComponent("Sessions", isDirectory: true) }
    static var ownershipManifestURL: URL { ownershipDir.appendingPathComponent("manifest.json") }
    static var updateStagingDir: URL { updatesCacheDir.appendingPathComponent("Staging", isDirectory: true) }

    // MARK: - Bootstrap file (for Finder launches without launchd env)

    /// One-line file at ~/Library/Application Support/sumire/base-path that survives Finder relaunches.
    /// Contains the data root path. This is the ONLY Swift-side config we keep.
    static var bootstrapBasePathURL: URL {
        applicationSupportRoot.appendingPathComponent("base-path")
    }

    // MARK: - Directory creation

    /// Create all standard directories. Call at launch.
    static func createStandardDirectories() throws {
        let dirs = [
            configDir, stateDir, ownershipDir, modelsDir, ngramDir,
            runtimeDir, operationsDir, logsDir,
            prefixCacheDir, downloadCacheDir, hfCacheDir,
            runtimeCacheDir, diagnosticsCacheDir, updatesCacheDir,
            eventStoreDir, diagnosticSessionDir, updateStagingDir
        ]
        for dir in dirs {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }

    // MARK: - Bootstrap file (basePath only)

    /// Read the basePath from the bootstrap file. Returns nil if missing or empty.
    static func readBootstrapBasePath() -> String? {
        let url = bootstrapBasePathURL
        guard FileManager.default.fileExists(atPath: url.path),
              let raw = try? String(contentsOf: url, encoding: .utf8)
        else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : normalize(path: trimmed)
    }

    /// Write the basePath to the bootstrap file. Pass nil to delete (reset to default).
    static func writeBootstrapBasePath(_ value: String?) throws {
        let url = bootstrapBasePathURL
        if let value, !value.isEmpty {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try (value + "\n").write(to: url, atomically: true, encoding: .utf8)
        } else if FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    /// Apply a basePath choice across process env (for child spawn) and bootstrap file.
    /// Pass nil to clear (reset to default).
    static func persistBasePath(_ path: String?) {
        let value = (path?.isEmpty ?? true) ? nil : path
        let envVar = "SUMIRE_BASE_PATH"
        if let value {
            setenv(envVar, value, 1)
        } else {
            unsetenv(envVar)
        }
        try? writeBootstrapBasePath(value)
    }

    /// Default data root: ~/Library/Application Support/sumire/
    static func defaultBasePath() -> String {
        applicationSupportRoot.path
    }

    /// Current effective base path: SUMIRE_BASE_PATH env > bootstrap file > default.
    static func currentBasePath() -> String {
        if let isolatedDebugRoot { return isolatedDebugRoot.path }
        let env = ProcessInfo.processInfo.environment
        if let custom = env["SUMIRE_BASE_PATH"], !custom.isEmpty {
            return normalize(path: custom)
        }
        if let stored = readBootstrapBasePath() {
            return stored
        }
        return defaultBasePath()
    }

    /// Settings file URL for a given basePath.
    static func settingsURL(forBasePath basePath: String) -> URL {
        URL(fileURLWithPath: basePath, isDirectory: true)
            .appendingPathComponent("Config/settings.json")
    }

    /// Settings file URL for current basePath.
    static func settingsURL() -> URL {
        settingsURL(forBasePath: currentBasePath())
    }

    /// Normalize a path (expand tilde, resolve symlinks).
    static func normalize(path: String) -> String {
        ((path as NSString).expandingTildeInPath as NSString).standardizingPath
    }

    // MARK: - Volume identity

    /// Get the volume UUID for a path (for external drive tracking).
    static func volumeUUID(for url: URL) -> String? {
        do {
            let values = try url.resourceValues(forKeys: [.volumeUUIDStringKey])
            return values.volumeUUIDString
        } catch {
            return nil
        }
    }

    /// Verify a path is on the expected volume (by UUID).
    static func verifyVolume(url: URL, expectedUUID: String) -> Bool {
        volumeUUID(for: url) == expectedUUID
    }
}
