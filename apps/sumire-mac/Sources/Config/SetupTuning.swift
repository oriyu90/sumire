import Foundation

/// Non-secret worker overrides edited together in the setup wizard. JSON keys
/// intentionally match the worker's config schema; configuration is validated
/// again by the worker before it can open its inference listener.
struct SetupTuning: Codable, Equatable, Sendable {
    static let limitsVersion = 2

    struct Generation: Codable, Equatable, Sendable {
        static let outputRange = 1...(Context.modelMaximum - 1)
        // A non-empty prompt consumes at least one position. Default to the
        // remaining context, not a separate app-wide answer-length limit.
        static let recommendedOutput = outputRange.upperBound

        var max_tokens = Self.recommendedOutput
        var temperature = 0.7
        var top_p = 0.95
        var top_k = 50
        var repetition_penalty = 1.1
    }

    struct Context: Codable, Equatable, Sendable {
        static let minimum = 262_144
        static let recommended = minimum
        static let extended = 524_288
        // Both pinned Qwen4-35B-A3B checkpoints declare this text window.
        static let modelMaximum = 1_048_576

        var max_total_tokens = Self.recommended
        var prefill_step_size = 2048

        var isValid: Bool {
            (Self.minimum...Self.modelMaximum).contains(max_total_tokens)
                && (128...4096).contains(prefill_step_size)
        }
    }

    struct Cache: Codable, Equatable, Sendable {
        var hot_cache_enabled = false
        var hot_cache_mib = 256
        var ssd_cache_enabled = false
        var ssd_cache_gib = 10
        var ngram_in_ram = false
        var max_hot_entries = 256
        var max_ssd_entries = 0

        static let hotCapacity = 64...4096
        static let hotEntries = 1...4096
        static let ssdCapacity = 1...256
        static let ssdEntries = 0...65536

        var isValid: Bool {
            Self.hotCapacity.contains(hot_cache_mib) && Self.hotEntries.contains(max_hot_entries)
                && Self.ssdCapacity.contains(ssd_cache_gib) && Self.ssdEntries.contains(max_ssd_entries)
        }

        init() {}

        init(from decoder: Decoder) throws {
            let values = try decoder.container(keyedBy: CodingKeys.self)
            hot_cache_enabled = try values.decode(Bool.self, forKey: .hot_cache_enabled)
            hot_cache_mib = try values.decode(Int.self, forKey: .hot_cache_mib)
            ssd_cache_enabled = try values.decode(Bool.self, forKey: .ssd_cache_enabled)
            ssd_cache_gib = try values.decode(Int.self, forKey: .ssd_cache_gib)
            ngram_in_ram = try values.decode(Bool.self, forKey: .ngram_in_ram)
            // alpha.6 setup overlays did not include entry caps.
            max_hot_entries = try values.decodeIfPresent(Int.self, forKey: .max_hot_entries) ?? 256
            max_ssd_entries = try values.decodeIfPresent(Int.self, forKey: .max_ssd_entries) ?? 0
        }
    }

    struct Admission: Codable, Equatable, Sendable {
        var max_active_requests = 1
        var max_waiting_requests = 8
        var max_waiting_payload_bytes = 134_217_728
        var max_waiting_input_tokens = 131_072
        var queue_timeout_seconds = 300
    }

    var generation = Generation()
    var context = Context()
    var cache = Cache()
    var admission = Admission()

    static func supportsNgramRAM(_ bytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Bool {
        bytes >= 96 * (1 << 30)
    }

    var isValid: Bool {
        Generation.outputRange.contains(generation.max_tokens)
            && (0...2).contains(generation.temperature)
            && (0...1).contains(generation.top_p)
            && (0...100).contains(generation.top_k)
            && (0...2).contains(generation.repetition_penalty)
            && context.isValid
            && cache.isValid
            && (1...4).contains(admission.max_active_requests)
            && (0...64).contains(admission.max_waiting_requests)
            && (1 << 20...1 << 30).contains(admission.max_waiting_payload_bytes)
            && (1024...1048576).contains(admission.max_waiting_input_tokens)
            && (10...3600).contains(admission.queue_timeout_seconds)
    }

    func sanitizedForHardware(_ bytes: UInt64 = ProcessInfo.processInfo.physicalMemory) -> Self {
        var copy = self
        if !Self.supportsNgramRAM(bytes) { copy.cache.ngram_in_ram = false }
        return copy
    }

    func encoded() throws -> Data { try JSONEncoder().encode(self) }

    static func decode(_ json: Any?, migrateLegacyLimits: Bool = false) -> Self? {
        guard let object = json as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object),
              var tuning = try? JSONDecoder().decode(Self.self, from: data) else { return nil }
        if migrateLegacyLimits {
            if [4_096, 131_072].contains(tuning.generation.max_tokens) {
                tuning.generation.max_tokens = Generation.recommendedOutput
            }
            if (2_048..<Context.minimum).contains(tuning.context.max_total_tokens) {
                tuning.context.max_total_tokens = Context.minimum
            }
        }
        return tuning
    }
}
