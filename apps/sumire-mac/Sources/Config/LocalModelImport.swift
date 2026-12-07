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
        case unavailableProfile, wrongCheckpoint, missingOrInvalidFile(String), alreadyInstalled, folderUnavailable

        var errorDescription: String? { message(in: AppLanguage.current.bundle) }

        func message(in bundle: Bundle) -> String {
            switch self {
            case .unavailableProfile: return String(localized: "import.profile.unavailable", defaultValue: "The selected model profile is unavailable.", bundle: bundle)
            case .wrongCheckpoint: return String(localized: "import.checkpoint.mismatch", defaultValue: "This folder does not match the selected model revision.", bundle: bundle)
            case .missingOrInvalidFile(let name):
                let format = bundle.localizedString(forKey: "import.file.invalid", value: "A required model file is missing or invalid: %@", table: nil)
                return String.localizedStringWithFormat(format, name)
            case .alreadyInstalled: return String(localized: "import.already.installed", defaultValue: "A model is already installed at this location. The existing files were not changed.", bundle: bundle)
            case .folderUnavailable: return String(localized: "import.folder.unavailable", defaultValue: "The selected model folder is missing or could not be read.", bundle: bundle)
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

    /// Upper bound on child directories examined per listing during discovery.
    /// Candidates are examined in sorted order, so an oversized folder truncates deterministically.
    static let discoveryEntryLimit = 128

    /// Finds installed checkpoints inside `folder` without hashing model weights.
    ///
    /// For each variant the first tier that validates wins, in this order: `folder` itself
    /// (direct checkpoint), `<folder>/<variant>/<revision>` (canonical),
    /// `<folder>/sumire-models/<variant>/<revision>` (managed), then the immediate child
    /// folders of `folder`, each validated as its own checkpoint for a collection of model
    /// directories. At most one result per variant, and results keep that tier order.
    /// Invalid or incomplete candidates are skipped so unrelated folders never block the
    /// scan. An inaccessible `folder` throws; a truncated or unreadable listing leaves
    /// absence unsettled, and with no valid candidate that too throws instead of letting
    /// the caller read unexamined entries as "nothing is installed here".
    static func discover(_ folder: URL, profiles: [Profile]) throws -> [(source: URL, profile: Profile)] {
        let chosen = folder.resolvingSymlinksInPath()
        guard isDirectory(chosen) else { throw Failure.folderUnavailable }
        var found: [(source: URL, profile: Profile)] = []
        var claimed = Set<String>()
        func claim(_ source: URL, _ profile: Profile) {
            guard !claimed.contains(profile.variant) else { return }
            claimed.insert(profile.variant)
            found.append((source, profile))
        }
        // A truncated or unreadable listing leaves absence unsettled; an empty result must
        // then not be mistaken for "nothing is installed here" by the caller.
        var undetermined = false
        // Direct checkpoint: the selected folder is itself a model directory.
        if let match = try? identify(chosen, profiles: profiles) { claim(chosen, match) }
        // Canonical and managed layouts publish checkpoints under <root>/<variant>/<revision>.
        for root in [chosen, chosen.appendingPathComponent("sumire-models", isDirectory: true)] {
            guard isCandidateDirectory(root, inside: chosen) else { continue }
            let rootEntries: Set<String>
            do { rootEntries = Set(try listedEntryNames(root)) } catch { undetermined = true; continue }
            for profile in profiles where !claimed.contains(profile.variant) {
                guard rootEntries.contains(profile.variant) else { continue }
                let variant = root.appendingPathComponent(profile.variant, isDirectory: true)
                guard isCandidateDirectory(variant, inside: chosen) else { continue }
                if let pinned = try? destination(profile: profile, modelsRoot: root),
                   isCandidateDirectory(pinned, inside: chosen),
                   (try? validate(pinned, profile: profile, followingLinks: true)) != nil {
                    claim(pinned, profile)
                    continue
                }
                do {
                    let listing = try childListing(of: variant, inside: chosen)
                    for candidate in listing.candidates {
                        if (try? validate(candidate, profile: profile, followingLinks: true)) != nil {
                            claim(candidate, profile)
                            break
                        }
                    }
                    if listing.truncated { undetermined = true }
                } catch { undetermined = true }
            }
        }
        // Immediate child folders: a collection of model directories, each one itself.
        do {
            let listing = try childListing(of: chosen, inside: chosen)
            for candidate in listing.candidates {
                if let match = try? identify(candidate, profiles: profiles) { claim(candidate, match) }
            }
            if listing.truncated { undetermined = true }
        } catch { undetermined = true }
        // Nothing valid and something unsettled: surface the gap instead of starting a
        // download over entries that were never examined.
        if found.isEmpty && undetermined { throw Failure.folderUnavailable }
        return found
    }

    /// True when `url` is a real directory, or a symlink resolving to a real directory
    /// inside `chosen`. Missing entries, files, broken links and outside links are false.
    private static func isCandidateDirectory(_ url: URL, inside chosen: URL) -> Bool {
        guard let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
        if values.isSymbolicLink == true {
            let resolved = url.resolvingSymlinksInPath()
            guard resolvesInside(resolved, chosen) else { return false }
            return isDirectory(resolved)
        }
        return values.isDirectory == true
    }

    private static func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
    }

    private static func resolvesInside(_ url: URL, _ chosen: URL) -> Bool {
        let resolved = url.resolvingSymlinksInPath().path
        let prefix = chosen.path.hasSuffix("/") ? chosen.path : chosen.path + "/"
        return resolved == chosen.path || resolved.hasPrefix(prefix)
    }

    /// Sorted, non-hidden child directories of `url` passing `isCandidateDirectory`,
    /// bounded by `discoveryEntryLimit`. `truncated` marks a listing the bound stopped
    /// early: entries past the limit were not examined. A failed listing throws.
    private static func childListing(of url: URL, inside chosen: URL) throws -> (candidates: [URL], truncated: Bool) {
        var candidates: [URL] = []
        for name in try listedEntryNames(url) {
            let candidate = url.appendingPathComponent(name)
            guard isCandidateDirectory(candidate, inside: chosen) else { continue }
            if candidates.count == discoveryEntryLimit { return (candidates, true) }
            candidates.append(candidate)
        }
        return (candidates, false)
    }

    private static func listedEntryNames(_ url: URL) throws -> [String] {
        do {
            return try FileManager.default.contentsOfDirectory(atPath: url.path)
                .filter { !$0.hasPrefix(".") }.sorted()
        } catch {
            throw Failure.folderUnavailable
        }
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
