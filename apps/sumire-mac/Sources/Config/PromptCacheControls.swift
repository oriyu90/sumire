import SwiftUI

/// Used by first-run setup and by the standalone Generation settings.
struct PromptCacheControls: View {
    @Binding var cache: SetupTuning.Cache
    let mtpOn: Bool
    let strings: Bundle

    /// Recommended starting values for the cache fields, mirrored from the
    /// SetupTuning.Cache defaults so captions and the setup reset button
    /// can never disagree.
    private var suggestions: SetupTuning.Cache { SetupTuning.Cache() }

    var body: some View {
        if mtpOn {
            hint("mtp_cache", "Hot and SSD prompt caches are available with MTP off. They are not used in MTP mode.")
        } else {
            Toggle(text("hot", "Use Hot cache (RAM)"), isOn: $cache.hot_cache_enabled)
            if cache.hot_cache_enabled {
                number("hot_size", "Hot cache limit (MiB)", $cache.hot_cache_mib, SetupTuning.Cache.hotCapacity,
                       unit: text("unit.mib", "MiB"), suggestion: suggestions.hot_cache_mib,
                       chooseKey: "hint.hot_size", chooseFallback: "Larger values reuse more prompt state.")
                number("hot_entries", "Hot cache entry limit", $cache.max_hot_entries, SetupTuning.Cache.hotEntries,
                       unit: text("unit.entries", "entries"), suggestion: suggestions.max_hot_entries,
                       chooseKey: "hint.hot_entries", chooseFallback: "Limits how many entries the cache keeps.")
            }
            Toggle(text("ssd", "Use SSD cache"), isOn: $cache.ssd_cache_enabled)
            if cache.ssd_cache_enabled {
                number("ssd_size", "SSD cache limit (GiB)", $cache.ssd_cache_gib, SetupTuning.Cache.ssdCapacity,
                       unit: text("unit.gib", "GiB"), suggestion: suggestions.ssd_cache_gib,
                       chooseKey: "hint.ssd_size", chooseFallback: "Disk space reserved for the cache.")
                number("ssd_entries", "SSD cache entry limit", $cache.max_ssd_entries, SetupTuning.Cache.ssdEntries,
                       unit: text("unit.entries", "entries"), suggestion: suggestions.max_ssd_entries)
                hint("ssd_entries_detail", "0 limits the SSD cache by capacity only. Both SSD limits are shared across models.")
                hint("ssd_detail", "SSD cache can retain data derived from prompts on this Mac. Disabling it stops use but does not erase existing files.")
            }
            if cache.hot_cache_enabled || cache.ssd_cache_enabled {
                hint("cache_eviction", "When a cache reaches its limit, entries used least recently are evicted first.")
            }
            if !cache.isValid {
                Label(text("cache_invalid", "Enter cache limits within the indicated ranges."), systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
            }
        }
    }

    private func number(_ key: String, _ fallback: String, _ value: Binding<Int>, _ range: ClosedRange<Int>,
                        unit: String? = nil, suggestion: Int? = nil,
                        chooseKey: String = "", chooseFallback: String = "") -> some View {
        let title = text(key, fallback)
        let bounds = "\(range.lowerBound)–\(range.upperBound)"
        // Unit, allowed range, recommended starting value, and a short
        // how-to-choose hint stay on screen under the field instead of
        // hiding behind a help tooltip.
        let choose: String? = chooseKey.isEmpty ? nil : text(chooseKey, chooseFallback)
        let caption = suggestion.map { suggestionText in
            tuningFieldCaption(strings, unit: unit,
                               rangeText: "\(range.lowerBound.formatted())–\(range.upperBound.formatted())",
                               suggestionText: suggestionText.formatted(), choose: choose)
        }
        return VStack(alignment: .leading, spacing: 4) {
            LabeledContent(title) {
                TextField(title, value: value, format: .number.grouping(.never), prompt: Text(bounds))
                    .labelsHidden()
                    .textFieldStyle(.roundedBorder)
                    .monospacedDigit()
                    .frame(width: 104)
                    .help(bounds)
            }
            if let caption {
                Text(caption)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func hint(_ key: String, _ fallback: String) -> some View {
        Text(text(key, fallback)).font(.callout).foregroundStyle(.secondary)
    }

    private func text(_ key: String, _ fallback: String) -> String {
        strings.localizedString(forKey: "setup.tuning.\(key)", value: fallback, table: nil)
    }
}
