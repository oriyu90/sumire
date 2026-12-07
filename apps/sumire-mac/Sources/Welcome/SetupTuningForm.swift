import SwiftUI

struct SetupTuningForm: View {
    @Bindable var session: SetupSession
    @State private var generationExpanded = true

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            DisclosureGroup(text("setup.tuning.sampling", "Generated text defaults"), isExpanded: $generationExpanded) {
                VStack(alignment: .leading, spacing: 8) {
                    decimal("temperature", "Temperature", $session.tuning.generation.temperature, "0–2")
                    decimal("top_p", "Top P", $session.tuning.generation.top_p, "0–1")
                    number("top_k", "Top K", $session.tuning.generation.top_k, "0–100")
                    decimal("repetition", "Repetition penalty", $session.tuning.generation.repetition_penalty, "0–2")
                    number("output", "Output token limit", $session.tuning.generation.max_tokens, "1–32768")
                    hint("sampling_detail", "Temperature 0 selects the most likely token. Top P 0 or 1, Top K 0, and repetition penalty 0 or 1 disable the respective filter. API requests can override sampling within these ranges.")
                }.padding(.vertical, 8)
            }
            DisclosureGroup(text("setup.tuning.cache", "Memory and caches")) {
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(label("ngram", "Keep Qwen4 N-gram in RAM"), isOn: $session.tuning.cache.ngram_in_ram)
                        .disabled(!session.supportsNgramRAM)
                    hint("ngram_detail", "Requires at least 96 GB of unified memory. When off, the model maps its N-gram table from storage.")
                    if session.mtp == "on" {
                        hint("mtp_cache", "Hot and SSD prompt caches are available with MTP off. They are not used in MTP mode.")
                    } else {
                        Toggle(label("hot", "Use Hot cache (RAM)"), isOn: $session.tuning.cache.hot_cache_enabled)
                        if session.tuning.cache.hot_cache_enabled {
                            number("hot_size", "Hot cache limit (MiB)", $session.tuning.cache.hot_cache_mib, "64–4096")
                        }
                        Toggle(label("ssd", "Use SSD cache"), isOn: $session.tuning.cache.ssd_cache_enabled)
                        if session.tuning.cache.ssd_cache_enabled {
                            number("ssd_size", "SSD cache limit (GiB)", $session.tuning.cache.ssd_cache_gib, "1–256")
                            hint("ssd_detail", "SSD cache can retain data derived from prompts on this Mac. Disabling it stops use but does not erase existing files.")
                        }
                    }
                }.padding(.vertical, 8)
            }
            DisclosureGroup(text("setup.tuning.prefill", "Prefill and context")) {
                VStack(alignment: .leading, spacing: 8) {
                    number("chunk", "Prefill chunk (tokens)", $session.tuning.context.prefill_step_size, "128–4096")
                    number("context", "Total context (tokens)", $session.tuning.context.max_total_tokens, "2048–131072")
                    hint("prefill_detail", "Smaller chunks reduce peak memory. Total context includes the prompt and requested output and must exceed the output limit.")
                }.padding(.vertical, 8)
            }
            DisclosureGroup(text("setup.tuning.queue", "Concurrency and queue")) {
                VStack(alignment: .leading, spacing: 8) {
                    if session.mtp == "on" {
                        hint("mtp_concurrency", "MTP processes one generation at a time. Queue options still apply.")
                    } else {
                        number("active", "Concurrent generations", $session.tuning.admission.max_active_requests, "1–4")
                        hint("concurrency_detail", "Requests share a model and take turns on the GPU. More concurrent requests use more memory.")
                    }
                    number("waiting", "Requests allowed to wait", $session.tuning.admission.max_waiting_requests, "0–64")
                    number("wait_seconds", "Maximum queue wait (seconds)", $session.tuning.admission.queue_timeout_seconds, "10–3600")
                    number("wait_tokens", "Queue input budget (estimated tokens)", $session.tuning.admission.max_waiting_input_tokens, "1024–1048576")
                    number("wait_bytes", "Queue body budget (bytes)", $session.tuning.admission.max_waiting_payload_bytes, "1048576–1073741824")
                    hint("queue_detail", "Zero waiting requests means reject when busy. Other requests wait in arrival order until space is available or the timeout expires.")
                }.padding(.vertical, 8)
            }
            if !session.canProbeMTP {
                Label(label("mtp_output_min", "Set the output token limit to at least 8 to verify MTP, or turn MTP off."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            if !session.tuning.isValid {
                Label(label("invalid", "Check the ranges and leave room for the prompt in the context limit."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
            Button(label("defaults", "Reset Detailed Settings")) { session.tuning = SetupTuning() }
        }
    }

    private func text(_ key: String, _ fallback: String) -> String {
        session.strings.localizedString(forKey: key, value: fallback, table: nil)
    }

    private func label(_ suffix: String, _ fallback: String) -> String {
        text("setup.tuning.\(suffix)", fallback)
    }

    private func hint(_ suffix: String, _ fallback: String) -> some View {
        Text(label(suffix, fallback)).font(.callout).foregroundStyle(.secondary)
    }

    private func number(_ suffix: String, _ fallback: String, _ value: Binding<Int>, _ range: String) -> some View {
        LabeledContent(label(suffix, fallback)) {
            TextField(label(suffix, fallback), value: value, format: .number.grouping(.never), prompt: Text(range))
                .labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 120).help(range)
        }
    }

    private func decimal(_ suffix: String, _ fallback: String, _ value: Binding<Double>, _ range: String) -> some View {
        LabeledContent(label(suffix, fallback)) {
            TextField(label(suffix, fallback), value: value, format: .number.precision(.fractionLength(0...3)), prompt: Text(range))
                .labelsHidden().textFieldStyle(.roundedBorder).monospacedDigit().frame(width: 120).help(range)
        }
    }
}
