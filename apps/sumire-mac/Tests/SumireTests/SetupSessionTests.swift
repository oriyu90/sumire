import XCTest
@testable import sumire

final class SetupSessionTests: XCTestCase {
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
