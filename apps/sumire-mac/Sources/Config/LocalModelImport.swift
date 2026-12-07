import Foundation

struct LocalModelImport {
    struct Artifact: Decodable, Sendable {
        let bytes: Int64
        let sha256: String
    }

    struct Profile: Decodable, Sendable {
        var repo: String? = nil
        var artifacts: [String: Artifact]? = nil
        let variant: String
        let revision: String
        let status: String
        let architecture: String
        let bytes: Int64
        let required_files: [String]

        var downloadBytes: Int64 { artifacts?.values.reduce(0) { $0 + $1.bytes } ?? bytes }
        var shards: [String] { Set(required_files.filter { $0.hasSuffix(".safetensors") }).sorted() }
        var dataFiles: [String] {
            ["config.json", "model.safetensors.index.json", "tokenizer_config.json", "tiktoken.model"] + shards
        }
    }

    enum Failure: LocalizedError {
        case unavailableProfile, wrongCheckpoint, missingOrInvalidFile(String), alreadyInstalled

        var errorDescription: String? { message(in: AppLanguage.current.bundle) }

        func message(in bundle: Bundle) -> String {
            switch self {
            case .unavailableProfile: return String(localized: "import.profile.unavailable", defaultValue: "The selected model profile is unavailable.", bundle: bundle)
            case .wrongCheckpoint: return String(localized: "import.checkpoint.mismatch", defaultValue: "This folder does not match the selected model revision.", bundle: bundle)
            case .missingOrInvalidFile(let name):
                let format = bundle.localizedString(forKey: "import.file.invalid", value: "A required model file is missing or invalid: %@", table: nil)
                return String.localizedStringWithFormat(format, name)
            case .alreadyInstalled: return String(localized: "import.already.installed", defaultValue: "A model is already installed at this location. The existing files were not changed.", bundle: bundle)
            }
        }
    }

    static let variant = "oq4e"
    static let supportedVariants = [variant, "oq2_5e"]

    static func modelName(_ variant: String) -> String {
        variant == "oq2_5e" ? "oQ2.5e-mtp" : "oQ4e-mtp"
    }

    static func bundledProfile(variant: String = variant) throws -> Profile {
        guard supportedVariants.contains(variant),
              let url = Bundle.main.resourceURL?.appendingPathComponent("profiles/models/\(variant).json") else {
            throw Failure.unavailableProfile
        }
        let profile = try JSONDecoder().decode(Profile.self, from: Data(contentsOf: url))
        guard profile.variant == variant else { throw Failure.unavailableProfile }
        return profile
    }

    static func destination(profile: Profile, modelsRoot: URL) throws -> URL {
        guard supportedVariants.contains(profile.variant), profile.status == "verified",
              profile.revision.range(of: "^[a-f0-9]{40}$", options: .regularExpression) != nil,
              !profile.shards.isEmpty,
              profile.shards.allSatisfy({ $0.range(of: "^model-[0-9]+-of-[0-9]+\\.safetensors$", options: .regularExpression) != nil }) else {
            throw Failure.unavailableProfile
        }
        return modelsRoot.appendingPathComponent(profile.variant, isDirectory: true)
            .appendingPathComponent(profile.revision, isDirectory: true)
    }

    static func validate(_ source: URL, profile: Profile, followingLinks: Bool = false) throws {
        func file(_ name: String) -> URL {
            let url = source.appendingPathComponent(name)
            return followingLinks ? url.resolvingSymlinksInPath() : url
        }
        for name in profile.dataFiles {
            let file = file(name)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize, size > 0,
                  profile.artifacts?[name].map({ Int64(size) == $0.bytes }) ?? true else {
                throw Failure.missingOrInvalidFile(name)
            }
        }
        let doc = try dictionary(file("config.json"), maxBytes: 1 << 20)
        let index = try dictionary(file("model.safetensors.index.json"), maxBytes: 8 << 20)
        guard doc["model_type"] as? String == profile.architecture, doc["model_file"] == nil,
              let map = index["weight_map"] as? [String: String], Set(map.values) == Set(profile.shards),
              let info = index["metadata"] as? [String: Any], info["total_size"] as? Int64 == profile.bytes else {
            throw Failure.wrongCheckpoint
        }
    }

    static func identify(_ source: URL, profiles: [Profile]) throws -> Profile {
        for profile in profiles {
            if (try? validate(source, profile: profile, followingLinks: true)) != nil { return profile }
        }
        throw Failure.wrongCheckpoint
    }

    static func link(from source: URL, to modelsRoot: URL, profile: Profile) throws {
        let destination = try destination(profile: profile, modelsRoot: modelsRoot)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: destination.path) else { throw Failure.alreadyInstalled }
        try validate(source, profile: profile, followingLinks: true)
        let parent = destination.deletingLastPathComponent()
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        let temporary = parent.appendingPathComponent(".sumire-link-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: temporary, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: temporary) }
        for name in profile.dataFiles {
            try Task.checkCancellation()
            let original = source.appendingPathComponent(name).resolvingSymlinksInPath()
            if let pin = profile.artifacts?[name] { try ModelDownload.verify(original, artifact: pin, name: name) }
            try fm.createSymbolicLink(at: temporary.appendingPathComponent(name), withDestinationURL: original)
        }
        try validate(temporary, profile: profile, followingLinks: true)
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
