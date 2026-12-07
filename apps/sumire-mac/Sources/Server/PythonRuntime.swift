// Resolve the packaged CPython and MLX layers (or an explicit debug override).
// Worker startup uses `python -B -m sumire.runtime.bootstrap`; isolated mode
// would ignore the curated PYTHONPATH needed to resolve the app and MLX.

import Foundation

struct PythonRuntime {
    let executable: URL
    /// Extra PATH entries to prepend (Homebrew paths for ffmpeg, etc.).
    let homebrewPaths: [String]
    /// PYTHONPATH entries to prepend. Empty when the override path is used.
    let pythonPath: [URL]
    /// PYTHONHOME — the cpython layer root. nil when using a system Python.
    let pythonHome: URL?
    /// True when the bundled runtime was found; false if we fell back.
    let isBundled: Bool

    enum ResolutionError: Error, CustomStringConvertible, LocalizedError {
        case notFound(triedPaths: [String])

        var errorDescription: String? {
            tuningCopy(AppLanguage.current.bundle, "settings.diagnostics.runtime_missing",
                       "The bundled Python runtime is missing. Try a fresh copy of the app.")
        }

        var description: String {
            switch self {
            case .notFound(let paths):
                return "Python runtime not found. Tried: \(paths.joined(separator: ", "))"
            }
        }
    }

    static func resolve() throws -> PythonRuntime {
        var tried: [String] = []

        #if DEBUG
        let env = ProcessInfo.processInfo.environment
        // 1. Explicit debug override
        if let override = env["SUMIRE_PYTHON_OVERRIDE"], !override.isEmpty {
            let url = URL(fileURLWithPath: override)
            tried.append(override)
            if FileManager.default.isExecutableFile(atPath: url.path) {
                return PythonRuntime(
                    executable: url,
                    homebrewPaths: defaultHomebrewPaths,
                    pythonPath: [],
                    pythonHome: nil,
                    isBundled: false
                )
            }
        }

        #endif

        // 2. Bundled runtime from the sumire-owned export
        let bundleRoot = Bundle.main.bundleURL
        let resources = bundleRoot.appendingPathComponent("Contents/Resources")
        let pythonRoots = [
            resources.appendingPathComponent("Python"),
            bundleRoot.appendingPathComponent("Contents/Python"),
            bundleRoot.appendingPathComponent("Contents/Frameworks"),
        ]

        for pythonRoot in pythonRoots {
            let cpython = pythonRoot.appendingPathComponent("cpython-3.11")
            let bundled = cpython.appendingPathComponent("bin/python3.11")
            tried.append(bundled.path)
            guard FileManager.default.isExecutableFile(atPath: bundled.path) else {
                continue
            }

            let mlxFramework = pythonRoot
                .appendingPathComponent("framework-mlx-base/lib/python3.11/site-packages")
            return PythonRuntime(
                executable: bundled,
                homebrewPaths: defaultHomebrewPaths,
                pythonPath: [resources, mlxFramework],
                pythonHome: cpython,
                isBundled: true
            )
        }

        throw ResolutionError.notFound(triedPaths: tried)
    }

    /// Build the spawn environment for the worker.
    /// Implements the allowlist per spec: only explicit keys pass through.
    /// - Parameter ipcFD: The worker's end of the socketpair (passed via SUMIRE_IPC_FD)
    /// - Parameter configPath: Absolute path to Config/current.json
    /// - Parameter installationID: Unique installation identifier
    /// - Parameter rootPath: The sumire data root (e.g., ~/Library/Application Support/sumire)
    /// - Parameter cwd: Working directory for the worker (Runtime subdirectory)
    func makeEnvironment(
        ipcFD: Int32,
        configPath: String,
        installationID: String,
        rootPath: String,
        cwd: String
    ) -> [String: String] {
        // Start with a CLEAN environment - only allowlisted keys from parent
        var env = WorkerEnvironment.makeEnvironment(from: [:], extra: [:])

        // Required overrides (these win)
        env["SUMIRE_SUPERVISED"] = "menubar"
        env["SUMIRE_IPC_FD"] = String(ipcFD)
        env["SUMIRE_CONFIG_PATH"] = configPath
        env["SUMIRE_INSTALLATION_ID"] = installationID
        env["SUMIRE_ROOT"] = rootPath
        env["PYTHONHOME"] = pythonHome?.path ?? ""
        env["PYTHONDONTWRITEBYTECODE"] = "1"
        env["PYTHONPATH"] = pythonPath.map(\.path).joined(separator: ":")
        if let resources = pythonPath.first(where: { $0.lastPathComponent == "Resources" }) {
            env["SUMIRE_PACKAGE_PATH"] = resources.path
            env["SUMIRE_CONTRACTS_DIR"] = resources.appendingPathComponent("contracts").path
            env["SUMIRE_PROFILES_DIR"] = resources.appendingPathComponent("profiles").path
        }
        env["MallocSpaceEfficient"] = "1"

        // HF / telemetry disable (explicit, not inherited)
        env["HF_HUB_DISABLE_TELEMETRY"] = "1"
        env["HF_HUB_DISABLE_PROGRESS_BARS"] = "1"
        env["DO_NOT_TRACK"] = "1"

        // XDG paths (point to our private caches)
        let cachesRoot = SumirePaths.cachesRoot.path
        env["XDG_CACHE_HOME"] = cachesRoot
        env["XDG_CONFIG_HOME"] = SumirePaths.configDir.path
        env["XDG_DATA_HOME"] = SumirePaths.applicationSupportRoot.path
        env["XDG_RUNTIME_DIR"] = SumirePaths.runtimeDir.path

        // HF cache paths (private, not shared)
        env["HF_HOME"] = SumirePaths.hfCacheDir.path
        env["HF_HUB_CACHE"] = SumirePaths.hfCacheDir.path
        env["HF_XET_CACHE"] = SumirePaths.hfCacheDir.appendingPathComponent("xet").path
        env["HF_ASSETS_CACHE"] = SumirePaths.hfCacheDir.appendingPathComponent("assets").path

        // TMPDIR
        env["TMPDIR"] = SumirePaths.runtimeDir.path

        // PATH with Homebrew prefixes
        var path = ""
        for prefix in homebrewPaths.reversed() {
            path = path.isEmpty ? prefix : "\(prefix):\(path)"
        }
        env["PATH"] = path

        // HOME (needed for some Python libs)
        env["HOME"] = FileManager.default.homeDirectoryForCurrentUser.path

        return env
    }

    private static let defaultHomebrewPaths = [
        "/opt/homebrew/bin",
        "/opt/homebrew/sbin",
        "/usr/local/bin",
    ]
}
