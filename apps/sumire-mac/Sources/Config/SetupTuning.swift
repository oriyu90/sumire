import Foundation

/// Non-secret worker overrides edited together in the setup wizard. JSON keys
/// intentionally match the worker's config schema; configuration is validated
/// again by the worker before it can open its inference listener.
struct SetupTuning: Codable, Equatable, Sendable {
    struct Generation: Codable, Equatable, Sendable {
        var max_tokens = 4096
        var temperature = 0.7
        var top_p = 0.95
        var top_k = 50
        var repetition_penalty = 1.1
    }

    struct Context: Codable, Equatable, Sendable {
        var max_total_tokens = 32768
        var prefill_step_size = 2048
    }

    struct Cache: Codable, Equatable, Sendable {
        var hot_cache_enabled = false
        var hot_cache_mib = 256
        var ssd_cache_enabled = false
        var ssd_cache_gib = 10
        var ngram_in_ram = false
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
        (1...32768).contains(generation.max_tokens)
            && (0...2).contains(generation.temperature)
            && (0...1).contains(generation.top_p)
            && (0...100).contains(generation.top_k)
            && (0...2).contains(generation.repetition_penalty)
            && (2048...131072).contains(context.max_total_tokens)
            && context.max_total_tokens > generation.max_tokens
            && (128...4096).contains(context.prefill_step_size)
            && (64...4096).contains(cache.hot_cache_mib)
            && (1...256).contains(cache.ssd_cache_gib)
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

    static func decode(_ json: Any?) -> Self? {
        guard let object = json as? [String: Any],
              let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}
