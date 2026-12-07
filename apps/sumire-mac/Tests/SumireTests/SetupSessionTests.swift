import XCTest
@testable import sumire

final class SetupSessionTests: XCTestCase {
    private static let profile = LocalModelImport.Profile(variant: "oq4e", revision: String(repeating: "b", count: 40),
        status: "verified", architecture: "qwen4_moe", bytes: 100, required_files: ["model-00001-of-00001.safetensors"])

    @MainActor
    func testDownloadKeepsRunningThroughNavigationAndCancel() async throws {
        let (progress, signal) = AsyncStream<Void>.makeStream()
        let (resume, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish(); signal.finish() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { $0 == 18090 }) { _, _, report in
            signal.yield()
            report(42, 100)
            for await _ in resume { break }
            try Task.checkCancellation()
        }
        session.next()
        XCTAssertEqual(session.step, .model)
        session.next()
        XCTAssertEqual(session.step, .usage)
        XCTAssertEqual(session.phase, .downloading)
        var started = progress.makeAsyncIterator()
        _ = await started.next()
        session.mtp = "on"
        session.autoStart = false
        session.next()
        XCTAssertEqual(session.step, .connection)
        session.portText = "65536"
        session.next()
        XCTAssertEqual(session.step, .connection)
        session.portText = "18090"
        session.next()
        XCTAssertTrue(session.portInUse)
        XCTAssertEqual(session.step, .connection)
        session.portText = "18091"
        XCTAssertFalse(session.portInUse)
        session.next()
        XCTAssertEqual(session.step, .review)
        XCTAssertEqual(session.phase, .downloading)
        XCTAssertEqual(session.apiURL?.absoluteString, "http://127.0.0.1:18091/v1")
        session.finish()
        XCTAssertTrue(session.finishing)
        session.back()
        XCTAssertEqual(session.step, .review)
        session.editWhileWaiting()
        session.back()
        XCTAssertEqual(session.step, .connection)
        XCTAssertEqual(session.phase, .downloading)
        XCTAssertEqual(session.mtp, "on")
        XCTAssertFalse(session.autoStart)
        session.cancel()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .language)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.mtp, "off")
        XCTAssertTrue(session.autoStart)
        XCTAssertEqual(session.port, ProductIdentity.effectiveDefaultPort)
    }

    @MainActor
    func testRetryPreservesCurrentStepAndChoices() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let attempts = AttemptCounter()
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { _ in false }) { _, _, _ in
            if await attempts.next() == 1 { throw ModelDownload.Failure.network }
        }
        session.next()
        session.next()
        session.mtp = "on"
        session.autoStart = false
        session.next()
        session.portText = "18092"
        session.next()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .review)
        XCTAssertTrue(session.downloadFailed)
        XCTAssertFalse(session.canFinish)
        session.startDownload()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .review)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(session.downloadFailed)
        XCTAssertTrue(session.canFinish)
        XCTAssertEqual(session.port, 18092)
        XCTAssertEqual(session.mtp, "on")
        XCTAssertFalse(session.autoStart)
    }

    @MainActor
    func testQueuedFinishRechecksPortAfterDownload() async throws {
        let (resume, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var nowOccupied = false
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { _ in nowOccupied }) { _, _, _ in
            for await _ in resume { break }
        }
        session.next()
        session.next()
        session.next()
        session.next()
        XCTAssertEqual(session.step, .review)
        session.finish()
        XCTAssertTrue(session.finishing)
        nowOccupied = true
        gate.yield()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .connection)
        XCTAssertTrue(session.portInUse)
        XCTAssertFalse(session.finishing)
        XCTAssertFalse(session.downloadFailed)
    }

    @MainActor
    func testWizardDraftIsPersistedWithActualPortAndLaunchPreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("別のモデルフォルダ")
        let session = SetupSession(configured: false, defaultRoot: target, portOverride: nil)
        session.autoStart = false
        session.mtp = "on"
        session.portText = " 18213 "
        var draft = try session.draftConfig(for: Self.profile, modelsRoot: target)
        draft.basePath = root.path
        XCTAssertNil(try AppConfig.readSettings(basePath: root.path).port)
        try draft.save()
        let saved = try AppConfig.readSettings(basePath: root.path)
        XCTAssertEqual(saved.port, 18213)
        XCTAssertEqual(saved.autoStartOnLaunch, false)
        XCTAssertEqual(saved.mtpByVariant?[Self.profile.variant], "on")
        XCTAssertEqual(saved.modelDirs, [target.path])
        XCTAssertNil(saved.apiKey)
    }

    private actor AttemptCounter {
        var value = 0
        func next() -> Int { value += 1; return value }
    }

    @MainActor
    func testEmptyFolderIsDownloadTargetAndCancelResetsDraft() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let stored = AppLanguage.stored
        let session = SetupSession(configured: false)
        XCTAssertTrue(session.selectingLanguage)
        session.language = .japanese
        session.continueFromLanguage()
        XCTAssertFalse(session.selectingLanguage)
        session.selectVariant("oq2_5e")
        session.selectFolder(parent)
        XCTAssertNil(session.source)
        XCTAssertEqual(session.downloadRoot.path, parent.resolvingSymlinksInPath().appendingPathComponent("sumire-models").path)
        session.mtp = "on"
        session.cancel()
        XCTAssertTrue(session.selectingLanguage)
        XCTAssertEqual(session.language, .preferred)
        XCTAssertEqual(session.variant, LocalModelImport.variant)
        XCTAssertEqual(session.mtp, "off")
        XCTAssertEqual(session.downloadRoot, SumirePaths.modelsDir)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(AppLanguage.stored, stored)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), [])
    }
}
