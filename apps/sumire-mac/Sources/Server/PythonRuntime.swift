// PythonRuntime — locate the Python interpreter the parent will spawn.
//
// Resolution order (first match wins):
//   1. SUMIRE_PYTHON_OVERRIDE env var — dev escape hatch.
//   2. Bundle.main/Contents/Resources/Python/cpython-3.11/bin/python3.11 — production.
//      Layout matches the oMLX donor app, which build.sh copies verbatim.
//   3. Legacy bundle layouts under Contents/Python or Contents/Frameworks.
//
// In the bundled case the spawn environment also sets:
//   PYTHONHOME = Contents/Resources/Python/cpython-3.11
//     so the relocated interpreter finds its stdlib without grepping the
//     host system's /usr/lib.
//   PYTHONPATH = Contents/Resources : framework-mlx-base/site-packages
//     : __venvstacks__/site-customize
//     so `python -I -B -m sumire.runtime.bootstrap` resolves both the sumire package
//     (shipped as a pure source tree in Resources/sumire/) and the framework
//     layer's wheels (mlx, transformers, fastapi, …).
//   PYTHONDONTWRITEBYTECODE = 1
//     so the read-only app bundle doesn't try to scribble .pyc files into
//     itself at first import.
//   SUMIRE_SUPERVISED = menubar
//     so the worker knows the parent app can respawn it.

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

    enum ResolutionError: Error, CustomStringConvertible {
        case notFound(triedPaths: [String])

        var description: String {
            switch self {
            case .notFound(let paths):
                return "Python runtime not found. Tried: \(paths.joined(separator: ", "))"
            }
        }
    }

    static func resolve() throws -> PythonRuntime {
        let env = ProcessInfo.processInfo.environment
        var tried: [String] = []

        // 1. Explicit override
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

        // 2. Bundled runtime (from oMLX donor via build.sh)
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
