// AppConfig — single source of truth for user-configurable settings.
// Persisted to `<basePath>/Config/settings.json`. The native layer owns
// path resolution (SumirePaths); the worker owns all other settings.
// Unknown keys in settings.json are preserved verbatim.

import CoreFoundation
import Foundation

struct AppConfig: Sendable, Equatable, Codable {
    // MARK: - Stored Properties

    /// The bind address as configured by user (e.g., "127.0.0.1", "0.0.0.0").
    var bindAddress: String

    /// The port number.
    var port: Int

    /// Whether to auto-start the worker on app launch.
    var autoStartOnLaunch: Bool

    /// API key (stored in Keychain; here only for migration/compat).
    var apiKey: String?

    /// The base path for all sumire data. Always resolved via SumirePaths.
    var basePath: String

    /// Model storage directories (ordered). First is the download target.
    var modelDirs: [String] = []

    /// Hugging Face endpoint override (empty = default huggingface.co).
    var hfEndpoint: String = ""

    /// Selected model variant ("oq4e" or "oq2_5e").
    var selectedVariant: String = "oq4e"

    /// MTP setting per variant.
    var mtpByVariant: [String: String] = ["oq4e": "off", "oq2_5e": "off"]

    /// Optional until the user completes the detailed setup wizard.
    var setupTuning: SetupTuning?

    /// Nil in older configurations; zero keeps the model resident.
    var modelIdleMinutes: Int?
    static let modelIdleRange = 0...1440

    static func validatedIdleMinutes(_ text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(digits), modelIdleRange.contains(value) else { return nil }
        return value
    }

    // MARK: - Computed

    var modelsRoot: URL { Self.modelsRoot(from: modelDirs) }

    static func modelsRoot(from directories: [String]?) -> URL {
        guard let path = directories?.first(where: { $0.hasPrefix("/") && !$0.utf8.contains(0) }) else {
            return SumirePaths.modelsDir
        }
        return URL(fileURLWithPath: path, isDirectory: true)
    }

    static func validatedPort(_ text: String) -> Int? {
        let digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard digits.utf8.allSatisfy({ (48...57).contains($0) }),
              let port = Int(digits), (1024...65535).contains(port) else { return nil }
        return port
    }

    /// Connectable host (normalizes 0.0.0.0/:: to 127.0.0.1).
    var host: String {
        Self.connectableHost(for: bindAddress)
    }

    /// Base URL for API calls.
    var baseURL: URL? {
        Self.httpURL(host: host, port: port)
    }

    // MARK: - Init

    init(
        bindAddress: String = "127.0.0.1",
        port: Int = ProductIdentity.effectiveDefaultPort,
        autoStartOnLaunch: Bool = true,
        apiKey: String? = nil,
        basePath: String = SumirePaths.currentBasePath(),
        modelDirs: [String] = [],
        hfEndpoint: String = "",
        selectedVariant: String = "oq4e",
        mtpByVariant: [String: String] = ["oq4e": "off", "oq2_5e": "off"]
    ) {
        self.bindAddress = bindAddress
        self.port = port
        self.autoStartOnLaunch = autoStartOnLaunch
        self.apiKey = apiKey
        self.basePath = basePath
        let cleaned = modelDirs.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        self.modelDirs = cleaned.isEmpty ? [SumirePaths.defaultBasePath().appending("/Models")] : cleaned
        self.hfEndpoint = hfEndpoint
        self.selectedVariant = selectedVariant
        self.mtpByVariant = mtpByVariant
    }

    // MARK: - Defaults

    static var `default`: AppConfig {
        let base = SumirePaths.currentBasePath()
        let modelDir = SumirePaths.modelsDir.path
        return AppConfig(
            bindAddress: "127.0.0.1",
            port: ProductIdentity.effectiveDefaultPort,
            autoStartOnLaunch: true,
            apiKey: nil,
            basePath: base,
            modelDirs: [modelDir],
            hfEndpoint: "",
            selectedVariant: "oq4e",
            mtpByVariant: ["oq4e": "off", "oq2_5e": "off"]
        )
    }

    // MARK: - Host / URL helpers

    static func connectableHost(for bindAddress: String) -> String {
        var host = primaryBindHost(for: bindAddress)
        if host.hasPrefix("[") && host.hasSuffix("]") {
            host = String(host.dropFirst().dropLast())
        }
        switch host.lowercased() {
        case "", "0.0.0.0", "::", "localhost", "127.0.0.1":
            return "127.0.0.1"
        default:
            return host
        }
    }

    static func httpURL(host: String, port: Int, path: String = "", scheme: String = "http") -> URL? {
        let urlHost = normalizedURLHost(host)
        let urlPath = path.isEmpty ? "" : (path.hasPrefix("/") ? path : "/" + path)
        if urlHost.contains(":") {
            let escapedHost = urlHost.replacingOccurrences(of: "%", with: "%25")
            return URL(string: "\(scheme)://[\(escapedHost)]:\(port)\(urlPath)")
        }
        var comps = URLComponents()
        comps.scheme = scheme
        comps.host = urlHost
        comps.port = port
        if !urlPath.isEmpty { comps.path = urlPath }
        return comps.url
    }

    static func webSocketURL(host: String, port: Int, path: String,
                             query: [URLQueryItem] = [], scheme: String = "http") -> URL? {
        guard let url = httpURL(host: host, port: port, path: path, scheme: scheme),
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        else { return nil }
        components.scheme = scheme.lowercased() == "https" ? "wss" : "ws"
        if !query.isEmpty { components.queryItems = query }
        return components.url
    }

    private static func primaryBindHost(for bindAddress: String) -> String {
        bindAddress
            .split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
    }

    private static func normalizedURLHost(_ host: String) -> String {
        let trimmed = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("[") && trimmed.hasSuffix("]") {
            return String(trimmed.dropFirst().dropLast())
        }
        return trimmed
    }

    // MARK: - Load

    /// Load settings from `<basePath>/Config/settings.json`.
    /// Falls back to defaults for missing keys. Env overrides for non-path fields.
    static func load() -> AppConfig {
        var c = Self.default

        if let slice = try? readSettings(basePath: c.basePath) {
            if let h = slice.bindAddress { c.bindAddress = h }
            if let p = slice.port { c.port = p }
            if let autoStart = slice.autoStartOnLaunch { c.autoStartOnLaunch = autoStart }
            if let k = slice.apiKey, !k.isEmpty { c.apiKey = k }
            if let dirs = slice.modelDirs, !dirs.isEmpty {
                c.modelDirs = dirs.filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            }
            if let hf = slice.hfEndpoint { c.hfEndpoint = hf }
            if let variant = slice.selectedVariant, !variant.isEmpty { c.selectedVariant = variant }
            if let mtp = slice.mtpByVariant { c.mtpByVariant = mtp }
            c.setupTuning = slice.setupTuning
            c.modelIdleMinutes = slice.modelIdleMinutes
        }

        // Env overrides (non-path fields only; basePath is env-driven via currentBasePath)
        let env = ProcessInfo.processInfo.environment
        if let h = env["SUMIRE_HOST"], !h.isEmpty { c.bindAddress = h }
        if let pStr = env["SUMIRE_PORT"], let p = Int(pStr) { c.port = p }
        if let k = env["SUMIRE_API_KEY"], !k.isEmpty { c.apiKey = k }

        return c
    }

    // MARK: - Save

    /// Write our slice into `<basePath>/Config/settings.json`, preserving all other keys.
    func save(removeLegacyKey: Bool = false) throws {
        let url = SumirePaths.settingsURL(forBasePath: basePath)

        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )

        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json = existing
        }

        var server = (json["server"] as? [String: Any]) ?? [:]
        server["host"] = bindAddress
        server["port"] = port
        server["auto_start_on_launch"] = autoStartOnLaunch
        json["server"] = server

        // Setup can retire a migrated key after Keychain storage succeeds.
        // Never serialize a key read from the environment or Keychain.
        if removeLegacyKey, var auth = json["auth"] as? [String: Any] {
            auth.removeValue(forKey: "api_key")
            json["auth"] = auth
        }

        var model = (json["model"] as? [String: Any]) ?? [:]
        model["model_dirs"] = modelDirs
        model["model_dir"] = modelDirs.first ?? ""
        model["selected_variant"] = selectedVariant
        model["mtp_by_variant"] = mtpByVariant
        model["idle_unload_minutes"] = modelIdleMinutes ?? 0
        json["model"] = model

        var hf = (json["huggingface"] as? [String: Any]) ?? [:]
        hf["endpoint"] = hfEndpoint
        json["huggingface"] = hf

        if let setupTuning {
            json["setup_runtime"] = try JSONSerialization.jsonObject(with: setupTuning.encoded())
            json["setup_runtime_limits_version"] = SetupTuning.limitsVersion
        }

        if json["version"] == nil { json["version"] = "1.0" }

        let out = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted])
        try out.write(to: url, options: [.atomic])
    }

    /// Update only host/port while worker is stopped.
    static func saveServerEndpoint(basePath: String, host: String? = nil, port: Int? = nil) throws {
        let url = SumirePaths.settingsURL(forBasePath: basePath)
        var json: [String: Any] = [:]
        if FileManager.default.fileExists(atPath: url.path) {
            let data = try Data(contentsOf: url)
            guard let existing = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                throw CocoaError(.fileReadCorruptFile)
            }
            json = existing
        }
        var server = (json["server"] as? [String: Any]) ?? [:]
        if let host { server["host"] = host }
        if let port { server["port"] = port }
        json["server"] = server
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted])
        try data.write(to: url, options: [.atomic])
    }

    // MARK: - Settings slice (subset we project from settings.json)

    struct ServerSettingsSlice {
        var bindAddress: String?
        var port: Int?
        var autoStartOnLaunch: Bool?
        var apiKey: String?
        var modelDirs: [String]?
        var hfEndpoint: String?
        var selectedVariant: String?
        var mtpByVariant: [String: String]?
        var setupTuning: SetupTuning?
        var modelIdleMinutes: Int?
    }

    static func readSettings(basePath: String) throws -> ServerSettingsSlice {
        let url = SumirePaths.settingsURL(forBasePath: basePath)
        guard FileManager.default.fileExists(atPath: url.path) else {
            return ServerSettingsSlice()
        }
        let data = try Data(contentsOf: url)
        let json = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let server = json["server"] as? [String: Any]
        let auth = json["auth"] as? [String: Any]
        let model = json["model"] as? [String: Any]
        let hf = json["huggingface"] as? [String: Any]

        var bindAddr: String?
        if let server {
            bindAddr = (server["host"] as? String) ?? (server["bind_address"] as? String)
        }

        // Parse mtp_by_variant
        var mtpDict: [String: String]?
        if let model, let mtpRaw = model["mtp_by_variant"] as? [String: Any] {
            mtpDict = mtpRaw.compactMapValues { $0 as? String }
        }

        let idleMinutes = model?["idle_unload_minutes"] as? NSNumber
        let parsedIdleMinutes = idleMinutes.flatMap { value in
            CFGetTypeID(value) == CFBooleanGetTypeID() ? nil : validatedIdleMinutes(value.stringValue)
        }
        return ServerSettingsSlice(
            bindAddress: bindAddr,
            port: server.flatMap { $0["port"] as? Int },
            autoStartOnLaunch: server.flatMap { $0["auto_start_on_launch"] as? Bool },
            apiKey: auth.flatMap { $0["api_key"] as? String },
            modelDirs: model.flatMap { $0["model_dirs"] as? [String] },
            hfEndpoint: hf.flatMap { $0["endpoint"] as? String },
            selectedVariant: model.flatMap { $0["selected_variant"] as? String },
            mtpByVariant: mtpDict,
            setupTuning: SetupTuning.decode(json["setup_runtime"],
                migrateLegacyLimits: json["setup_runtime_limits_version"] == nil),
            modelIdleMinutes: parsedIdleMinutes
        )
    }

    // MARK: - Config existence check

    /// True when settings.json exists at the current basePath. Used to gate the setup wizard.
    static var hasExistingConfig: Bool {
        FileManager.default.fileExists(atPath: SumirePaths.settingsURL().path)
    }
}
