// WorkerEnvironment — environment variable allowlist for the Python worker.
// The worker inherits a curated environment: only explicitly allowed variables
// pass through. Variables that must NOT leak (tokens, proxy config, debug flags,
// external cache paths) are explicitly blocked.

import Foundation

struct WorkerEnvironment {
    // MARK: - Allowlist

    /// Environment variables that are ALLOWED to pass from parent to worker.
    /// Only these keys (case-sensitive) will be present in the worker's env.
    static let allowedKeys: Set<String> = [
        // System / locale
        "LANG", "LC_ALL", "LC_CTYPE", "LC_MESSAGES",
        "TERM", "TZ",
        "HOME", "USER", "LOGNAME", "SHELL",

        // Paths (minimal)
        "PATH", "TMPDIR", "XDG_RUNTIME_DIR", "XDG_CACHE_HOME", "XDG_CONFIG_HOME", "XDG_DATA_HOME",

        // Python runtime (set by PythonRuntime.makeEnvironment)
        "PYTHONHOME", "PYTHONPATH", "PYTHONDONTWRITEBYTECODE", "PYTHONOPTIMIZE",

        // MLX / Metal (set by PythonRuntime.makeEnvironment or donor)
        "METAL_DEVICE_WRAPPER_TYPE", "MTL_DEBUG_LAYER", "MTL_HUD_ENABLED",

        // Hugging Face — ONLY safe, non-secret, non-telemetry vars
        "HF_HOME", "HF_HUB_CACHE", "HF_HUB_DISABLE_TELEMETRY", "HF_HUB_DISABLE_PROGRESS_BARS",
        "HF_XET_CACHE", "HF_ASSETS_CACHE", "DO_NOT_TRACK",

        // Sumire-specific (set by parent)
        "SUMIRE_BASE_PATH", "SUMIRE_SUPERVISED", "SUMIRE_STARTUP_NOTICE_PATH",

        // Locale / formatting (for Python-side formatting)
        "LANGUAGE", "LC_NUMERIC", "LC_TIME", "LC_COLLATE", "LC_MONETARY",

        // Minimal malloc tuning (set by PythonRuntime)
        "MallocSpaceEfficient",
    ]

    // MARK: - Blocklist (explicitly denied even if in parent env)

    /// Environment variables that MUST NOT reach the worker.
    /// These are explicitly stripped even if the parent process has them.
    static let blockedKeys: Set<String> = [
        // Secrets / tokens
        "HF_TOKEN", "HUGGING_FACE_HUB_TOKEN", "GITHUB_TOKEN", "GH_TOKEN",
        "OPENAI_API_KEY", "ANTHROPIC_API_KEY",

        // Proxy / network (can leak traffic)
        "HTTP_PROXY", "HTTPS_PROXY", "NO_PROXY", "http_proxy", "https_proxy", "no_proxy",
        "ALL_PROXY", "all_proxy",

        // Debug / telemetry (must not leak from user shell)
        "HF_DEBUG", "HF_HUB_ENABLE_TELEMETRY", "HF_HUB_VERBOSITY",
        "PYTHONVERBOSE", "PYTHONDEBUG", "PYTHONWARNINGS",

        // External cache paths (we manage our own)
        "TRANSFORMERS_CACHE", "HF_DATASETS_CACHE", "HF_METRICS_CACHE",
        "XDG_CACHE_HOME",  // We set our own XDG_CACHE_HOME via HF_HUB_CACHE

        // oMLX legacy (must not be inherited)
        "OMLX_BASE_PATH", "OMLX_HOST", "OMLX_PORT", "OMLX_API_KEY",
        "OMLX_PYTHON_OVERRIDE", "OMLX_DEV_SERVER_SCRIPT", "OMLX_SUPERVISED",

        // DYLD (can break code signing / library loading)
        "DYLD_LIBRARY_PATH", "DYLD_FRAMEWORK_PATH", "DYLD_FALLBACK_LIBRARY_PATH",
        "DYLD_INSERT_LIBRARIES", "DYLD_PRINT_LIBRARIES",
    ]

    // MARK: - Required overrides (set by parent before spawn)

    /// Environment variables that the parent MUST set for the worker.
    /// These are injected by PythonRuntime.makeEnvironment() and bootstrap.
    static let requiredOverrides: [String: String] = [
        "SUMIRE_SUPERVISED": "menubar",
        "HF_HUB_DISABLE_TELEMETRY": "1",
        "HF_HUB_DISABLE_PROGRESS_BARS": "1",
        "DO_NOT_TRACK": "1",
        "PYTHONDONTWRITEBYTECODE": "1",
        "MallocSpaceEfficient": "1",
    ]

    // MARK: - Filtering

    /// Build the worker environment from the parent's environment.
    /// - Parameter parentEnv: The parent process environment (ProcessInfo.processInfo.environment).
    /// - Parameter extra: Additional key-value pairs to inject (e.g., PYTHONHOME, PYTHONPATH).
    /// - Returns: Filtered environment dictionary for the worker.
    static func makeEnvironment(from parentEnv: [String: String] = ProcessInfo.processInfo.environment,
                                 extra: [String: String] = [:]) -> [String: String] {
        var env: [String: String] = [:]

        // 1. Start with allowed keys from parent
        for key in allowedKeys {
            if let value = parentEnv[key], !value.isEmpty {
                env[key] = value
            }
        }

        // 2. Apply required overrides (these win)
        for (key, value) in requiredOverrides {
            env[key] = value
        }

        // 3. Apply extra overrides (PYTHONHOME, PYTHONPATH, etc.)
        for (key, value) in extra {
            env[key] = value
        }

        // 4. Explicitly remove blocked keys (defense in depth)
        for key in blockedKeys {
            env.removeValue(forKey: key)
        }

        // 5. Ensure PATH has Homebrew prefixes (for ffmpeg, etc.)
        var path = env["PATH"] ?? ""
        let homebrewPrefixes = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]
        for prefix in homebrewPrefixes.reversed() where !path.contains(prefix) {
            path = path.isEmpty ? prefix : "\(prefix):\(path)"
        }
        env["PATH"] = path

        return env
    }

    /// Validate that no blocked keys are present in the given environment.
    /// Returns the list of violating keys (empty if clean).
    static func validate(_ env: [String: String]) -> [String] {
        blockedKeys.filter { env[$0] != nil }
    }
}
