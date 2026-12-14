import CryptoKit
import XCTest
@testable import sumire

final class ModelDownloadTests: XCTestCase {
    private func fixture() -> (LocalModelImport.Profile, [String: Data]) {
        let shard = "model-00001-of-00001.safetensors"
        let data = [
            "config.json": Data(#"{"model_type":"qwen4_moe"}"#.utf8),
            "model.safetensors.index.json": Data("{\"metadata\":{\"total_size\":42},\"weight_map\":{\"a\":\"\(shard)\"}}".utf8),
            "tokenizer_config.json": Data("{}".utf8), "tiktoken.model": Data("test".utf8), shard: Data("weights".utf8),
        ]
        let artifacts = data.mapValues { value in
            LocalModelImport.Artifact(bytes: Int64(value.count), sha256: SHA256.hash(data: value).map { String(format: "%02x", $0) }.joined())
        }
        return (LocalModelImport.Profile(repo: "studio-rizi/Qwen4-35B-A3B-Uncensored-oQ2.5e-mtp", artifacts: artifacts,
                                         variant: "oq2_5e", revision: String(repeating: "a", count: 40), status: "verified",
                                         architecture: "qwen4_moe", bytes: 42, required_files: data.keys.sorted()), data)
    }

    func testIntegrityFailureDoesNotPublishAndRetryReusesCompletedFile() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: root) }
        let models = root.appendingPathComponent("Models")
        let (profile, files) = fixture()
        let dest = try LocalModelImport.destination(profile: profile, modelsRoot: models)
        var requests = [String]()
        let fixtureURL: ModelDownload.Transfer = { url, size, progress in
            XCTAssertEqual(url.host, "huggingface.co")
            XCTAssertTrue(url.path.contains("/resolve/\(profile.revision)/"))
            let name = url.lastPathComponent
            requests.append(name)
            let content = try XCTUnwrap(files[name])
            XCTAssertEqual(Int64(content.count), size)
            let file = root.appendingPathComponent(UUID().uuidString)
            try content.write(to: file)
            progress(size)
            return file
        }
        do {
            try await ModelDownload.install(profile, in: models, progress: { _, _ in }) { url, size, report in
                let file = try await fixtureURL(url, size, report)
                if requests.count == 2 { try Data(repeating: 0, count: Int(size)).write(to: file) }
                return file
            }
            XCTFail("Corrupt bytes of the correct size should fail")
        } catch let failure as ModelDownload.Failure {
            XCTAssertEqual(failure, .integrity("model.safetensors.index.json"))
        }
        XCTAssertFalse(fm.fileExists(atPath: dest.path))
        XCTAssertEqual(requests, Array(profile.dataFiles.prefix(2)))
        requests.removeAll()
        try await ModelDownload.install(profile, in: models, progress: { _, _ in }, transfer: fixtureURL)
        XCTAssertEqual(requests, Array(profile.dataFiles.dropFirst()))
        let receipt = dest.appendingPathComponent(ModelDownload.ownershipReceiptName)
        XCTAssertEqual(try String(contentsOf: receipt, encoding: .utf8), profile.revision)
        XCTAssertEqual(Set(try fm.contentsOfDirectory(atPath: dest.path)), Set(files.keys).union([receipt.lastPathComponent]))
        requests.removeAll()
        try await ModelDownload.install(profile, in: models, progress: { _, _ in }, transfer: fixtureURL)
        XCTAssertEqual(requests, [])
    }

    func testCancellingCustomDownloadRemovesOnlyFilesFromThisAttempt() async throws {
        let fm = FileManager.default
        let selected = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: selected, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: selected) }
        let root = selected.appendingPathComponent("sumire-models")
        let (profile, files) = fixture()
        let dest = try LocalModelImport.destination(profile: profile, modelsRoot: root)
        let stage = dest.deletingLastPathComponent().appendingPathComponent(".download-\(profile.revision)")
        try fm.createDirectory(at: stage, withIntermediateDirectories: true)
        let cached = profile.dataFiles[0]
        let first = profile.dataFiles[1]
        try XCTUnwrap(files[cached]).write(to: stage.appendingPathComponent(cached))
        let (transferStarted, signal) = AsyncStream<Void>.makeStream()
        let job = Task.detached {
            try await ModelDownload.install(profile, in: root, discardOnCancel: true, progress: { _, _ in }) { url, _, _ in
                if url.lastPathComponent == first {
                    let temporary = selected.appendingPathComponent("transfer")
                    try XCTUnwrap(files[first]).write(to: temporary)
                    return temporary
                }
                signal.yield()
                try await Task.sleep(for: .seconds(30))
                throw CocoaError(.fileReadUnknown)
            }
        }
        Task { _ = await job.result; signal.finish() }
        var iterator = transferStarted.makeAsyncIterator()
        let started = await iterator.next()
        XCTAssertNotNil(started)
        XCTAssertTrue(fm.fileExists(atPath: stage.appendingPathComponent(first).path))
        job.cancel()
        do {
            try await job.value
            XCTFail("Cancelled job should not finish")
        } catch is CancellationError {
            XCTAssertEqual(try fm.contentsOfDirectory(atPath: stage.path), [cached])
            XCTAssertFalse(fm.fileExists(atPath: dest.path))
        }
    }

    func testDownloadHostAndStoragePolicy() throws {
        for host in ["huggingface.co", "cas-bridge.xethub.hf.co"] {
            XCTAssertTrue(ModelDownload.allows(URL(string: "https://\(host)/model")))
        }
        for url in ["http://huggingface.co/model", "https://huggingface.co.example.org/model", "https://foo:bar@huggingface.co/model", "https://hf.co.example.org/model"] {
            XCTAssertFalse(ModelDownload.allows(URL(string: url)))
        }
        XCTAssertThrowsError(try ModelDownload.checkSpace(at: FileManager.default.temporaryDirectory, needed: 16_000_000_000_000_000)) {
            XCTAssertEqual($0 as? ModelDownload.Failure, .insufficientSpace)
        }
    }
}
