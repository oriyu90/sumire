import XCTest
@testable import sumire

final class SumireTests: XCTestCase {
    func testLocalModelLinksOnlyAllowedFilesAndNeverOverwrites() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let source = root.appendingPathComponent("model")
        let output = root.appendingPathComponent("Models")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let shard = "model-00001-of-00001.safetensors"
        let profile = LocalModelImport.Profile(variant: "oq4e", revision: String(repeating: "a", count: 40),
                                               status: "verified", architecture: "qwen4_moe", bytes: 42,
                                               required_files: [shard, "encoding_qwen4.py"])
        let data: [String: String] = [
            "config.json": "{\"model_type\":\"qwen4_moe\"}",
            "model.safetensors.index.json": "{\"metadata\":{\"total_size\":42},\"weight_map\":{\"x\":\"\(shard)\"}}",
            "tiktoken.model": "test", "tokenizer_config.json": "{}", shard: "test shard",
            "encoding_qwen4.py": "not imported",
        ]
        for (name, content) in data {
            try content.write(to: source.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        XCTAssertEqual(try LocalModelImport.identify(source, profiles: [profile]).variant, "oq4e")
        try LocalModelImport.link(from: source, to: output, profile: profile)
        let destination = try LocalModelImport.destination(profile: profile, modelsRoot: output)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)), Set(profile.dataFiles))
        for name in profile.dataFiles {
            let link = destination.appendingPathComponent(name)
            XCTAssertTrue(try link.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true)
            XCTAssertEqual(link.resolvingSymlinksInPath().path, source.appendingPathComponent(name).resolvingSymlinksInPath().path)
        }
        XCTAssertNoThrow(try LocalModelImport.validate(destination, profile: profile, followingLinks: true))
        XCTAssertThrowsError(try LocalModelImport.validate(destination, profile: profile))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent(shard), encoding: .utf8), "test shard")
        XCTAssertThrowsError(try LocalModelImport.link(from: source, to: output, profile: profile))
        try FileManager.default.removeItem(at: source.appendingPathComponent(shard))
        XCTAssertThrowsError(try LocalModelImport.validate(destination, profile: profile, followingLinks: true))
        let bad = LocalModelImport.Profile(variant: "oq4e", revision: "../../outside", status: "verified",
                                           architecture: "qwen4_moe", bytes: 42, required_files: [shard])
        XCTAssertThrowsError(try LocalModelImport.destination(profile: bad, modelsRoot: output))
    }

    func testFaultLogIgnoresRawOutputAndCapsHistory() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let log = root.appendingPathComponent("worker.log")
        try "raw output placeholder".write(to: log, atomically: true, encoding: .utf8)
        let moment = Date(timeIntervalSince1970: 0)
        for code in 0..<400 {
            try WorkerFaultLog.record(.worker_exit, code: Int32(code), at: log, now: moment)
        }
        let data = try Data(contentsOf: log)
        XCTAssertLessThanOrEqual(data.count, WorkerFaultLog.capacity)
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(text.contains("raw output"))
        XCTAssertFalse(text.contains(" status=0\n"))
        XCTAssertTrue(text.hasSuffix("worker_exit status=399\n"))
    }

    func testLanguageChoicePersistsWithoutChangingTheSystemLocale() throws {
        let suite = "sumire-language-tests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        XCTAssertNil(AppLanguage.stored(in: defaults))
        XCTAssertEqual(AppLanguage.language(matching: "ja-JP"), .japanese)
        XCTAssertEqual(AppLanguage.language(matching: "zh-Hant-HK"), .traditionalChinese)
        XCTAssertEqual(AppLanguage.language(matching: "pt-PT"), .europeanPortuguese)
        let systemLocale = Locale.preferredLanguages
        AppLanguage.select(.japanese, in: defaults)
        let reopened = try XCTUnwrap(UserDefaults(suiteName: suite))
        XCTAssertEqual(AppLanguage.stored(in: reopened), .japanese)
        XCTAssertEqual(Locale.preferredLanguages, systemLocale)
    }

    func testProductIdentity() {
        XCTAssertEqual(ProductIdentity.displayName, "sumire")
        XCTAssertEqual(ProductIdentity.bundleID, "app.oriyu90.sumire")
        XCTAssertEqual(ProductIdentity.bundleIDDev, "app.oriyu90.sumire.dev")
    }
}
