import SwiftUI

/// Used by first-run setup and by the standalone Generation settings.
struct PromptCacheControls: View {
    @Binding var cache: SetupTuning.Cache
    let mtpOn: Bool
    let strings: Bundle

    var body: some View {
        if mtpOn {
            hint("mtp_cache", "Hot and SSD prompt caches are available with MTP off. They are not used in MTP mode.")
        } else {
            Toggle(text("hot", "Use Hot cache (RAM)"), isOn: $cache.hot_cache_enabled)
            if cache.hot_cache_enabled {
                number("hot_size", "Hot cache limit (MiB)", $cache.hot_cache_mib, SetupTuning.Cache.hotCapacity)
                number("hot_entries", "Hot cache entry limit", $cache.max_hot_entries, SetupTuning.Cache.hotEntries)
            }
            Toggle(text("ssd", "Use SSD cache"), isOn: $cache.ssd_cache_enabled)
            if cache.ssd_cache_enabled {
                number("ssd_size", "SSD cache limit (GiB)", $cache.ssd_cache_gib, SetupTuning.Cache.ssdCapacity)
                number("ssd_entries", "SSD cache entry limit", $cache.max_ssd_entries, SetupTuning.Cache.ssdEntries)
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

    private func number(_ key: String, _ fallback: String, _ value: Binding<Int>, _ range: ClosedRange<Int>) -> some View {
        let title = text(key, fallback)
        let bounds = "\(range.lowerBound)–\(range.upperBound)"
        return LabeledContent(title) {
            TextField(title, value: value, format: .number.grouping(.never), prompt: Text(bounds))
                .labelsHidden()
                .textFieldStyle(.roundedBorder)
                .monospacedDigit()
                .frame(width: 104)
                .help(bounds)
        }
    }

    private func hint(_ key: String, _ fallback: String) -> some View {
        Text(text(key, fallback)).font(.callout).foregroundStyle(.secondary)
    }

    private func text(_ key: String, _ fallback: String) -> String {
        strings.localizedString(forKey: "setup.tuning.\(key)", value: fallback, table: nil)
    }
}
