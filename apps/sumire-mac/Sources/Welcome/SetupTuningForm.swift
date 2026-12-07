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

/// Builds the always-visible caption under a numeric field: its unit, the
/// allowed range, the recommended starting value, and an optional hint on how
/// to choose. The parts are joined with "·" so a first-time user reads unit,
/// range, and suggestion on screen instead of behind a help tooltip.
func tuningFieldCaption(_ strings: Bundle, unit: String?, rangeText: String,
                        suggestionText: String, choose: String?) -> String {
    var parts: [String] = []
    if let unit, !unit.isEmpty { parts.append(unit) }
    parts.append(rangeText)
    parts.append("\(tuningCopy(strings, "setup.tuning.recommended", "Recommended")) \(suggestionText)")
    if let choose, !choose.isEmpty { parts.append(choose) }
    return parts.joined(separator: " · ")
}

/// Caption for an integer field: grouped range bounds and the recommended
/// initial value, plus an optional localized unit and how-to-choose hint.
func tuningIntFieldCaption(_ strings: Bundle, unitKey: String? = nil, unitFallback: String = "",
                           range: ClosedRange<Int>, suggestion: Int,
                           chooseKey: String, chooseFallback: String) -> String {
    tuningFieldCaption(strings, unit: unitKey.map { tuningCopy(strings, $0, unitFallback) },
                       rangeText: "\(range.lowerBound.formatted())–\(range.upperBound.formatted())",
                       suggestionText: suggestion.formatted(),
                       choose: tuningCopy(strings, chooseKey, chooseFallback))
}

/// Caption for a unitless decimal sampling field (temperature, top P, …).
func tuningDecimalFieldCaption(_ strings: Bundle, range: ClosedRange<Double>,
                               suggestion: Double, chooseKey: String, chooseFallback: String) -> String {
    tuningFieldCaption(strings, unit: nil,
                       rangeText: "\(range.lowerBound.formatted())–\(range.upperBound.formatted())",
                       suggestionText: suggestion.formatted(),
                       choose: tuningCopy(strings, chooseKey, chooseFallback))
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
            // First-run reassurance: every field already holds a recommended
            // value, so the page never blocks a novice user by itself.
            Label(tuningCopy(session.strings, "setup.tuning.beginner_note",
                "New setups start with recommended values. If you are unsure, leave the current values as they are."),
                  systemImage: "info.circle")
                .font(.callout)
                .foregroundStyle(.secondary)
            Divider()
            content
                .frame(maxWidth: .infinity, alignment: .leading)
            ForEach(problems, id: \.self) { problem in
                Label(problem, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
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
/// restores the previous value visibly. Enter commits as well. An optional
/// caption (unit, range, recommended value) stays readable under the field.
struct TuningIntegerField: View {
    let title: String
    let range: ClosedRange<Int>
    @Binding var value: Int
    /// One-line guidance rendered under the field so unit, range, and the
    /// recommended starting value are always on screen. Pages build it with
    /// tuningIntFieldCaption.
    var caption: String? = nil
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// Decimal counterpart of TuningIntegerField. Both dot and comma parse. An
/// optional caption (range, recommended value) stays readable underneath.
struct TuningDecimalField: View {
    let title: String
    let range: ClosedRange<Double>
    @Binding var value: Double
    /// One-line guidance rendered under the field. Pages build it with
    /// tuningDecimalFieldCaption.
    var caption: String? = nil
    @State private var draft = ""
    @FocusState private var editing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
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
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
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
        let strings = session.strings
        // Suggested starting values come from the same defaults SetupTuning()
        // installs, so captions can never drift from the reset button.
        let defaults = SetupTuning.Generation()
        return TuningPage(session: session,
                   detailKey: "setup.wizard.generation_detail",
                   detailFallback: "Choose the generation mode and default sampling values. API requests can override sampling within these ranges.",
                   problems: problems) {
            VStack(alignment: .leading, spacing: 12) {
                Picker(setupMTPTitle(strings), selection: $session.mtp) {
                    Text(setupMTPModeLabel(strings, "off")).tag("off")
                    Text(setupMTPModeLabel(strings, "on")).tag("on")
                }
                Text(tuningCopy(strings, "settings.generation.mtp_alpha_hint",
                    "OFF is recommended. ON is opt-in and uses the selected checkpoint's embedded draft head."))
                    .foregroundStyle(.secondary)
                TuningDecimalField(title: tuningCopy(strings, "setup.tuning.temperature", "Temperature"),
                                   range: 0...2, value: $session.tuning.generation.temperature,
                                   caption: tuningDecimalFieldCaption(strings, range: 0...2, suggestion: defaults.temperature,
                                       chooseKey: "setup.tuning.hint.temperature",
                                       chooseFallback: "Lower gives more predictable text; higher gives more varied text."))
                TuningDecimalField(title: tuningCopy(strings, "setup.tuning.top_p", "Top P"),
                                   range: 0...1, value: $session.tuning.generation.top_p,
                                   caption: tuningDecimalFieldCaption(strings, range: 0...1, suggestion: defaults.top_p,
                                       chooseKey: "setup.tuning.hint.top_p",
                                       chooseFallback: "Lower values consider fewer likely next words; 0 and 1 turn this filter off."))
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.top_k", "Top K"),
                                   range: 0...100, value: $session.tuning.generation.top_k,
                                   caption: tuningIntFieldCaption(strings, range: 0...100, suggestion: defaults.top_k,
                                       chooseKey: "setup.tuning.hint.top_k",
                                       chooseFallback: "How many of the most likely next options to consider. 0 means no limit."))
                TuningDecimalField(title: tuningCopy(strings, "setup.tuning.repetition", "Repetition penalty"),
                                   range: 0...2, value: $session.tuning.generation.repetition_penalty,
                                   caption: tuningDecimalFieldCaption(strings, range: 0...2, suggestion: defaults.repetition_penalty,
                                       chooseKey: "setup.tuning.hint.repetition",
                                       chooseFallback: "Above 1 discourages repetition. 0 and 1 leave it unchanged."))
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.output", "Output token limit"),
                                   range: SetupTuning.Generation.outputRange, value: $session.tuning.generation.max_tokens,
                                   caption: outputLimitCaption(strings))
                Button(tuningCopy(strings, "settings.output.recommended", "Use Remaining Context")) {
                    session.tuning.generation.max_tokens = SetupTuning.Generation.recommendedOutput
                }
                Text(tuningCopy(strings, "setup.tuning.sampling_detail",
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
            VStack(alignment: .leading, spacing: 12) {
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

/// Context page: prefill chunk and presets for the total-context limit.
/// The field keeps its draft in the session so an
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
        if !(128...4096).contains(context.prefill_step_size) {
            list.append(tuningCopy(session.strings, "setup.tuning.range_invalid", "Enter values within the indicated ranges."))
        }
        return list
    }

    var body: some View {
        let strings = session.strings
        return TuningPage(session: session,
                   detailKey: "setup.tuning.prefill_context_guide",
                   detailFallback: "The input and answer share this space. With the default answer setting, the answer can use the space left after the input.",
                   problems: problems) {
            VStack(alignment: .leading, spacing: 12) {
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.chunk", "Prefill chunk (tokens)"),
                                   range: 128...4096, value: $session.tuning.context.prefill_step_size,
                                   caption: tuningIntFieldCaption(strings, unitKey: "setup.tuning.unit.tokens", unitFallback: "tokens",
                                       range: 128...4096, suggestion: SetupTuning.Context().prefill_step_size,
                                       chooseKey: "setup.tuning.hint.chunk",
                                       chooseFallback: "Smaller chunks lower peak memory use."))
                LabeledContent(contextTitle) {
                    TextField(contextTitle, text: $session.contextInput)
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .monospacedDigit()
                        .frame(width: 120)
                        .help("\(contextRange.lowerBound)–\(contextRange.upperBound)")
                }
                // Unit, allowed range, and the recommended preset stay visible
                // under the field instead of behind its help tooltip.
                Text(tuningFieldCaption(strings,
                    unit: tuningCopy(strings, "setup.tuning.unit.tokens", "tokens"),
                    rangeText: "\(contextRange.lowerBound.formatted())–\(contextRange.upperBound.formatted())",
                    suggestionText: "\(SetupTuning.Context.recommended.formatted()) (256K)",
                    choose: nil))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ContextPresetButtons(apply: session.useContextPreset)
                Text(tuningCopy(strings, "setup.tuning.context_memory_saving",
                    "Start with 262,144. A larger window can increase memory use and processing time."))
                    .font(.callout).foregroundStyle(.secondary)
                Text(tuningCopy(strings, "setup.tuning.context_note",
                    "Total context covers the prompt and the generated output together. Larger contexts and more concurrent requests use more memory and can be slower."))
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
    }
}

func outputLimitCaption(_ strings: Bundle) -> String {
    let range = SetupTuning.Generation.outputRange
    return tuningFieldCaption(strings,
        unit: tuningCopy(strings, "setup.tuning.unit.tokens", "tokens"),
        rangeText: "\(range.lowerBound.formatted())–\(range.upperBound.formatted())",
        suggestionText: tuningCopy(strings, "settings.output.remaining", "remaining context"),
        choose: tuningCopy(strings, "setup.tuning.output_guide",
            "By default the answer can use the space left after the input. Enter a smaller number to cap answers sooner."))
}

/// Shared presets for setup and the Settings window. Long labels adapt
/// to the available width and retain the exact count for VoiceOver.
struct ContextPresetButtons: View {
    let apply: (Int) -> Void

    private var buttons: some View {
        Group {
            Button("262,144") { apply(SetupTuning.Context.recommended) }
            Button("524,288") { apply(SetupTuning.Context.extended) }
            Button("1M (1,048,576)") { apply(SetupTuning.Context.modelMaximum) }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 6) { buttons }
        }
    }
}

/// Queue page: concurrent generations and the waiting queue budgets.
struct QueueTuningPage: View {
    @Bindable var session: SetupSession

    var body: some View {
        let strings = session.strings
        // Suggested starting values mirror SetupTuning.Admission defaults.
        let defaults = SetupTuning.Admission()
        return TuningPage(session: session,
                   detailKey: "setup.tuning.queue_detail",
                   detailFallback: "Zero waiting requests means reject when busy. Other requests wait in arrival order until space is available or the timeout expires. By default, long text may not be able to wait while generation runs and is retried later.",
                   problems: session.validQueue ? [] : [tuningCopy(strings, "setup.tuning.range_invalid", "Enter values within the indicated ranges.")]) {
            VStack(alignment: .leading, spacing: 12) {
                if session.mtp == "on" {
                    Text(tuningCopy(strings, "setup.tuning.mtp_concurrency",
                        "MTP processes one generation at a time. Queue options still apply."))
                        .font(.callout).foregroundStyle(.secondary)
                } else {
                    TuningIntegerField(title: tuningCopy(strings, "setup.tuning.active", "Concurrent generations"),
                                       range: 1...4, value: $session.tuning.admission.max_active_requests,
                                       caption: tuningIntFieldCaption(strings, range: 1...4, suggestion: defaults.max_active_requests,
                                           chooseKey: "setup.tuning.hint.active",
                                           chooseFallback: "More concurrent requests use more memory."))
                    Text(tuningCopy(strings, "setup.tuning.concurrency_detail",
                        "Requests share a model and take turns on the GPU. More concurrent requests use more memory."))
                        .font(.callout).foregroundStyle(.secondary)
                }
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.waiting", "Requests allowed to wait"),
                                   range: 0...64, value: $session.tuning.admission.max_waiting_requests,
                                   caption: tuningIntFieldCaption(strings, range: 0...64, suggestion: defaults.max_waiting_requests,
                                       chooseKey: "setup.tuning.hint.waiting",
                                       chooseFallback: "At 0, new requests are rejected while the worker is busy."))
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.wait_seconds", "Maximum queue wait (seconds)"),
                                   range: 10...3600, value: $session.tuning.admission.queue_timeout_seconds,
                                   caption: tuningIntFieldCaption(strings, unitKey: "setup.tuning.unit.seconds", unitFallback: "seconds",
                                       range: 10...3600, suggestion: defaults.queue_timeout_seconds,
                                       chooseKey: "setup.tuning.hint.wait_seconds",
                                       chooseFallback: "A request waiting longer than this ends."))
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.wait_tokens", "Queue input budget (estimated tokens)"),
                                   range: 1024...1048576, value: $session.tuning.admission.max_waiting_input_tokens,
                                   caption: tuningIntFieldCaption(strings, unitKey: "setup.tuning.unit.tokens", unitFallback: "tokens",
                                       range: 1024...1048576, suggestion: defaults.max_waiting_input_tokens,
                                       chooseKey: "setup.tuning.hint.wait_tokens",
                                       chooseFallback: "Caps the combined estimated input of waiting requests."))
                TuningIntegerField(title: tuningCopy(strings, "setup.tuning.wait_bytes", "Queue body budget (bytes)"),
                                   range: 1048576...1073741824, value: $session.tuning.admission.max_waiting_payload_bytes,
                                   caption: tuningFieldCaption(strings,
                                       unit: tuningCopy(strings, "setup.tuning.unit.bytes", "bytes"),
                                       rangeText: "\((1048576).formatted())–\((1073741824).formatted())",
                                       suggestionText: "\(defaults.max_waiting_payload_bytes.formatted()) (128 MiB)",
                                       choose: tuningCopy(strings, "setup.tuning.hint.wait_bytes",
                                           "Caps the combined body size of waiting requests.")))
            }
        }
    }
}
