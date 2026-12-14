import Foundation

struct DashboardHistory {
    struct Sample: Decodable {
        let inputTokens: Int
        let cachedTokens: Int
        let decodeTokens: Int
        let prefillSeconds: Double
        let decodeSeconds: Double

        enum CodingKeys: String, CodingKey {
            case inputTokens = "input_tokens"
            case cachedTokens = "cached_tokens"
            case decodeTokens = "decode_tokens"
            case prefillSeconds = "prefill_seconds"
            case decodeSeconds = "decode_seconds"
        }

        var isValid: Bool {
            (1...1_048_576).contains(inputTokens) && (0...inputTokens).contains(cachedTokens)
                && (0...1_048_576).contains(decodeTokens)
                && prefillSeconds.isFinite && prefillSeconds >= 0
                && decodeSeconds.isFinite && decodeSeconds >= 0
        }
    }

    struct Summary: Equatable {
        fileprivate(set) var requests = 0
        private var inputTokens = 0
        private var cachedTokens = 0
        private var prefillTokens = 0
        private var decodeTokens = 0
        private var prefillSeconds: Double = 0
        private var decodeSeconds: Double = 0

        var prefillRate: Double? { prefillSeconds > 0 ? Double(prefillTokens) / prefillSeconds : nil }
        var decodeRate: Double? { decodeSeconds > 0 ? Double(decodeTokens) / decodeSeconds : nil }
        var cachedShare: Double? { inputTokens > 0 ? Double(cachedTokens) / Double(inputTokens) : nil }

        fileprivate mutating func record(_ sample: Sample) {
            requests += 1
            inputTokens += sample.inputTokens
            cachedTokens += sample.cachedTokens
            if sample.prefillSeconds > 0 {
                prefillTokens += sample.inputTokens - sample.cachedTokens
                prefillSeconds += sample.prefillSeconds
            }
            if sample.decodeTokens > 0, sample.decodeSeconds > 0 {
                decodeTokens += sample.decodeTokens
                decodeSeconds += sample.decodeSeconds
            }
        }

        fileprivate mutating func merge(_ other: Summary) {
            requests += other.requests
            inputTokens += other.inputTokens
            cachedTokens += other.cachedTokens
            prefillTokens += other.prefillTokens
            decodeTokens += other.decodeTokens
            prefillSeconds += other.prefillSeconds
            decodeSeconds += other.decodeSeconds
        }
    }

    private static let bucketCount = 24 * 60
    private let origin: ContinuousClock.Instant
    private var buckets: [Int: Summary] = [:]
    private var lastMinute: Int?

    init(startingAt origin: ContinuousClock.Instant = .now) {
        self.origin = origin
    }

    mutating func record(_ sample: Sample, at time: ContinuousClock.Instant = .now) {
        guard sample.isValid else { return }
        let minute = bucketIndex(at: time)
        if let lastMinute, minute - lastMinute >= Self.bucketCount {
            buckets.removeAll(keepingCapacity: true)
        } else if let lastMinute, minute != lastMinute {
            for stale in lastMinute - Self.bucketCount + 1...minute - Self.bucketCount {
                buckets.removeValue(forKey: stale)
            }
        }
        lastMinute = minute
        buckets[minute, default: Summary()].record(sample)
    }

    func summary(at time: ContinuousClock.Instant = .now) -> Summary {
        let minute = bucketIndex(at: time)
        let window = (minute - Self.bucketCount + 1)...minute
        return buckets.reduce(into: Summary()) { total, entry in
            if window.contains(entry.key) { total.merge(entry.value) }
        }
    }

    private func bucketIndex(at time: ContinuousClock.Instant) -> Int {
        Int(origin.duration(to: time).components.seconds / 60)
    }
}
