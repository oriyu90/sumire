import SwiftUI

/// Shared lookup for first-run setup strings. Every page localizes through the
/// session language so the wizard, its pages, and the review always match.
func tuningCopy(_ strings: Bundle, _ key: String, _ fallback: String) -> String {
    strings.localizedString(forKey: key, value: fallback, table: nil)
}

func setupMTPTitle(_ strings: Bundle) -> String {
    tuningCopy(strings, "settings.generation.mtp", "MTP (Multi-Token Prediction)")
}

func setupMTPModeLabel(_ strings: Bundle, _ mtp: String) -> String {
    mtp == "on"
        ? tuningCopy(strings, "settings.generation.mtp_on", "ON — use model MTP head")
        : tuningCopy(strings, "settings.generation.mtp_off", "OFF — standard generation")
}

/// Frame shared by the tuning pages: one topic, a short description of what to
/// configure, the page's own problems in red, and a way back to the defaults.
/// The alpha.8 setup uses pages instead of disclosure groups — nothing folds.
struct TuningPage<Content: View>: View {
    let session: SetupSession
    let detailKey: String
    let detailFallback: String
    let problems: [String]
    @ViewBuilder let content: Content

    init(session: SetupSession, detailKey: String, detailFallback: String,
         problems: [String], @ViewBuilder content: () -> Content) {
        self.session = session
        self.detailKey = detailKey
        self.detailFallback = detailFallback
        self.problems = problems
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(tuningCopy(session.strings, detailKey, detailFallback))
                .foregroundStyle(.secondary)
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Button(tuningCopy(session.strings, "setup.tuning.defaults", "Reset Detailed Settings")) {
                session.resetTuning()
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Integer field that keeps typed text until it parses. Parseable values commit
/// immediately — an out-of-range value surfaces as a page problem instead of a
/// silent revert — and leaving the field with unparseable or empty text
/// restores the previous value visibly. Enter commits as well.
struct TuningIntegerField: View {
    let title: String
    let range: ClosedRange<Int>
    @Binding var value: Int
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $draft)
                .focused($editing)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 120)
                .help("\(range.lowerBound)–\(range.upperBound)")
                .onSubmit { draft = String(value) }
                .onChange(of: draft) { _, text in
                    if let parsed = Int(text.trimmingCharacters(in: .whitespaces)) { value = parsed }
                }
                .onChange(of: editing) { _, active in if !active { draft = String(value) } }
                .onChange(of: value) { _, newValue in if !editing { draft = String(newValue) } }
                .onAppear { draft = String(value) }
        }
    }
}

/// Decimal counterpart of TuningIntegerField. Both dot and comma parse.
struct TuningDecimalField: View {
    let title: String
    let range: ClosedRange<Double>
    @Binding var value: Double
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        LabeledContent(title) {
            TextField(title, text: $draft)
                .focused($editing)
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 120)
                .help("\(range.lowerBound)–\(range.upperBound)")
                .onSubmit { draft = formatted(value) }
                .onChange(of: draft) { _, text in
                    if let parsed = Double(text.trimmingCharacters(in: .whitespaces)
                        .replacingOccurrences(of: ",", with: ".")) { value = parsed }
                }
                .onChange(of: editing) { _, active in if !active { draft = formatted(value) } }
                .onChange(of: value) { _, newValue in if !editing { draft = formatted(newValue) } }
                .onAppear { draft = formatted(value) }
        }
    }

    private func formatted(_ number: Double) -> String {
        String(number)
    }
}

/// Generation page: MTP mode plus the default sampling values.
struct GenerationTuningPage: View {
    @Bindable var session: SetupSession

    private var problems: [String] {
        var list: [String] = []
        if !session.validSampling {
            list.append(tuningCopy(session.strings, "setup.tuning.range_invalid", "Enter values within the indicated ranges."))
        }
        if !session.canProbeMTP {
            list.append(tuningCopy(session.strings, "setup.tuning.mtp_output_min",
                "Set the output token limit to at least 8 to verify MTP, or turn MTP off."))
        }
        return list
    }

    var body: some View {
        TuningPage(session: session,
                   detailKey: "setup.wizard.generation_detail",
                   detailFallback: "Choose the generation mode and default sampling values. API requests can override sampling within these ranges.",
                   problems: problems) {
            VStack(alignment: .leading, spacing: 10) {
                Picker(setupMTPTitle(session.strings), selection: $session.mtp) {
                    Text(setupMTPModeLabel(session.strings, "off")).tag("off")
                    Text(setupMTPModeLabel(session.strings, "on")).tag("on")
                }
                Text(tuningCopy(session.strings, "settings.generation.mtp_alpha_hint",
                    "OFF is recommended. ON is opt-in and uses the selected checkpoint's embedded draft head."))
                    .foregroundStyle(.secondary)
                TuningDecimalField(title: tuningCopy(session.strings, "setup.tuning.temperature", "Temperature"),
                                   range: 0...2, value: $session.tuning.generation.temperature)
                TuningDecimalField(title: tuningCopy(session.strings, "setup.tuning.top_p", "Top P"),
                                   range: 0...1, value: $session.tuning.generation.top_p)
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.top_k", "Top K"),
                                   range: 0...100, value: $session.tuning.generation.top_k)
                TuningDecimalField(title: tuningCopy(session.strings, "setup.tuning.repetition", "Repetition penalty"),
                                   range: 0...2, value: $session.tuning.generation.repetition_penalty)
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.output", "Output token limit"),
                                   range: 1...32768, value: $session.tuning.generation.max_tokens)
                Text(tuningCopy(session.strings, "setup.tuning.sampling_detail",
                    "Temperature 0 selects the most likely token. Top P 0 or 1, Top K 0, and repetition penalty 0 or 1 disable the respective filter. API requests can override sampling within these ranges."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Memory page: N-gram residency and the Hot/SSD prompt caches.
struct MemoryTuningPage: View {
    @Bindable var session: SetupSession

    private var problems: [String] {
        // PromptCacheControls reports invalid cache values itself while the
        // controls are visible. With MTP on they are hidden, so report here.
        session.mtp == "on" && !session.validMemory
            ? [tuningCopy(session.strings, "setup.tuning.cache_invalid", "Enter cache limits within the indicated ranges.")]
            : []
    }

    var body: some View {
        TuningPage(session: session,
                   detailKey: "setup.wizard.memory_detail",
                   detailFallback: "Control the RAM and disk caches that reuse prompt state across requests.",
                   problems: problems) {
            VStack(alignment: .leading, spacing: 10) {
                Toggle(tuningCopy(session.strings, "setup.tuning.ngram", "Keep Qwen4 N-gram in RAM"),
                       isOn: $session.tuning.cache.ngram_in_ram)
                    .disabled(!session.supportsNgramRAM)
                Text(tuningCopy(session.strings, "setup.tuning.ngram_detail",
                    "Requires at least 96 GB of unified memory. When off, the model maps its N-gram table from storage."))
                    .font(.callout).foregroundStyle(.secondary)
                PromptCacheControls(cache: $session.tuning.cache, mtpOn: session.mtp == "on", strings: session.strings)
            }
        }
    }
}

/// Context page: prefill chunk and the total-context slot, with the 256K and
/// model-maximum presets. The field keeps its draft in the session so an
/// unparseable or empty entry blocks the page instead of passing silently.
struct ContextTuningPage: View {
    @Bindable var session: SetupSession

    private var contextRange: ClosedRange<Int> { SetupTuning.Context.minimum...SetupTuning.Context.modelMaximum }

    private var contextTitle: String {
        tuningCopy(session.strings, "setup.tuning.context", "Total context (tokens)")
    }

    private var problems: [String] {
        var list: [String] = []
        let context = session.tuning.context
        if !session.contextDraftValid || !contextRange.contains(context.max_total_tokens) {
            list.append(tuningCopy(session.strings, "setup.tuning.context_range", "Enter a total context within the allowed range."))
        }
        if contextRange.contains(context.max_total_tokens), context.max_total_tokens <= session.tuning.generation.max_tokens {
            list.append(tuningCopy(session.strings, "setup.tuning.context_output",
                "The output token limit must be smaller than the total context."))
        }
        if !(128...4096).contains(context.prefill_step_size) {
            list.append(tuningCopy(session.strings, "setup.tuning.range_invalid", "Enter values within the indicated ranges."))
        }
        return list
    }

    var body: some View {
        TuningPage(session: session,
                   detailKey: "setup.tuning.prefill_detail",
                   detailFallback: "Smaller chunks reduce peak memory. Total context includes the prompt and requested output and must exceed the output limit.",
                   problems: problems) {
            VStack(alignment: .leading, spacing: 10) {
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.chunk", "Prefill chunk (tokens)"),
                                   range: 128...4096, value: $session.tuning.context.prefill_step_size)
                LabeledContent(contextTitle) {
                    TextField(contextTitle, text: $session.contextInput)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 120)
                        .help("\(contextRange.lowerBound)–\(contextRange.upperBound)")
                }
                HStack(spacing: 8) {
                    Button("256K (262,144)") { session.useContextPreset(SetupTuning.Context.recommended) }
                    Button("1M (1,048,576)") { session.useContextPreset(SetupTuning.Context.modelMaximum) }
                }
                Text(tuningCopy(session.strings, "setup.tuning.context_note",
                    "Total context covers the prompt and the generated output together. Larger contexts and more concurrent requests use more memory and can be slower."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

/// Queue page: concurrent generations and the waiting queue budgets.
struct QueueTuningPage: View {
    @Bindable var session: SetupSession

    var body: some View {
        TuningPage(session: session,
                   detailKey: "setup.tuning.queue_detail",
                   detailFallback: "Zero waiting requests means reject when busy. Other requests wait in arrival order until space is available or the timeout expires. By default, long text may not be able to wait while generation runs and is retried later.",
                   problems: session.validQueue ? [] : [tuningCopy(session.strings, "setup.tuning.range_invalid", "Enter values within the indicated ranges.")]) {
            VStack(alignment: .leading, spacing: 10) {
                if session.mtp == "on" {
                    Text(tuningCopy(session.strings, "setup.tuning.mtp_concurrency",
                        "MTP processes one generation at a time. Queue options still apply."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.active", "Concurrent generations"),
                                       range: 1...4, value: $session.tuning.admission.max_active_requests)
                    Text(tuningCopy(session.strings, "setup.tuning.concurrency_detail",
                        "Requests share a model and take turns on the GPU. More concurrent requests use more memory."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.waiting", "Requests allowed to wait"),
                                   range: 0...64, value: $session.tuning.admission.max_waiting_requests)
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.wait_seconds", "Maximum queue wait (seconds)"),
                                   range: 10...3600, value: $session.tuning.admission.queue_timeout_seconds)
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.wait_tokens", "Queue input budget (estimated tokens)"),
                                   range: 1024...1048576, value: $session.tuning.admission.max_waiting_input_tokens)
                TuningIntegerField(title: tuningCopy(session.strings, "setup.tuning.wait_bytes", "Queue body budget (bytes)"),
                                   range: 1048576...1073741824, value: $session.tuning.admission.max_waiting_payload_bytes)
            }
        }
    }
}
