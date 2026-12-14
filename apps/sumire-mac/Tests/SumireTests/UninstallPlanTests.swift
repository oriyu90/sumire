import Foundation
import XCTest
@testable import sumire

final class UninstallPlanTests: XCTestCase {
    private let fm = FileManager.default

    private var profile: LocalModelImport.Profile {
        .init(variant: "oq4e", revision: String(repeating: "a", count: 40), status: "verified",
              architecture: "qwen4_moe", bytes: 7, required_files: ["model-00001-of-00001.safetensors"])
    }

    private func directory(_ url: URL) throws {
        try fm.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func makeCheckpoint(at root: URL, receipt: Bool) throws -> URL {
        let path = try LocalModelImport.destination(profile: profile, modelsRoot: root)
        try directory(path)
        let shard = profile.shards[0]
        let contents = [
            "config.json": #"{"model_type":"qwen4_moe"}"#,
            "model.safetensors.index.json": "{\"metadata\":{\"total_size\":7},\"weight_map\":{\"a\":\"\(shard)\"}}",
            "tokenizer_config.json": "{}", "tiktoken.model": "test", shard: "weights",
        ]
        for (name, value) in contents { try Data(value.utf8).write(to: path.appendingPathComponent(name)) }
        if receipt { try Data(profile.revision.utf8).write(to: path.appendingPathComponent(ModelDownload.ownershipReceiptName)) }
        return path.standardizedFileURL
    }

    func testPlanKeepsImportedOriginalsAndOnlyMovesOwnedCheckpoints() throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let app = apps.appendingPathComponent("sumire.app")
        let data = root.appendingPathComponent("Support")
        let cache = root.appendingPathComponent("Cache")
        let internalModels = data.appendingPathComponent("Models")
        let ownedExternal = root.appendingPathComponent("new/sumire-models")
        let legacyExternal = root.appendingPathComponent("old/sumire-models")
        let originalRoot = root.appendingPathComponent("original")
        let workerCache = data.appendingPathComponent("Cache")
        for dir in [app, data.appendingPathComponent("Config"), cache, workerCache] { try directory(dir) }
        let original = try makeCheckpoint(at: originalRoot, receipt: false)
        let internalLink = try LocalModelImport.destination(profile: profile, modelsRoot: internalModels)
        try directory(internalLink)
        for name in profile.dataFiles {
            try fm.createSymbolicLink(at: internalLink.appendingPathComponent(name), withDestinationURL: original.appendingPathComponent(name))
        }
        let external = try makeCheckpoint(at: ownedExternal, receipt: true)
        let unmarked = try makeCheckpoint(at: legacyExternal, receipt: false)
        for mode in UninstallPlan.Mode.allCases {
            let plan = try UninstallPlan.make(mode: mode, app: app, appDirectories: [apps], root: data, cache: cache,
                                              modelRoots: [ownedExternal, legacyExternal, originalRoot], profiles: [profile])
            var moved: [String] = []
            var registrationRemoved = false
            try plan.perform(trash: { moved.append($0.path) }, removeRegistration: { registrationRemoved = true })
            XCTAssertTrue(registrationRemoved)
            XCTAssertEqual(moved.last, app.path)
            XCTAssertTrue(moved.contains(workerCache.path))
            XCTAssertFalse(moved.contains(original.path))
            XCTAssertFalse(moved.contains(unmarked.path))
            XCTAssertEqual(moved.contains(external.path), mode == .removeModels)
            XCTAssertEqual(moved.contains(internalLink.path), mode == .removeModels)
        }
    }

    func testRefusesIfImportedOriginalWouldBeMovedAsAppData() throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let app = apps.appendingPathComponent("sumire.app")
        let data = root.appendingPathComponent("Support")
        let cache = root.appendingPathComponent("Cache")
        try directory(app)
        let original = try makeCheckpoint(at: data.appendingPathComponent("State/original"), receipt: false)
        let linked = try LocalModelImport.destination(profile: profile, modelsRoot: data.appendingPathComponent("Models"))
        try directory(linked)
        let name = profile.shards[0]
        try fm.createSymbolicLink(at: linked.appendingPathComponent(name), withDestinationURL: original.appendingPathComponent(name))
        for mode in UninstallPlan.Mode.allCases {
            XCTAssertThrowsError(try UninstallPlan.make(mode: mode, app: app, appDirectories: [apps], root: data,
                                                         cache: cache, modelRoots: [], profiles: [profile]))
        }
    }

    func testRejectsChangedCheckpointBeforeSideEffects() throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let app = apps.appendingPathComponent("sumire.app")
        let data = root.appendingPathComponent("Support")
        let cache = root.appendingPathComponent("Cache")
        let models = root.appendingPathComponent("external/sumire-models")
        try directory(app)
        let checkpoint = try makeCheckpoint(at: models, receipt: true)
        let approved = try UninstallPlan.make(mode: .removeModels, app: app, appDirectories: [apps], root: data,
                                               cache: cache, modelRoots: [models], profiles: [profile])
        XCTAssertEqual(approved.models.map(\.url), [checkpoint])
        try Data("not a sumire file".utf8).write(to: checkpoint.appendingPathComponent("personal-notes.txt"))
        XCTAssertThrowsError(try approved.perform(trash: { _ in XCTFail("moved a changed checkpoint") },
                                                  removeRegistration: { XCTFail("touched registration before revalidation") }))
    }

    func testRejectsSymlinkAndReplacementBeforeSideEffects() throws {
        let root = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        let apps = root.appendingPathComponent("Applications")
        let app = apps.appendingPathComponent("sumire.app")
        let data = root.appendingPathComponent("Support")
        let cache = root.appendingPathComponent("Cache")
        let config = data.appendingPathComponent("Config")
        let outside = root.appendingPathComponent("Outside")
        for dir in [app, data, outside] { try directory(dir) }
        try fm.createSymbolicLink(at: config, withDestinationURL: outside)
        func plan() throws -> UninstallPlan {
            try UninstallPlan.make(mode: .keepModels, app: app, appDirectories: [apps], root: data, cache: cache,
                                   modelRoots: [], profiles: [])
        }
        XCTAssertThrowsError(try plan())
        try fm.removeItem(at: config)
        try directory(config)
        let approved = try plan()
        try fm.moveItem(at: config, to: data.appendingPathComponent("OldConfig"))
        try directory(config)
        XCTAssertThrowsError(try approved.perform(trash: { _ in XCTFail("moved a changed target") },
                                                  removeRegistration: { XCTFail("touched registration after identity change") }))
    }
}
