// SettingsView — main settings window with sidebar navigation.

import SwiftUI

struct SettingsView: View {
    @Environment(AppServices.self) private var services
    @State private var selectedSection: SettingsSection?

    var body: some View {
        NavigationSplitView {
            List(selection: $selectedSection) {
                Section(String(localized: "settings.sidebar.general", defaultValue: "General")) {
                    ForEach(SettingsSection.generalSections) { section in
                        NavigationLink(value: section) {
                            Label(section.displayName, systemImage: section.systemImage)
                        }
                    }
                }

                Section(String(localized: "settings.sidebar.model_storage", defaultValue: "Model & Storage")) {
                    ForEach(SettingsSection.modelStorageSections) { section in
                        NavigationLink(value: section) {
                            Label(section.displayName, systemImage: section.systemImage)
                        }
                    }
                }

                Section(String(localized: "settings.sidebar.memory_cache", defaultValue: "Memory & Cache")) {
                    ForEach(SettingsSection.memoryCacheSections) { section in
                        NavigationLink(value: section) {
                            Label(section.displayName, systemImage: section.systemImage)
                        }
                    }
                }

                Section(String(localized: "settings.sidebar.generation", defaultValue: "Generation")) {
                    ForEach(SettingsSection.generationSections) { section in
                        NavigationLink(value: section) {
                            Label(section.displayName, systemImage: section.systemImage)
                        }
                    }
                }

                Section(String(localized: "settings.sidebar.connection", defaultValue: "Connection")) {
                    ForEach(SettingsSection.connectionSections) { section in
                        NavigationLink(value: section) {
                            Label(section.displayName, systemImage: section.systemImage)
                        }
                    }
                }

                Section(String(localized: "settings.sidebar.state_maintenance", defaultValue: "State & Maintenance")) {
                    ForEach(SettingsSection.stateMaintenanceSections) { section in
                        NavigationLink(value: section) {
                            Label(section.displayName, systemImage: section.systemImage)
                        }
                    }
                }
            }
            .listStyle(.sidebar)
            .navigationTitle("sumire")
            .frame(minWidth: 200, idealWidth: 220)
        } detail: {
            if let section = selectedSection ?? services.requestedSection {
                section.view(services: services)
                    .navigationTitle(section.displayName)
            } else {
                ContentUnavailableView(
                    String(localized: "settings.select_section", defaultValue: "Select a section"),
                    systemImage: "sidebar.left",
                    description: Text(String(localized: "settings.select_section_desc", defaultValue: "Choose a category from the sidebar to view its settings."))
                )
            }
        }
        .onChange(of: services.requestedSection) { _, newValue in
            if let newValue { selectedSection = newValue }
        }
        .onAppear {
            if selectedSection == nil { selectedSection = services.requestedSection ?? .general }
        }
    }
}

// MARK: - Settings Sections

enum SettingsSection: String, CaseIterable, Identifiable, Hashable {
    case general = "general"
    case startup = "startup"
    case appearance = "appearance"
    case model = "model"
    case storage = "storage"
    case memory = "memory"
    case cache = "cache"
    case generation = "generation"
    case prefill = "prefill"
    case connection = "connection"
    case diagnostics = "diagnostics"
    case maintenance = "maintenance"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .general: return String(localized: "settings.section.general", defaultValue: "General")
        case .startup: return String(localized: "settings.section.startup", defaultValue: "Startup")
        case .appearance: return String(localized: "settings.section.appearance", defaultValue: "Appearance")
        case .model: return String(localized: "settings.section.model", defaultValue: "Model")
        case .storage: return String(localized: "settings.section.storage", defaultValue: "Storage")
        case .memory: return String(localized: "settings.section.memory", defaultValue: "Memory")
        case .cache: return String(localized: "settings.section.cache", defaultValue: "Cache")
        case .generation: return String(localized: "settings.section.generation", defaultValue: "Generation")
        case .prefill: return String(localized: "settings.section.prefill", defaultValue: "Prefill")
        case .connection: return String(localized: "settings.section.connection", defaultValue: "Connection")
        case .diagnostics: return String(localized: "settings.section.diagnostics", defaultValue: "Diagnostics")
        case .maintenance: return String(localized: "settings.section.maintenance", defaultValue: "Maintenance")
        }
    }

    var systemImage: String {
        switch self {
        case .general: return "gearshape"
        case .startup: return "power"
        case .appearance: return "paintpalette"
        case .model: return "shippingbox"
        case .storage: return "externaldrive"
        case .memory: return "memorychip"
        case .cache: return "cylinder.split.1x2"
        case .generation: return "text.bubble"
        case .prefill: return "arrow.right.arrow.left"
        case .connection: return "network"
        case .diagnostics: return "stethoscope"
        case .maintenance: return "wrench.and.screwdriver"
        }
    }

    @ViewBuilder
    func view(services: AppServices) -> some View {
        switch self {
        case .general: GeneralSettingsView()
        case .startup: StartupSettingsView()
        case .appearance: AppearanceSettingsView()
        case .model: ModelSettingsView()
        case .storage: StorageSettingsView()
        case .memory: MemorySettingsView()
        case .cache: CacheSettingsView()
        case .generation: GenerationSettingsView()
        case .prefill: PrefillSettingsView()
        case .connection: ConnectionSettingsView()
        case .diagnostics: DiagnosticsSettingsView()
        case .maintenance: MaintenanceSettingsView()
        }
    }

    static let generalSections: [SettingsSection] = [.general, .startup, .appearance]
    static let modelStorageSections: [SettingsSection] = [.model, .storage]
    static let memoryCacheSections: [SettingsSection] = [.memory, .cache]
    static let generationSections: [SettingsSection] = [.generation, .prefill]
    static let connectionSections: [SettingsSection] = [.connection]
    static let stateMaintenanceSections: [SettingsSection] = [.diagnostics, .maintenance]
}

// MARK: - Section Views (Stubs - to be implemented)

struct GeneralSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.general.language", defaultValue: "Language")) {
                Picker(String(localized: "settings.general.language", defaultValue: "Language"), selection: .constant("ja")) {
                    Text("日本語").tag("ja")
                    Text("English").tag("en")
                    Text("中文 (简体)").tag("zh-Hans")
                    Text("中文 (繁體)").tag("zh-Hant")
                    Text("Português (Brasil)").tag("pt-BR")
                    Text("Português (Portugal)").tag("pt-PT")
                }
                .pickerStyle(.menu)
            }

            Section(String(localized: "settings.general.notifications", defaultValue: "Notifications")) {
                Toggle(String(localized: "settings.general.action_required_only", defaultValue: "Only show action-required notifications"), isOn: .constant(true))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct StartupSettingsView: View {
    @Environment(AppServices.self) private var services
    var body: some View {
        Form {
            Section(String(localized: "settings.startup.launch", defaultValue: "Launch")) {
                Toggle(String(localized: "settings.startup.launch_at_login", defaultValue: "Launch at login"), isOn: .constant(true))
                Toggle(String(localized: "settings.startup.load_on_start", defaultValue: "Prepare model on launch"), isOn: .constant(false))
                Toggle(String(localized: "settings.startup.keep_loaded", defaultValue: "Keep model loaded after requests"), isOn: .constant(true))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct AppearanceSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.appearance.dock", defaultValue: "Dock Icon")) {
                Toggle(String(localized: "settings.appearance.show_dock_icon", defaultValue: "Show Dock icon when no window is open"), isOn: .constant(false))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct ModelSettingsView: View {
    @Environment(AppServices.self) private var services
    var body: some View {
        Form {
            Section(String(localized: "settings.model.variant", defaultValue: "Model Variant")) {
                Picker(String(localized: "settings.model.select", defaultValue: "Select variant"), selection: .constant("oq4e")) {
                    Text("Qwen4-35B-A3B oQ4e-mtp (33 GB)").tag("oq4e")
                    Text("Qwen4-35B-A3B oQ2.5e-mtp (26 GB)").tag("oq2_5e")
                }
                .pickerStyle(.radioGroup)
            }

            Section(String(localized: "settings.model.actions", defaultValue: "Actions")) {
                Button(String(localized: "settings.model.download", defaultValue: "Download / Verify")) {}
                Button(String(localized: "settings.model.repair", defaultValue: "Repair")) {}
                Button(String(localized: "settings.model.delete", defaultValue: "Delete"), role: .destructive) {}
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct StorageSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.storage.locations", defaultValue: "Storage Locations")) {
                LabeledContent(String(localized: "settings.storage.models", defaultValue: "Models")) {
                    Text("~/Library/Application Support/sumire/Models")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent(String(localized: "settings.storage.ngram", defaultValue: "N-gram")) {
                    Text("~/Library/Application Support/sumire/Ngram")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                LabeledContent(String(localized: "settings.storage.ssd_cache", defaultValue: "SSD Cache")) {
                    Text("~/Library/Caches/sumire/Prefix")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(String(localized: "settings.storage.actions", defaultValue: "Actions")) {
                Button(String(localized: "settings.storage.change", defaultValue: "Change Location…")) {}
                Button(String(localized: "settings.storage.open", defaultValue: "Open in Finder")) {}
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct MemorySettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.memory.policy", defaultValue: "Memory Policy")) {
                Picker(String(localized: "settings.memory.mode", defaultValue: "Mode"), selection: .constant("reserve")) {
                    Text(String(localized: "settings.memory.auto", defaultValue: "Automatic — use as much as possible")).tag("auto")
                    Text(String(localized: "settings.memory.reserve", defaultValue: "Reserve X GiB for other apps")).tag("reserve")
                    Text(String(localized: "settings.memory.explicit", defaultValue: "Explicit limit")).tag("explicit")
                }
                .pickerStyle(.radioGroup)

                LabeledContent(String(localized: "settings.memory.reserve_gib", defaultValue: "Reserve for other apps")) {
                    Stepper("16 GiB", value: .constant(16), in: 4...48, step: 4)
                }
            }

            Section(String(localized: "settings.memory.breakdown", defaultValue: "Estimated Breakdown")) {
                LabeledContent("Model weights (active)", value: "28 GiB")
                LabeledContent("N-gram (SSD mmap)", value: "~2 GiB RAM")
                LabeledContent("KV cache (hot)", value: "4 GiB")
                LabeledContent("Prefill workspace", value: "2 GiB")
                LabeledContent("MLX buffers / Python", value: "3 GiB")
                Divider()
                LabeledContent(String(localized: "settings.memory.total_estimate", defaultValue: "Total estimate"), value: "39 GiB")
                    .bold()
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct CacheSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.cache.kv_quantization", defaultValue: "KV Quantization")) {
                Picker(String(localized: "settings.cache.kv_format", defaultValue: "Format"), selection: .constant("native")) {
                    Text(String(localized: "settings.cache.native", defaultValue: "Native (no compression)")).tag("native")
                    Text(String(localized: "settings.cache.kv_8bit", defaultValue: "8-bit affine")).tag("8bit")
                    Text(String(localized: "settings.cache.kv_4bit", defaultValue: "4-bit affine")).tag("4bit")
                    Text(String(localized: "settings.cache.kv_auto", defaultValue: "Auto")).tag("auto")
                }
                .pickerStyle(.menu)
                Text(String(localized: "settings.cache.kv_note", defaultValue: "QSA-specific codec. 8/4-bit require validation on this model."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(String(localized: "settings.cache.hot", defaultValue: "Hot Prefix Cache (RAM)")) {
                Toggle(String(localized: "settings.cache.hot_enabled", defaultValue: "Enabled"), isOn: .constant(true))
                LabeledContent(String(localized: "settings.cache.hot_limit", defaultValue: "Limit")) {
                    Stepper("4 GiB", value: .constant(4), in: 1...32, step: 1)
                }
            }

            Section(String(localized: "settings.cache.ssd", defaultValue: "SSD Prefix Cache")) {
                Toggle(String(localized: "settings.cache.ssd_enabled", defaultValue: "Enabled"), isOn: .constant(true))
                LabeledContent(String(localized: "settings.cache.ssd_limit", defaultValue: "Limit")) {
                    Stepper("64 GiB", value: .constant(64), in: 8...512, step: 8)
                }
                LabeledContent(String(localized: "settings.cache.ssd_location", defaultValue: "Location")) {
                    Text("~/Library/Caches/sumire/Prefix")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Section(String(localized: "settings.cache.ngram", defaultValue: "N-gram Placement")) {
                Picker(String(localized: "settings.cache.ngram_mode", defaultValue: "Mode"), selection: .constant("ssd")) {
                    Text(String(localized: "settings.cache.ngram_ssd", defaultValue: "SSD (mmap)")).tag("ssd")
                    Text(String(localized: "settings.cache.ngram_ram", defaultValue: "RAM (requires ≥96 GB)")).tag("ram")
                }
                .pickerStyle(.radioGroup)
                Text(String(localized: "settings.cache.ngram_ram_note", defaultValue: "RAM mode requires ≥96 GB physical memory and budget headroom."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct GenerationSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.generation.limits", defaultValue: "Limits")) {
                LabeledContent(String(localized: "settings.generation.context", defaultValue: "Context limit")) {
                    Stepper("32,768 tokens", value: .constant(32768), in: 1024...131072, step: 1024)
                }
                LabeledContent(String(localized: "settings.generation.max_output", defaultValue: "Default max output")) {
                    Stepper("8,192 tokens", value: .constant(8192), in: 512...32768, step: 512)
                }
                LabeledContent(String(localized: "settings.generation.max_active", defaultValue: "Concurrent requests")) {
                    Stepper("1", value: .constant(1), in: 1...4)
                }
                LabeledContent(String(localized: "settings.generation.max_waiting", defaultValue: "Max waiting requests")) {
                    Stepper("8", value: .constant(8), in: 1...32)
                }
                LabeledContent(String(localized: "settings.generation.queue_timeout", defaultValue: "Queue timeout")) {
                    Stepper("300 s", value: .constant(300), in: 30...1800, step: 30)
                }
            }

            Section(String(localized: "settings.generation.mtp", defaultValue: "MTP (Multi-Token Prediction)")) {
                Picker(String(localized: "settings.generation.mtp_oq4e", defaultValue: "oQ4e-mtp"), selection: .constant("off")) {
                    Text(String(localized: "settings.generation.mtp_off", defaultValue: "OFF — standard generation")).tag("off")
                    Text(String(localized: "settings.generation.mtp_on", defaultValue: "ON — use model MTP head")).tag("on")
                }
                .pickerStyle(.radioGroup)

                Picker(String(localized: "settings.generation.mtp_oq2_5e", defaultValue: "oQ2.5e-mtp"), selection: .constant("off")) {
                    Text(String(localized: "settings.generation.mtp_off", defaultValue: "OFF — standard generation")).tag("off")
                    Text(String(localized: "settings.generation.mtp_on", defaultValue: "ON — use model MTP head")).tag("on")
                }
                .pickerStyle(.radioGroup)
                Text(String(localized: "settings.generation.mtp_note", defaultValue: "MTP ON adds draft/verify overhead. M1 Max 64GB: OFF recommended."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(String(localized: "settings.generation.sampling", defaultValue: "Sampling Presets")) {
                Picker(String(localized: "settings.generation.thinking", defaultValue: "Thinking effort"), selection: .constant("high")) {
                    Text("xhigh").tag("xhigh")
                    Text("high").tag("high")
                    Text("low").tag("low")
                    Text("off").tag("off")
                }
                .pickerStyle(.menu)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct PrefillSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.prefill.preset", defaultValue: "Preset")) {
                Picker(String(localized: "settings.prefill.preset", defaultValue: "Preset"), selection: .constant("auto")) {
                    Text(String(localized: "settings.prefill.auto", defaultValue: "Auto")).tag("auto")
                    Text(String(localized: "settings.prefill.responsiveness", defaultValue: "Responsiveness priority")).tag("responsiveness")
                    Text(String(localized: "settings.prefill.throughput", defaultValue: "Throughput priority")).tag("throughput")
                    Text(String(localized: "settings.prefill.detail", defaultValue: "Detail")).tag("detail")
                }
                .pickerStyle(.menu)
            }

            Section(String(localized: "settings.prefill.detail", defaultValue: "Detail")) {
                Picker(String(localized: "settings.prefill.chunk", defaultValue: "Chunk size"), selection: .constant("2048")) {
                    Text("Auto").tag("auto")
                    Text("256").tag("256")
                    Text("512").tag("512")
                    Text("1,024").tag("1024")
                    Text("2,048").tag("2048")
                    Text("4,096").tag("4096")
                    Text("8,192").tag("8192")
                }
                .pickerStyle(.menu)

                Toggle(String(localized: "settings.prefill.auto_shrink", defaultValue: "Auto-shrink chunk under memory pressure"), isOn: .constant(true))
                Toggle(String(localized: "settings.prefill.decode_priority", defaultValue: "Decode priority (don't stall generation)"), isOn: .constant(true))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct ConnectionSettingsView: View {
    @Environment(AppServices.self) private var services
    var body: some View {
        Form {
            Section(String(localized: "settings.connection.api", defaultValue: "API")) {
                LabeledContent(String(localized: "settings.connection.host", defaultValue: "Host")) {
                    Text("127.0.0.1").font(.system(.body, design: .monospaced))
                }
                LabeledContent(String(localized: "settings.connection.port", defaultValue: "Port")) {
                    Text("8124").font(.system(.body, design: .monospaced))
                }
                LabeledContent(String(localized: "settings.connection.api_key", defaultValue: "API Key")) {
                    Text("••••••••••••••••").font(.system(.body, design: .monospaced))
                }
                Button(String(localized: "settings.connection.copy_all", defaultValue: "Copy Connection Info")) {}
            }

            Section(String(localized: "settings.connection.supported", defaultValue: "Supported APIs")) {
                Label(String(localized: "settings.connection.openai", defaultValue: "OpenAI Chat Completions"), systemImage: "checkmark.circle.fill")
                Label(String(localized: "settings.connection.models", defaultValue: "Models endpoint"), systemImage: "checkmark.circle.fill")
                Label(String(localized: "settings.connection.health", defaultValue: "Health endpoint"), systemImage: "checkmark.circle.fill")
                Label(String(localized: "settings.connection.responses", defaultValue: "Responses (stateless)"), systemImage: "checkmark.circle.fill")
                Label(String(localized: "settings.connection.anthropic", defaultValue: "Anthropic Messages (fixed scope)"), systemImage: "checkmark.circle.fill")
            }

            Section(String(localized: "settings.connection.examples", defaultValue: "Connection Examples")) {
                Button(String(localized: "settings.connection.curl", defaultValue: "Copy cURL example")) {}
                Button(String(localized: "settings.connection.python", defaultValue: "Copy Python example")) {}
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct DiagnosticsSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.diagnostics.current", defaultValue: "Current State")) {
                LabeledContent("Status", value: "Ready")
                LabeledContent("Model", value: "oQ4e-mtp")
                LabeledContent("Uptime", value: "2h 34m")
                LabeledContent("Active requests", value: "0")
                LabeledContent("Waiting requests", value: "0")
            }

            Section(String(localized: "settings.diagnostics.faults", defaultValue: "Recent Faults")) {
                Text(String(localized: "settings.diagnostics.no_faults", defaultValue: "No recent faults"))
                    .foregroundStyle(.secondary)
            }

            Section(String(localized: "settings.diagnostics.stats", defaultValue: "In-Memory Stats")) {
                LabeledContent("Tokens/sec (avg)", value: "58.2")
                LabeledContent("Cache hit rate", value: "73%")
                LabeledContent("Avg prefill (ms)", value: "245")
                LabeledContent("Avg decode (ms/tok)", value: "17.2")
            }

            Section(String(localized: "settings.diagnostics.actions", defaultValue: "Actions")) {
                Button(String(localized: "settings.diagnostics.start_10min", defaultValue: "Start 10-min Detailed Diagnostics")) {}
                Button(String(localized: "settings.diagnostics.export", defaultValue: "Export Diagnostics…")) {}
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}

struct MaintenanceSettingsView: View {
    var body: some View {
        Form {
            Section(String(localized: "settings.maintenance.version", defaultValue: "Version")) {
                LabeledContent("sumire", value: ProductIdentity.fullVersionString)
                LabeledContent("Build", value: ProductIdentity.buildVersionString)
            }

            Section(String(localized: "settings.maintenance.updates", defaultValue: "Updates")) {
                Toggle(String(localized: "settings.maintenance.auto_check", defaultValue: "Automatically check for updates"), isOn: .constant(false))
                Button(String(localized: "settings.maintenance.check_now", defaultValue: "Check Now")) {}
                Text(String(localized: "settings.maintenance.update_note", defaultValue: "Updates are delivered via sumire's own GitHub Releases. oMLX updates are not checked."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Section(String(localized: "settings.maintenance.cache", defaultValue: "Cache")) {
                Button(String(localized: "settings.maintenance.clear_cache", defaultValue: "Clear All Caches"), role: .destructive) {}
                Button(String(localized: "settings.maintenance.reset_settings", defaultValue: "Reset Settings to Defaults"), role: .destructive) {}
            }

            Section(String(localized: "settings.maintenance.complete_removal", defaultValue: "Complete Removal")) {
                Button(String(localized: "settings.maintenance.delete_preview", defaultValue: "Preview Complete Removal (Dry Run)")) {}
                Button(String(localized: "settings.maintenance.delete_all", defaultValue: "Delete Everything"), role: .destructive) {}
                Text(String(localized: "settings.maintenance.delete_warning", defaultValue: "This removes all sumire-owned data: models, N-gram, caches, settings, logs, Keychain items, and login item. Shared HF caches and other apps are not affected."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
    }
}
