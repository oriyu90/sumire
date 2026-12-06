import Foundation

/// Alpha accepts an existing, local oQ4e checkpoint. Only the data files
/// needed by the packaged text backend are copied; Python code is never imported.
struct LocalModelImport {
    struct Profile: Decodable {
        let variant: String
        let revision: String
        let status: String
        let architecture: String
        let bytes: Int64
        let required_files: [String]

        var shards: [String] { Set(required_files.filter { $0.hasSuffix(".safetensors") }).sorted() }
        var dataFiles: [String] {
            ["config.json", "model.safetensors.index.json", "tokenizer_config.json", "tiktoken.model"] + shards
        }
    }

    enum Failure: LocalizedError {
        case unavailableProfile, wrongCheckpoint, missingOrInvalidFile(String), alreadyInstalled

        var errorDescription: String? {
            switch self {
            case .unavailableProfile: return String(localized: "import.profile.unavailable", defaultValue: "The oQ4e profile is unavailable.")
            case .wrongCheckpoint: return String(localized: "import.checkpoint.mismatch", defaultValue: "This folder does not match the supported oQ4e checkpoint.")
            case .missingOrInvalidFile(let name): return String(localized: "import.file.invalid", defaultValue: "A required model file is missing or invalid: \(name)")
            case .alreadyInstalled: return String(localized: "import.already.installed", defaultValue: "A model is already installed at this location. The existing files were not changed.")
            }
        }
    }

    static let variant = "oq4e"

    static func bundledProfile() throws -> Profile {
        guard let url = Bundle.main.resourceURL?.appendingPathComponent("profiles/models/oq4e.json") else {
            throw Failure.unavailableProfile
        }
        return try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
    }

    static func destination(profile: Profile, modelsRoot: URL) throws -> URL {
        guard profile.variant == variant, profile.status == "verified",
              profile.revision.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil,
              !profile.shards.isEmpty,
              profile.shards.allSatisfy({ $0.range(of: "^model-[0-9]+-of-[0-9]+\\.safetensors$", options: .regularExpression) != nil }) else {
            throw Failure.unavailableProfile
        }
        return modelsRoot.appendingPathComponent(profile.variant, isDirectory: true)
            .appendingPathComponent(profile.revision, isDirectory: true)
    }

    static func validate(_ source: URL, profile: Profile) throws {
        for name in profile.dataFiles {
            let file = source.appendingPathComponent(name)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true, (values.fileSize ?? 0) > 0 else {
                throw Failure.missingOrInvalidFile(name)
            }
        }
        let doc = try dictionary(source.appendingPathComponent("config.json"), maxBytes: 1 << 20)
        let index = try dictionary(source.appendingPathComponent("model.safetensors.index.json"), maxBytes: 8 << 20)
        guard doc["model_type"] as? String == profile.architecture, doc["model_file"] == nil,
              let map = index["weight_map"] as? [String: String], Set(map.values) == Set(profile.shards),
              let info = index["metadata"] as? [String: Any], info["total_size"] as? Int64 == profile.bytes else {
            throw Failure.wrongCheckpoint
        }
    }

    static func copy(from source: URL, to modelsRoot: URL, profile: Profile) throws {
        let destination = try destination(profile: profile, modelsRoot: modelsRoot)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw Failure.alreadyInstalled }
        try validate(source, profile: profile)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let temporary = parent.appendingPathComponent(".sumire-import-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        for name in profile.dataFiles {
            try Task.checkCancellation()
            try fm.copyItem(at: source.appendingPathComponent(name), to: temporary.appendingPathComponent(name))
        }
        try validate(temporary, profile: profile)
        try Task.checkCancellation()
        // Same-volume rename; an existing installation is never replaced.
        try fm.moveItem(at: temporary, to: destination)
    }

    private static func dictionary(_ url: URL, maxBytes: Int) throws -> [String: Any] {
        let values = try url.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, size <= maxBytes,
              let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any] else {
            throw Failure.wrongCheckpoint
        }
        return doc
    }
}
