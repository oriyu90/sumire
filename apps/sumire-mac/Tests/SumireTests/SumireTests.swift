import XCTest
@testable import sumire

final class SumireTests: XCTestCase {
    func testLocalModelImportCopiesOnlyDataAndNeverOverwrites() throws {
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
        try LocalModelImport.copy(from: source, to: output, profile: profile)
        let destination = try LocalModelImport.destination(profile: profile, modelsRoot: output)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: destination.path)), Set(profile.dataFiles))
        XCTAssertEqual(try String(contentsOf: source.appendingPathComponent(shard), encoding: .utf8), "test shard")
        XCTAssertThrowsError(try LocalModelImport.copy(from: source, to: output, profile: profile))
        let bad = LocalModelImport.Profile(variant: "oq4e", revision: "../../outside", status: "verified",
                                           architecture: "qwen4_moe", bytes: 42, required_files: [shard])
        XCTAssertThrowsError(try LocalModelImport.destination(profile: bad, modelsRoot: output))
    }

    func testProductIdentity() {
        XCTAssertEqual(ProductIdentity.displayName, "sumire")
        XCTAssertEqual(ProductIdentity.bundleID, "app.oriyu90.sumire")
        XCTAssertEqual(ProductIdentity.bundleIDDev, "app.oriyu90.sumire.dev")
    }
}
