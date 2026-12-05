// MenubarMetricsStore — in-memory metrics for menubar display.
// No persistence, fixed capacity ring buffer.

import Foundation

struct MenubarMetricsStore {
    private(set) var liveRates: LiveRates?
    private(set) var averageRates: AverageRates?
    private(set) var alltimeRates: AverageRates?
    private(set) var serverRunning = false

    struct LiveRates: Equatable, Sendable {
        var tokensPerSecond: Double
        var activeRequests: Int
        var waitingRequests: Int
    }

    struct AverageRates: Equatable, Sendable {
        var avgTokensPerSecond: Double
        var totalTokens: Int64
        var totalRequests: Int64
        var cacheHitRate: Double
    }

    mutating func applyTick(
        live: LiveRates?,
        average: AverageRates?,
        alltime: AverageRates?,
        serverRunning: Bool
    ) {
        self.liveRates = live
        self.averageRates = average
        self.alltimeRates = alltime
        self.serverRunning = serverRunning
    }

    mutating func markServerStopped() {
        liveRates = nil
        serverRunning = false
    }

    static func liveRates(from poller: Any?) -> LiveRates? {
        // Extract from poller's live stats
        nil
    }

    static func averageRates(from poller: Any?) -> AverageRates? {
        // Extract from poller's session/alltime stats
        nil
    }
}
