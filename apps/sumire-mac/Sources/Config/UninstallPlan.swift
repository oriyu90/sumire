import Darwin
import Foundation

struct UninstallPlan: Equatable {
    enum Mode: CaseIterable, Identifiable {
        case keepModels, removeModels
        var id: Self { self }
    }

    enum Failure: Error {
        case unsupportedLocation, unsafePath, changed, workerRunning
    }

    struct Target: Equatable {
        let url: URL
        private let stamp: Stamp
        private let allowRootOwner: Bool
        private let contents: [String: Stamp]?

        private struct Stamp: Equatable {
            let device: dev_t
            let inode: ino_t
            let mode: mode_t
            let owner: uid_t
            let changedSeconds: Int
            let changedNanoseconds: Int

            init(_ info: stat, trackChanges: Bool = false) {
                device = info.st_dev
                inode = info.st_ino
                mode = info.st_mode
                owner = info.st_uid
                changedSeconds = trackChanges ? info.st_ctimespec.tv_sec : 0
                changedNanoseconds = trackChanges ? info.st_ctimespec.tv_nsec : 0
            }
        }

        init?(_ url: URL, type: mode_t, allowRootOwner: Bool = false, checkpoint: Bool = false) throws {
            let url = url.standardizedFileURL
            var info = stat()
            if lstat(url.path, &info) != 0 {
                if errno == ENOENT { return nil }
                throw Failure.unsafePath
            }
            guard info.st_mode & S_IFMT == type, info.st_uid == geteuid() || (allowRootOwner && info.st_uid == 0),
                  url.resolvingSymlinksInPath().standardizedFileURL.path == url.path else { throw Failure.unsafePath }
            self.url = url
            self.allowRootOwner = allowRootOwner
            stamp = Stamp(info, trackChanges: checkpoint)
            if checkpoint {
                var entries: [String: Stamp] = [:]
                for name in try FileManager.default.contentsOfDirectory(atPath: url.path) {
                    var child = stat()
                    guard lstat(url.appendingPathComponent(name).path, &child) == 0 else { throw Failure.changed }
                    entries[name] = Stamp(child, trackChanges: true)
                }
                contents = entries
            } else {
                contents = nil
            }
        }

        var checkpointEntries: Set<String> { Set(contents?.keys.map { $0 } ?? []) }

        func verify() throws {
            guard try Target(url, type: stamp.mode & S_IFMT, allowRootOwner: allowRootOwner,
                             checkpoint: contents != nil) == self else { throw Failure.changed }
        }
    }

    let mode: Mode
    let app: Target
    let data: [Target]
    let models: [Target]

    private static let dataNames = ["Config", "State", "Ownership", "Ngram", "Runtime", "Operations", "Logs", "Cache"]

    static func make(mode: Mode, app: URL, appDirectories: [URL], root: URL, cache: URL,
                     modelRoots: [URL], profiles: [LocalModelImport.Profile]) throws -> Self {
        let main = app.standardizedFileURL
        guard main.lastPathComponent == ProductIdentity.displayName + ".app",
              appDirectories.contains(where: { $0.standardizedFileURL.path == main.deletingLastPathComponent().path }),
              let bundle = try Target(main, type: S_IFDIR, allowRootOwner: true) else { throw Failure.unsupportedLocation }
        let root = root.standardizedFileURL
        let cache = cache.standardizedFileURL
        _ = try Target(root, type: S_IFDIR)
        var data = try dataNames.compactMap { try Target(root.appendingPathComponent($0), type: S_IFDIR) }
        if let item = try Target(root.appendingPathComponent("base-path"), type: S_IFREG) { data.append(item) }
        if let item = try Target(cache, type: S_IFDIR) { data.append(item) }

        let primary = root.appendingPathComponent("Models", isDirectory: true).standardizedFileURL
        // Refuse if ordinary app removal would also move a custom model root
        // or an original borrowed by one of our managed checkpoint links.
        let outgoing = ([bundle] + data).map { $0.url.path.lowercased() }
        func verifyPreserved(_ location: URL) throws {
            let path = location.resolvingSymlinksInPath().standardizedFileURL.path.lowercased()
            guard !outgoing.contains(where: { path == $0 || path.hasPrefix($0 + "/") }) else {
                throw Failure.unsafePath
            }
        }
        for location in [primary] + modelRoots {
            try verifyPreserved(location)
            for profile in profiles {
                let dir = try LocalModelImport.destination(profile: profile, modelsRoot: location)
                try verifyPreserved(dir)
                for name in profile.dataFiles {
                    let file = dir.appendingPathComponent(name)
                    if (try? FileManager.default.destinationOfSymbolicLink(atPath: file.path)) != nil {
                        try verifyPreserved(file)
                    }
                }
            }
        }
        var modelTargets: [Target] = []
        if mode == .removeModels {
            var seen = Set<String>()
            for location in [primary] + modelRoots.map(\.standardizedFileURL) where seen.insert(location.path).inserted {
                let internalRoot = location.path == primary.path
                guard internalRoot || location.lastPathComponent == "sumire-models",
                      let folder = try? Target(location, type: S_IFDIR) else { continue }
                modelTargets.append(contentsOf: try modelTargetsAt(folder, internalRoot: internalRoot, profiles: profiles))
            }
        }
        return Self(mode: mode, app: bundle, data: data, models: modelTargets)
    }

    private static func modelTargetsAt(_ root: Target, internalRoot: Bool,
                                       profiles: [LocalModelImport.Profile]) throws -> [Target] {
        try root.verify()
        var result: [Target] = []
        for profile in profiles {
            let expected = try LocalModelImport.destination(profile: profile, modelsRoot: root.url).standardizedFileURL
            guard let dir = try Target(expected, type: S_IFDIR, checkpoint: true) else { continue }
            let expectedFiles = Set(profile.dataFiles)
            let contents = dir.checkpointEntries
            guard contents.subtracting([ModelDownload.ownershipReceiptName]) == expectedFiles else { continue }
            let receipt = expected.appendingPathComponent(ModelDownload.ownershipReceiptName)
            if !internalRoot {
                guard let stamp = try? Target(receipt, type: S_IFREG),
                      (try? stamp.url.resourceValues(forKeys: [.fileSizeKey]).fileSize) == profile.revision.utf8.count,
                      (try? String(contentsOf: stamp.url, encoding: .utf8)) == profile.revision else { continue }
            }
            if (try? LocalModelImport.validate(expected, profile: profile)) != nil
                || (internalRoot && contents == expectedFiles && expectedFiles.allSatisfy {
                    (try? FileManager.default.destinationOfSymbolicLink(atPath: expected.appendingPathComponent($0).path)) != nil
                }) {
                try dir.verify()
                result.append(dir)
            }
        }
        return result
    }

    func perform(trash: (URL) throws -> Void, removeRegistration: () throws -> Void) throws {
        for item in [app] + data + models { try item.verify() }
        try removeRegistration()
        for item in models + data + [app] {
            try item.verify()
            try trash(item.url)
        }
    }
}
