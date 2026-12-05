// MenubarStatsPoller — polls /api/status and /admin/api/stats for menubar metrics.

import Foundation

final class MenubarStatsPoller {
    static let didUpdateNotification = Notification.Name("SumireMenubarStatsPollerDidUpdate")

    let baseURL: URL
    let apiKey: String?

    private var task: Task<Void, Never>?
    private var timer: Timer?
    private(set) var lastTickWasSuccess = false
    private(set) var lastStatusSuccessAt: Date?
    private(set) var hasAPIKey = false

    var sessionStats: SessionStats?
    var liveStats: LiveStats?
    var alltimeStats: AlltimeStats?

    private var enabledMetrics: Set<String> = []

    struct SessionStats: Sendable {
        var totalPromptTokens: Int64 = 0
        var totalCachedTokens: Int64 = 0
        var cacheEfficiency: Double = 0
        var avgPrefillTps: Double = 0
        var avgGenerationTps: Double = 0
    }

    struct LiveStats: Sendable {
        var liveActivity: LiveActivity?
        struct LiveActivity: Sendable {
            var menuBarTitle: String = ""
            var detail: String = ""
        }
    }

    struct AlltimeStats: Sendable {
        var totalPromptTokens: Int64 = 0
        var totalCachedTokens: Int64 = 0
        var cacheEfficiency: Double = 0
        var totalRequests: Int64 = 0
    }

    init(baseURL: URL, apiKey: String?) {
        self.baseURL = baseURL
        self.apiKey = apiKey
        self.hasAPIKey = apiKey != nil && !apiKey!.isEmpty
    }

    func setEnabledMetrics(_ metrics: Any) {
        // Parse and store enabled metrics
    }

    func start() {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            Task { await self?.tick() }
        }
        timer?.fire() // Immediate first tick
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        task?.cancel()
        task = nil
    }

    private func tick() async {
        do {
            try await pollStatus()
            try await pollAlltimeStats()
            lastTickWasSuccess = true
            lastStatusSuccessAt = Date()
        } catch {
            lastTickWasSuccess = false
        }
        NotificationCenter.default.post(name: Self.didUpdateNotification, object: self)
    }

    private func pollStatus() async throws {
        let url = baseURL.appendingPathComponent("/api/status")
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        if let key = apiKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            // Parse live stats
            if let live = json["live"] as? [String: Any] {
                var ls = LiveStats()
                if let activity = live["activity"] as? [String: Any] {
                    ls.liveActivity = LiveStats.LiveActivity(
                        menuBarTitle: activity["title"] as? String ?? "",
                        detail: activity["detail"] as? String ?? ""
                    )
                }
                liveStats = ls
            }

            // Parse session stats
            if let session = json["session"] as? [String: Any] {
                sessionStats = SessionStats(
                    totalPromptTokens: (session["total_prompt_tokens"] as? Int64) ?? 0,
                    totalCachedTokens: (session["total_cached_tokens"] as? Int64) ?? 0,
                    cacheEfficiency: (session["cache_efficiency"] as? Double) ?? 0,
                    avgPrefillTps: (session["avg_prefill_tps"] as? Double) ?? 0,
                    avgGenerationTps: (session["avg_generation_tps"] as? Double) ?? 0
                )
            }
        }
    }

    private func pollAlltimeStats() async throws {
        guard hasAPIKey else { return }
        let url = baseURL.appendingPathComponent("/admin/api/stats")
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        if let key = apiKey { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else { return }

        if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            alltimeStats = AlltimeStats(
                totalPromptTokens: (json["total_prompt_tokens"] as? Int64) ?? 0,
                totalCachedTokens: (json["total_cached_tokens"] as? Int64) ?? 0,
                cacheEfficiency: (json["cache_efficiency"] as? Double) ?? 0,
                totalRequests: (json["total_requests"] as? Int64) ?? 0
            )
        }
    }
}
