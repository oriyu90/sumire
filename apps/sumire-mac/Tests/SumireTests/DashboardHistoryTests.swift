import Foundation
import XCTest
@testable import sumire

final class DashboardHistoryTests: XCTestCase {
    func testAggregatesWeightedRatesRatherThanMeansOfRates() throws {
        let now = ContinuousClock.now
        var history = DashboardHistory(startingAt: now)
        history.record(.init(inputTokens: 100, cachedTokens: 40, decodeTokens: 20, prefillSeconds: 2, decodeSeconds: 1), at: now)
        history.record(.init(inputTokens: 300, cachedTokens: 0, decodeTokens: 30, prefillSeconds: 3, decodeSeconds: 3), at: now.advanced(by: .seconds(60)))
        let result = history.summary(at: now.advanced(by: .seconds(60)))
        XCTAssertEqual(result.requests, 2)
        XCTAssertEqual(result.cachedShare, 0.1)
        XCTAssertEqual(result.prefillRate, 72)
        XCTAssertEqual(result.decodeRate, 12.5)
    }

    func testDropsExpiredMinutesAndIgnoresInvalidSamples() {
        let valid = DashboardHistory.Sample(inputTokens: 1, cachedTokens: 0, decodeTokens: 0, prefillSeconds: 0, decodeSeconds: 0)
        let invalid = DashboardHistory.Sample(inputTokens: 1, cachedTokens: 2, decodeTokens: 0, prefillSeconds: 1, decodeSeconds: 0)
        let time = ContinuousClock.now
        var history = DashboardHistory(startingAt: time)
        history.record(valid, at: time)
        history.record(invalid, at: time)
        XCTAssertEqual(history.summary(at: time.advanced(by: .seconds(86_399))).requests, 1)
        XCTAssertNil(history.summary(at: time).decodeRate)
        XCTAssertNil(history.summary(at: time).prefillRate)
        let nextDay = time.advanced(by: .seconds(86_400))
        let expired = history.summary(at: nextDay)
        XCTAssertEqual(expired.requests, 0)
        XCTAssertNil(expired.cachedShare)
        history.record(valid, at: nextDay)
        XCTAssertEqual(history.summary(at: nextDay).requests, 1)
        XCTAssertEqual(history.summary(at: nextDay.advanced(by: .seconds(86_400))).requests, 0)
    }
}
