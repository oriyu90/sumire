import XCTest
@testable import sumire

/// Discovery fixtures for `LocalModelImport.discover`: direct, canonical, nested (managed),
/// immediate-child collections, empty/partial/mismatched candidates, path visibility and
/// deterministic ordering. Checkpoints are tiny — discovery must never hash model weights.
final class ModelFolderDiscoveryTests: XCTestCase {
    private static let revisionA = String(repeating: "a", count: 40)
    private static let revisionB = String(repeating: "b", count: 40)
    private static let shardA = "model-00001-of-00001.safetensors"
    private static let shardB = "model-00002-of-00002.safetensors"

    private static func profile(_ variant: String, revision: String, architecture: String = "qwen4_moe",
                                bytes: Int64 = 42, shard: String = ModelFolderDiscoveryTests.shardA,
                                artifacts: [String: LocalModelImport.Artifact]? = nil) -> LocalModelImport.Profile {
        LocalModelImport.Profile(repo: nil, artifacts: artifacts, variant: variant, revision: revision, status: "verified",
                                 architecture: architecture, bytes: bytes,
                                 required_files: ["config.json", "model.safetensors.index.json", "tokenizer_config.json",
                                                  "tiktoken.model", shard])
    }

    private var profileA: LocalModelImport.Profile { Self.profile("oq4e", revision: Self.revisionA) }
    private var profileB: LocalModelImport.Profile {
        Self.profile("oq2_5e", revision: Self.revisionB, architecture: "lfm3_moe", bytes: 7, shard: Self.shardB)
    }

    private func makeRoot(_ name: String) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("sumire-discovery-\(name)-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        return root
    }

    /// Writes the checkpoint files that validate against `profile`.
    @discardableResult
    private func writeCheckpoint(into directory: URL, profile: LocalModelImport.Profile,
                                 architectureOverride: String? = nil, totalSizeOverride: Int64? = nil,
                                 omitFirstShard: Bool = false, shardAsSymlink: Bool = false) throws -> URL {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let architecture = architectureOverride ?? profile.architecture
        try Data(#"{"model_type":"\#(architecture)"}"#.utf8).write(to: directory.appendingPathComponent("config.json"))
        let weightMap = Dictionary(uniqueKeysWithValues: profile.shards.map { ("tensor-\($0)", $0) })
        let index: [String: Any] = ["metadata": ["total_size": totalSizeOverride ?? profile.bytes], "weight_map": weightMap]
        try JSONSerialization.data(withJSONObject: index).write(to: directory.appendingPathComponent("model.safetensors.index.json"))
        try Data(#"{"add_bos_token":true}"#.utf8).write(to: directory.appendingPathComponent("tokenizer_config.json"))
        try Data("tokens".utf8).write(to: directory.appendingPathComponent("tiktoken.model"))
        let shards = omitFirstShard ? Array(profile.shards.dropFirst()) : profile.shards
        for shard in shards {
            let target = directory.appendingPathComponent(shard)
            if shardAsSymlink {
                let blob = directory.appendingPathComponent("blob-\(shard)")
                try Data("weights".utf8).write(to: blob)
                try fm.createSymbolicLink(at: target, withDestinationURL: blob)
            } else {
                try Data("weights".utf8).write(to: target)
            }
        }
        return directory
    }

    private func expectFolderUnavailable(_ work: () throws -> Any, file: StaticString = #filePath, line: UInt = #line) {
        do { _ = try work(); XCTFail("expected folderUnavailable", file: file, line: line) }
        catch let failure as LocalModelImport.Failure {
            if case .folderUnavailable = failure { return }
            XCTFail("unexpected failure \(failure)", file: file, line: line)
        } catch { XCTFail("unexpected error \(error)", file: file, line: line) }
    }

    func testDirectCheckpointIsFoundAtTheFolderItself() throws {
        let root = try makeRoot("direct")
        defer { try? FileManager.default.removeItem(at: root) }
        try writeCheckpoint(into: root, profile: profileA)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.map { $0.profile.variant }, ["oq4e"])
        XCTAssertEqual(found.first?.source.path, root.resolvingSymlinksInPath().path)
    }

    func testCanonicalAndManagedLayoutsAreDiscovered() throws {
        let root = try makeRoot("layouts")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        let canonical = resolved.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionA)
        let managed = resolved.appendingPathComponent("sumire-models").appendingPathComponent("oq2_5e")
            .appendingPathComponent(Self.revisionB)
        try writeCheckpoint(into: canonical, profile: profileA)
        try writeCheckpoint(into: managed, profile: profileB)
        let found = try LocalModelImport.discover(root, profiles: [profileA, profileB])
        XCTAssertEqual(found.map { $0.profile.variant }, ["oq4e", "oq2_5e"])
        XCTAssertEqual(found[0].source.path, canonical.path)
        XCTAssertEqual(found[1].source.path, managed.path)
    }

    func testTierOrderDirectBeatsManagedAndChild() throws {
        let root = try makeRoot("tier")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        try writeCheckpoint(into: root, profile: profileA)
        let managed = root.appendingPathComponent("sumire-models").appendingPathComponent("oq4e")
            .appendingPathComponent(Self.revisionA)
        try writeCheckpoint(into: managed, profile: profileA)
        try writeCheckpoint(into: root.appendingPathComponent("Imported"), profile: profileA)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.path, resolved.path)
    }

    func testCanonicalBeatsManagedForTheSameVariant() throws {
        let root = try makeRoot("canonical-wins")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        let canonical = resolved.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionA)
        let managed = resolved.appendingPathComponent("sumire-models").appendingPathComponent("oq4e")
            .appendingPathComponent(Self.revisionB)
        try writeCheckpoint(into: canonical, profile: profileA)
        try writeCheckpoint(into: managed, profile: profileA)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.path, canonical.path)
    }

    func testImmediateChildFoldersFormTheCollection() throws {
        let root = try makeRoot("collection")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        try writeCheckpoint(into: root.appendingPathComponent("Zebra"), profile: profileB)
        try writeCheckpoint(into: root.appendingPathComponent("Alpha"), profile: profileA)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Notes"), withIntermediateDirectories: true)
        try Data("notes".utf8).write(to: root.appendingPathComponent("README.md"))
        let found = try LocalModelImport.discover(root, profiles: [profileA, profileB])
        XCTAssertEqual(found.map { $0.profile.variant }, ["oq4e", "oq2_5e"])
        XCTAssertEqual(found.map { $0.source.lastPathComponent }, ["Alpha", "Zebra"])
        XCTAssertEqual(found[0].source.path, resolved.appendingPathComponent("Alpha").path)
        XCTAssertEqual(found[1].source.path, resolved.appendingPathComponent("Zebra").path)
    }

    func testEmptyFolderAndEmptyProfilesReturnNoMatches() throws {
        let root = try makeRoot("empty")
        defer { try? FileManager.default.removeItem(at: root) }
        XCTAssertTrue(try LocalModelImport.discover(root, profiles: [profileA]).isEmpty)
        XCTAssertTrue(try LocalModelImport.discover(root, profiles: []).isEmpty)
    }

    func testMissingFolderAndPlainFileThrow() throws {
        let root = try makeRoot("missing")
        defer { try? FileManager.default.removeItem(at: root) }
        expectFolderUnavailable { try LocalModelImport.discover(root.appendingPathComponent("missing"), profiles: [profileA]) }
        let file = root.appendingPathComponent("plain.txt")
        try Data("x".utf8).write(to: file)
        expectFolderUnavailable { try LocalModelImport.discover(file, profiles: [profileA]) }
    }

    func testPartialMismatchedAndPinnedCandidatesAreSkipped() throws {
        let root = try makeRoot("candidates")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        try writeCheckpoint(into: root.appendingPathComponent("Partial"), profile: profileA, omitFirstShard: true)
        try writeCheckpoint(into: root.appendingPathComponent("WrongType"), profile: profileA, architectureOverride: "llama")
        try writeCheckpoint(into: root.appendingPathComponent("WrongSize"), profile: profileA, totalSizeOverride: 99)
        try writeCheckpoint(into: root.appendingPathComponent("Valid"), profile: profileA)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.path, resolved.appendingPathComponent("Valid").path)
        // The same layout through an artifact pin that does not match the written bytes.
        let pinned = Self.profile("oq4e", revision: Self.revisionA,
            artifacts: ["config.json": LocalModelImport.Artifact(bytes: 999, sha256: String(repeating: "0", count: 64))])
        XCTAssertTrue(try LocalModelImport.discover(root, profiles: [pinned]).isEmpty)
    }

    func testHiddenOutsideBrokenAndInsideSymlinks() throws {
        let fm = FileManager.default
        let root = try makeRoot("links")
        defer { try? fm.removeItem(at: root) }
        let outside = root.deletingLastPathComponent().appendingPathComponent("sumire-discovery-outside-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: outside) }
        let resolved = root.resolvingSymlinksInPath()
        try writeCheckpoint(into: root.appendingPathComponent(".hidden-model"), profile: profileA)
        try writeCheckpoint(into: outside.appendingPathComponent("Model"), profile: profileA)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Linked"), withDestinationURL: outside)
        try writeCheckpoint(into: root.appendingPathComponent("Real"), profile: profileA)
        try fm.createSymbolicLink(at: root.appendingPathComponent("Alias"), withDestinationURL: root.appendingPathComponent("Real"))
        try fm.createSymbolicLink(at: root.appendingPathComponent("Broken"), withDestinationURL: root.appendingPathComponent("Gone"))
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        // Alias sorts before Real and resolves inside the folder: the claim goes through the link path.
        XCTAssertEqual(found.first?.source.path, resolved.appendingPathComponent("Alias").path)
    }

    func testSymlinkedLayoutDirectoriesFollowOnlyInsideTheFolder() throws {
        let fm = FileManager.default
        let root = try makeRoot("symlink-layout")
        defer { try? fm.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        // Inside: <root>/oq4e is a link to <root>/store/oq4e holding the checkpoint.
        let store = root.appendingPathComponent("store").appendingPathComponent("oq4e")
        try writeCheckpoint(into: store.appendingPathComponent(Self.revisionA), profile: profileA)
        try fm.createSymbolicLink(at: root.appendingPathComponent("oq4e"), withDestinationURL: store)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        // The source stays on the link path the user selected, not the resolved target.
        XCTAssertEqual(found.first?.source.path, resolved.appendingPathComponent("oq4e")
            .appendingPathComponent(Self.revisionA).path)
        // Outside: the same layout behind a link leaving the folder is not followed.
        let root2 = try makeRoot("symlink-outside")
        defer { try? fm.removeItem(at: root2) }
        let outside = root2.deletingLastPathComponent().appendingPathComponent("sumire-discovery-outside2-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: outside, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: outside) }
        try writeCheckpoint(into: outside.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionA), profile: profileA)
        try fm.createSymbolicLink(at: root2.appendingPathComponent("oq4e"), withDestinationURL: outside)
        XCTAssertTrue(try LocalModelImport.discover(root2, profiles: [profileA]).isEmpty)
    }

    func testLegacyShardSymlinksValidateThroughLinks() throws {
        let root = try makeRoot("shard-links")
        defer { try? FileManager.default.removeItem(at: root) }
        let resolved = root.resolvingSymlinksInPath()
        try writeCheckpoint(into: root.appendingPathComponent("Linked-shards"), profile: profileA, shardAsSymlink: true)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.path, resolved.appendingPathComponent("Linked-shards").path)
    }

    func testUnreadableDirectoriesThrowButUnrelatedOnesDoNot() throws {
        let fm = FileManager.default
        // The selected folder itself is unreadable.
        let lockedRoot = try makeRoot("locked-root")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedRoot.path)
            try? fm.removeItem(at: lockedRoot)
        }
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedRoot.path)
        expectFolderUnavailable { try LocalModelImport.discover(lockedRoot, profiles: [profileA]) }
        // A variant directory that exists but cannot be listed.
        let lockedVariant = try makeRoot("locked-variant")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedVariant.appendingPathComponent("oq4e").path)
            try? fm.removeItem(at: lockedVariant)
        }
        try fm.createDirectory(at: lockedVariant.appendingPathComponent("oq4e"), withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: lockedVariant.appendingPathComponent("oq4e").path)
        expectFolderUnavailable { try LocalModelImport.discover(lockedVariant, profiles: [profileA]) }
        // An unreadable unrelated child folder is skipped without blocking the scan.
        let mixed = try makeRoot("mixed")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: mixed.appendingPathComponent("Weird").path)
            try? fm.removeItem(at: mixed)
        }
        try writeCheckpoint(into: mixed.appendingPathComponent("Good"), profile: profileA)
        try fm.createDirectory(at: mixed.appendingPathComponent("Weird"), withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: mixed.appendingPathComponent("Weird").path)
        let found = try LocalModelImport.discover(mixed, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.lastPathComponent, "Good")
    }

    func testDirectCandidateSurvivesAnUnreadableManagedRoot() throws {
        let fm = FileManager.default
        let root = try makeRoot("direct-plus-locked")
        defer {
            try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appendingPathComponent("sumire-models").path)
            try? fm.removeItem(at: root)
        }
        let resolved = root.resolvingSymlinksInPath()
        try writeCheckpoint(into: root, profile: profileA)
        try fm.createDirectory(at: root.appendingPathComponent("sumire-models"), withIntermediateDirectories: false)
        try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: root.appendingPathComponent("sumire-models").path)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.path, resolved.path)
    }

    func testTruncatedListingWithoutMatchesIsUndetermined() throws {
        let fm = FileManager.default
        let root = try makeRoot("truncated")
        defer { try? fm.removeItem(at: root) }
        for index in 0..<130 {
            try fm.createDirectory(at: root.appendingPathComponent(String(format: "C%03d", index)), withIntermediateDirectories: false)
        }
        expectFolderUnavailable { try LocalModelImport.discover(root, profiles: [profileA]) }
    }

    func testTruncatedListingWithAMatchStillReturns() throws {
        let fm = FileManager.default
        let root = try makeRoot("truncated-match")
        defer { try? fm.removeItem(at: root) }
        for index in 0..<130 {
            try fm.createDirectory(at: root.appendingPathComponent(String(format: "C%03d", index)), withIntermediateDirectories: false)
        }
        try writeCheckpoint(into: root.appendingPathComponent("C005"), profile: profileA)
        let found = try LocalModelImport.discover(root, profiles: [profileA])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.source.lastPathComponent, "C005")
    }

    func testPinnedRevisionDirectoryWinsEvenWhenAnotherSortsFirst() throws {
        let root = try makeRoot("pinned")
        defer { try? FileManager.default.removeItem(at: root) }
        let pinnedProfile = Self.profile("oq4e", revision: Self.revisionB)
        try writeCheckpoint(into: root.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionA), profile: pinnedProfile)
        try writeCheckpoint(into: root.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionB), profile: pinnedProfile)
        let first = try LocalModelImport.discover(root, profiles: [pinnedProfile])
        let second = try LocalModelImport.discover(root, profiles: [pinnedProfile])
        XCTAssertEqual(first.count, 1)
        XCTAssertEqual(second.count, 1)
        XCTAssertEqual(first.map { $0.source.path }, second.map { $0.source.path })
        // The profile's own revision directory is preferred over the sorted-first one.
        XCTAssertEqual(first.first?.source.lastPathComponent, Self.revisionB)
    }

    func testWithoutPinnedRevisionTheSortedFirstValidOneClaims() throws {
        let root = try makeRoot("revisions")
        defer { try? FileManager.default.removeItem(at: root) }
        let other = Self.profile("oq4e", revision: String(repeating: "c", count: 40))
        try writeCheckpoint(into: root.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionB), profile: other)
        try writeCheckpoint(into: root.appendingPathComponent("oq4e").appendingPathComponent(Self.revisionA), profile: other)
        let found = try LocalModelImport.discover(root, profiles: [other])
        XCTAssertEqual(found.count, 1)
        // No directory for the profile revision: sorted order decides among valid candidates.
        XCTAssertEqual(found.first?.source.lastPathComponent, Self.revisionA)
    }

    func testChildOrderFollowsNamesNotProfilesOrCreationOrder() throws {
        let root = try makeRoot("child-order")
        defer { try? FileManager.default.removeItem(at: root) }
        try writeCheckpoint(into: root.appendingPathComponent("Zebra"), profile: profileB)
        try writeCheckpoint(into: root.appendingPathComponent("Alpha"), profile: profileA)
        let byA = try LocalModelImport.discover(root, profiles: [profileA, profileB])
        let byB = try LocalModelImport.discover(root, profiles: [profileB, profileA])
        XCTAssertEqual(byA.map { $0.profile.variant }, ["oq4e", "oq2_5e"])
        XCTAssertEqual(byB.map { $0.profile.variant }, ["oq4e", "oq2_5e"])
        XCTAssertEqual(byA.map { $0.source.lastPathComponent }, ["Alpha", "Zebra"])
        XCTAssertEqual(byB.map { $0.source.lastPathComponent }, ["Alpha", "Zebra"])
    }
}
