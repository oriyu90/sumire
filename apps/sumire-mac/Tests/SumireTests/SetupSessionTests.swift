import XCTest
@testable import sumire

final class SetupSessionTests: XCTestCase {
    private static let profile = LocalModelImport.Profile(variant: "oq4e", revision: String(repeating: "b", count: 40),
        status: "verified", architecture: "qwen4_moe", bytes: 100, required_files: ["model-00001-of-00001.safetensors"])

    @MainActor
    func testStartupDraftHasIndependentLoginWorkerAndIdleChoices() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = SetupSession(configured: false, defaultRoot: root, launchAtLogin: true, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, install: { _, _, _ in })
        XCTAssertNil(session.launchAtLoginChange)
        session.launchAtLogin = false
        XCTAssertEqual(session.launchAtLoginChange, false)
        session.autoStart = true
        for _ in 0..<6 { session.next() }
        await session.waitForOperation()
        XCTAssertEqual(session.step, .startup)
        for invalid in ["", "-1", "1441", "2.5", "１"] {
            session.idleMinutesText = invalid
            XCTAssertFalse(session.canAdvance)
            session.next()
            XCTAssertEqual(session.step, .startup)
        }
        session.idleMinutesText = " 15 "
        XCTAssertTrue(session.canAdvance)
        let draft = try session.draftConfig(for: Self.profile, modelsRoot: root)
        XCTAssertTrue(draft.autoStartOnLaunch)
        XCTAssertEqual(draft.modelIdleMinutes, 15)
        session.cancel()
        XCTAssertTrue(session.launchAtLogin)
        XCTAssertNil(session.launchAtLoginChange)
        XCTAssertEqual(session.idleMinutes, 0)
    }

    func testModelIdleMinutesRoundTripAndLegacyDefault() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertNil(try AppConfig.readSettings(basePath: path).modelIdleMinutes)
        var config = AppConfig(basePath: path)
        config.modelIdleMinutes = 1440
        try config.save()
        XCTAssertEqual(try AppConfig.readSettings(basePath: path).modelIdleMinutes, 1440)
        config.modelIdleMinutes = 0
        try config.save()
        XCTAssertEqual(try AppConfig.readSettings(basePath: path).modelIdleMinutes, 0)
        XCTAssertNil(AppConfig.validatedIdleMinutes("1441"))
    }

    @MainActor
    func testPageOrderIsFixedAndBackWalksEveryPage() async throws {
        XCTAssertEqual(SetupSession.Step.allCases, [.language, .model, .generation, .memory, .context, .queue, .startup, .connection, .review])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { _ in false },
                                   install: { _, _, _ in })
        session.next()
        XCTAssertEqual(session.step, .model)
        session.next()  // Leaving the model page starts the download.
        await session.waitForOperation()
        XCTAssertEqual(session.step, .generation)  // A finished download does not move the page.
        XCTAssertEqual(session.phase, .ready)
        for expected: SetupSession.Step in [.memory, .context, .queue, .startup, .connection, .review] {
            session.next()
            XCTAssertEqual(session.step, expected)
        }
        XCTAssertTrue(session.canFinish)
        for expected: SetupSession.Step in [.connection, .startup, .queue, .context, .memory, .generation, .model, .language] {
            session.back()
            XCTAssertEqual(session.step, expected)
        }
    }

    @MainActor
    func testEachTuningPageBlocksAdvanceUntilValid() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, install: { _, _, _ in })
        session.next()
        session.next()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .generation)
        // The generation page rejects out-of-range sampling values.
        session.tuning.generation.temperature = 2.5
        XCTAssertFalse(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .generation)
        session.tuning.generation.temperature = 0.7
        // MTP needs headroom for the setup probe.
        session.mtp = "on"
        session.tuning.generation.max_tokens = 7
        XCTAssertFalse(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .generation)
        session.tuning.generation.max_tokens = 8
        session.mtp = "off"
        XCTAssertTrue(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .memory)
        // The memory page rejects cache limits out of range.
        session.tuning.cache.hot_cache_enabled = true
        session.tuning.cache.hot_cache_mib = 5000
        XCTAssertFalse(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .memory)
        session.tuning.cache.hot_cache_mib = 512
        session.next()
        XCTAssertEqual(session.step, .context)
        // The context page rejects totals below the minimum…
        session.tuning.context.max_total_tokens = 1024
        XCTAssertFalse(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .context)
        // The smallest supported window can use the shared-frame answer default.
        session.tuning.generation.max_tokens = SetupTuning.Generation.recommendedOutput
        session.useContextPreset(SetupTuning.Context.minimum)
        XCTAssertTrue(session.canAdvance)
        // An empty or unparseable draft blocks even when the stored value is valid.
        session.useContextPreset(SetupTuning.Context.recommended)
        XCTAssertTrue(session.canAdvance)
        session.contextInput = ""
        XCTAssertFalse(session.contextDraftValid)
        XCTAssertFalse(session.canAdvance)
        session.contextInput = "abc"
        XCTAssertFalse(session.canAdvance)
        session.contextInput = "1048577"
        XCTAssertFalse(session.canAdvance)
        session.contextInput = "262143"
        XCTAssertFalse(session.canAdvance)
        session.contextInput = "262144"
        XCTAssertEqual(session.tuning.context.max_total_tokens, 262_144)
        XCTAssertTrue(session.canAdvance)
        session.useContextPreset(SetupTuning.Context.modelMaximum)
        XCTAssertEqual(session.contextInput, String(SetupTuning.Context.modelMaximum))
        XCTAssertEqual(session.tuning.context.max_total_tokens, SetupTuning.Context.modelMaximum)
        XCTAssertTrue(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .queue)
        // The queue page rejects waits out of range.
        session.tuning.admission.max_waiting_requests = 65
        XCTAssertFalse(session.canAdvance)
        session.next()
        XCTAssertEqual(session.step, .queue)
        session.tuning.admission.max_waiting_requests = 8
        session.next()
        XCTAssertEqual(session.step, .startup)
        // Startup has no gate of its own; the connection page validates the port.
        session.next()
        XCTAssertEqual(session.step, .connection)
        session.portText = "nope"
        XCTAssertFalse(session.canAdvance)
    }

    @MainActor
    func testContextPresetsAndResetKeepDraftConsistent() throws {
        let session = SetupSession(configured: false)
        XCTAssertEqual(SetupTuning.Context.minimum, 262_144)
        XCTAssertEqual(SetupTuning.Context.recommended, 262_144)
        XCTAssertEqual(SetupTuning.Context.modelMaximum, 1_048_576)
        XCTAssertEqual(session.contextInput, String(SetupTuning.Context.recommended))
        XCTAssertTrue(session.validContext)
        session.useContextPreset(SetupTuning.Context.modelMaximum)
        XCTAssertEqual(session.tuning.context.max_total_tokens, SetupTuning.Context.modelMaximum)
        XCTAssertEqual(session.contextInput, String(SetupTuning.Context.modelMaximum))
        XCTAssertTrue(session.validContext)
        session.tuning.context.max_total_tokens = 262_143
        XCTAssertFalse(session.validContext)
        session.resetTuning()
        XCTAssertEqual(session.tuning, SetupTuning())
        XCTAssertEqual(session.contextInput, String(SetupTuning().context.max_total_tokens))
        XCTAssertTrue(session.validContext)
    }

    @MainActor
    func testFinishRequiresTheReviewPage() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, install: { _, _, _ in })
        session.next()
        session.next()
        await session.waitForOperation()
        XCTAssertFalse(session.canFinish)  // Still on the generation page.
        session.finish()
        XCTAssertFalse(session.finishing)  // Finish is ignored outside review.
        for _ in 0..<5 { session.next() }  // memory, context, queue, startup, connection.
        XCTAssertEqual(session.step, .connection)
        XCTAssertFalse(session.canFinish)
        session.next()
        XCTAssertEqual(session.step, .review)
        XCTAssertTrue(session.canFinish)
        session.finish()  // Explicit confirmation on the review page.
        XCTAssertTrue(session.finishing)
    }

    @MainActor
    func testDownloadKeepsRunningThroughNavigationAndCancel() async throws {
        let (progress, signal) = AsyncStream<Void>.makeStream()
        let (resume, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish(); signal.finish() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { $0 == 18090 }) { _, _, report in
            signal.yield()
            report(42, 100)
            for await _ in resume { break }
            try Task.checkCancellation()
        }
        session.next()
        XCTAssertEqual(session.step, .model)
        session.next()
        XCTAssertEqual(session.step, .generation)
        XCTAssertEqual(session.phase, .downloading)
        var started = progress.makeAsyncIterator()
        _ = await started.next()
        session.mtp = "on"
        session.autoStart = false
        for _ in 0..<5 { session.next() }  // memory, context, queue, startup, connection.
        XCTAssertEqual(session.step, .connection)
        session.portText = "65536"
        session.next()
        XCTAssertEqual(session.step, .connection)
        session.portText = "18090"
        session.next()
        XCTAssertTrue(session.portInUse)
        XCTAssertEqual(session.step, .connection)
        session.portText = "18091"
        XCTAssertFalse(session.portInUse)
        session.next()
        XCTAssertEqual(session.step, .review)
        XCTAssertEqual(session.phase, .downloading)
        XCTAssertEqual(session.apiURL?.absoluteString, "http://127.0.0.1:18091/v1")
        session.finish()
        XCTAssertTrue(session.finishing)
        session.back()
        XCTAssertEqual(session.step, .review)
        session.editWhileWaiting()
        session.back()
        XCTAssertEqual(session.step, .connection)
        XCTAssertEqual(session.phase, .downloading)
        XCTAssertEqual(session.mtp, "on")
        XCTAssertFalse(session.autoStart)
        session.cancel()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .language)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.mtp, "off")
        XCTAssertTrue(session.autoStart)
        XCTAssertEqual(session.port, ProductIdentity.effectiveDefaultPort)
        XCTAssertEqual(session.contextInput, String(SetupTuning().context.max_total_tokens))
    }

    @MainActor
    func testRetryPreservesCurrentStepAndChoices() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let attempts = AttemptCounter()
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { _ in false }) { _, _, _ in
            if await attempts.next() == 1 { throw ModelDownload.Failure.network }
        }
        session.next()
        session.next()  // Generation page; the download starts and fails on attempt one.
        session.mtp = "on"
        session.autoStart = false
        for _ in 0..<5 { session.next() }  // memory, context, queue, startup, connection.
        XCTAssertEqual(session.step, .connection)
        session.portText = "18092"
        session.next()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .review)
        XCTAssertTrue(session.downloadFailed)
        XCTAssertFalse(session.canFinish)
        session.startDownload()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .review)
        XCTAssertEqual(session.phase, .ready)
        XCTAssertFalse(session.downloadFailed)
        XCTAssertTrue(session.canFinish)
        XCTAssertEqual(session.port, 18092)
        XCTAssertEqual(session.mtp, "on")
        XCTAssertFalse(session.autoStart)
    }

    @MainActor
    func testQueuedFinishRechecksPortAfterDownload() async throws {
        let (resume, gate) = AsyncStream<Void>.makeStream()
        defer { gate.finish() }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        var nowOccupied = false
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil,
                                   loadProfile: { _ in Self.profile }, portIsInUse: { _ in nowOccupied }) { _, _, _ in
            for await _ in resume { break }
        }
        session.next()
        session.next()
        session.next()
        session.next()
        session.next()
        session.next()
        session.next()
        session.next()
        XCTAssertEqual(session.step, .review)
        session.finish()
        XCTAssertTrue(session.finishing)
        nowOccupied = true
        gate.yield()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .connection)
        XCTAssertTrue(session.portInUse)
        XCTAssertFalse(session.finishing)
        XCTAssertFalse(session.downloadFailed)
    }

    @MainActor
    func testWizardDraftIsPersistedWithActualPortAndLaunchPreferences() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let target = root.appendingPathComponent("別のモデルフォルダ")
        let session = SetupSession(configured: false, defaultRoot: target, portOverride: nil)
        session.autoStart = false
        session.mtp = "on"
        session.portText = " 18213 "
        var draft = try session.draftConfig(for: Self.profile, modelsRoot: target)
        draft.basePath = root.path
        XCTAssertNil(try AppConfig.readSettings(basePath: root.path).port)
        try draft.save()
        let saved = try AppConfig.readSettings(basePath: root.path)
        XCTAssertEqual(saved.port, 18213)
        XCTAssertEqual(saved.autoStartOnLaunch, false)
        XCTAssertEqual(saved.mtpByVariant?[Self.profile.variant], "on")
        XCTAssertEqual(saved.modelDirs, [target.path])
        XCTAssertNil(saved.apiKey)
    }

    @MainActor
    func testReconfigurationKeepsPriorSettingsUntilAProbeCommits() async throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: target) }
        let stored = AppConfig(port: 18161, autoStartOnLaunch: false, basePath: target.path, modelDirs: [target.path],
                               selectedVariant: "oq2_5e", mtpByVariant: ["oq4e": "off", "oq2_5e": "on"])
        try stored.save()
        let session = SetupSession(configured: false, priorConfig: stored, portOverride: nil)
        XCTAssertEqual(session.step, .model)
        XCTAssertFalse(session.canGoBack)
        XCTAssertEqual(session.mtp, "on")
        XCTAssertEqual(session.port, 18161)
        XCTAssertFalse(session.autoStart)
        XCTAssertEqual(session.downloadRoot.path, target.path)
        session.selectVariant("oq4e")
        session.portText = "18162"
        let draft = try session.draftConfig(for: Self.profile, modelsRoot: target)
        XCTAssertEqual(draft.selectedVariant, "oq4e")
        XCTAssertEqual(draft.mtpByVariant["oq2_5e"], "on")
        XCTAssertEqual(draft.port, 18162)
        var closed = false
        session.onClose = { closed = true }
        session.cancel(close: true)
        XCTAssertTrue(closed)
        let original = try AppConfig.readSettings(basePath: target.path)
        XCTAssertEqual(original.selectedVariant, "oq2_5e")
        XCTAssertEqual(original.port, 18161)
    }

    @MainActor
    func testDetailedDraftRoundTripsWithoutSavingKey() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: root) }
        let session = SetupSession(configured: false, defaultRoot: root, portOverride: nil, hostOverride: nil)
        session.lan = true
        session.keyChoice = .custom
        session.customKey = "test key with spaces"
        XCTAssertFalse(session.validConnection)
        XCTAssertThrowsError(try session.draftConfig(for: Self.profile, modelsRoot: root))
        session.customKey = String(repeating: "x", count: 32)
        session.tuning.generation.temperature = 0.25
        session.tuning.generation.top_k = 24
        session.tuning.cache.hot_cache_enabled = true
        session.tuning.cache.hot_cache_mib = 320
        session.tuning.cache.max_hot_entries = 24
        session.tuning.cache.ssd_cache_enabled = true
        session.tuning.cache.ssd_cache_gib = 12
        session.tuning.cache.max_ssd_entries = 120
        session.tuning.context.prefill_step_size = 512
        session.tuning.admission.max_active_requests = 2
        session.tuning.admission.max_waiting_requests = 0
        var result = try session.draftConfig(for: Self.profile, modelsRoot: root)
        result.basePath = root.path
        try result.save()
        let settings = try AppConfig.readSettings(basePath: root.path)
        XCTAssertEqual(settings.bindAddress, "0.0.0.0")
        XCTAssertEqual(settings.setupTuning, session.tuning)
        XCTAssertNil(settings.apiKey)
        let raw = try String(contentsOf: SumirePaths.settingsURL(forBasePath: root.path), encoding: .utf8)
        XCTAssertFalse(raw.contains(session.customKey))
        session.cancel()
        XCTAssertEqual(session.tuning, SetupTuning())
        XCTAssertFalse(session.lan)
        XCTAssertEqual(session.customKey, "")
    }

    @MainActor
    func testMTPRequiresEnoughOutputForTheSetupProbe() async {
        let session = SetupSession(configured: false)
        session.tuning.generation.max_tokens = 7
        XCTAssertTrue(session.validTuning)
        session.mtp = "on"
        XCTAssertFalse(session.validTuning)
        session.tuning.generation.max_tokens = 8
        XCTAssertTrue(session.validTuning)
    }

    func testLegacyCacheSettingsKeepTogglesAndCapacity() throws {
        let legacy = #"{"hot_cache_enabled":true,"hot_cache_mib":512,"ssd_cache_enabled":true,"ssd_cache_gib":18,"ngram_in_ram":false}"#
        var cache = try JSONDecoder().decode(SetupTuning.Cache.self, from: Data(legacy.utf8))
        XCTAssertTrue(cache.isValid)
        XCTAssertTrue(cache.hot_cache_enabled)
        XCTAssertTrue(cache.ssd_cache_enabled)
        XCTAssertEqual(cache.hot_cache_mib, 512)
        XCTAssertEqual(cache.ssd_cache_gib, 18)
        XCTAssertEqual(cache.max_hot_entries, 256)
        XCTAssertEqual(cache.max_ssd_entries, 0)
        cache.max_hot_entries = 4097
        XCTAssertFalse(cache.isValid)
        cache.max_hot_entries = 16
        cache.max_ssd_entries = -1
        XCTAssertFalse(cache.isValid)
    }

    func testMemoryEligibilityAndInputRanges() {
        let threshold: UInt64 = 96 << 30
        XCTAssertFalse(SetupTuning.supportsNgramRAM(threshold - 1))
        XCTAssertTrue(SetupTuning.supportsNgramRAM(threshold))
        var tuning = SetupTuning()
        XCTAssertTrue(tuning.isValid)
        tuning.cache.ngram_in_ram = true
        XCTAssertFalse(tuning.sanitizedForHardware(threshold - 1).cache.ngram_in_ram)
        XCTAssertTrue(tuning.sanitizedForHardware(threshold).cache.ngram_in_ram)
        tuning.context.max_total_tokens = SetupTuning.Context.minimum
        XCTAssertEqual(tuning.generation.max_tokens, 1_048_575)
        XCTAssertTrue(tuning.isValid)
        tuning.generation.max_tokens = SetupTuning.Generation.outputRange.upperBound + 1
        XCTAssertFalse(tuning.isValid)
        tuning.generation.max_tokens = 4096
        tuning.generation.temperature = .nan
        XCTAssertFalse(tuning.isValid)
    }

    func testLegacyLimitsMigrateWithoutRewritingAndAnExplicitNewCapPersists() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let file = SumirePaths.settingsURL(forBasePath: root.path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var older = SetupTuning()
        older.context.max_total_tokens = 131_072
        older.generation.temperature = 0.25
        for cap in [4_096, 131_072, 8_192] {
            older.generation.max_tokens = cap
            let draft = try JSONSerialization.jsonObject(with: older.encoded())
            let contents = try JSONSerialization.data(withJSONObject: ["setup_runtime": draft])
            try contents.write(to: file)
            let restored = try XCTUnwrap(AppConfig.readSettings(basePath: root.path).setupTuning)
            XCTAssertEqual(restored.context.max_total_tokens, 262_144)
            XCTAssertEqual(restored.generation.max_tokens, cap == 8_192 ? 8_192 : 1_048_575)
            XCTAssertEqual(restored.generation.temperature, 0.25)
            XCTAssertTrue(restored.isValid)
            XCTAssertEqual(try Data(contentsOf: file), contents)
        }

        var config = AppConfig(basePath: root.path)
        var tuning = SetupTuning()
        tuning.generation.max_tokens = 4_096
        config.setupTuning = tuning
        try config.save()
        XCTAssertEqual(try AppConfig.readSettings(basePath: root.path).setupTuning, tuning)
    }

    private actor AttemptCounter {
        var value = 0
        func next() -> Int { value += 1; return value }
    }

    @MainActor
    func testSelectedCollectionWithValidCheckpointDoesNotStartDownload() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let profile = LocalModelImport.Profile(variant: "oq2_5e", revision: Self.profile.revision,
            status: Self.profile.status, architecture: Self.profile.architecture,
            bytes: Self.profile.bytes + 1, required_files: Self.profile.required_files)
        let candidate = parent.appendingPathComponent("existing-model", isDirectory: true)
        try FileManager.default.createDirectory(at: candidate, withIntermediateDirectories: false)
        try Data("{\"model_type\":\"qwen4_moe\"}".utf8).write(to: candidate.appendingPathComponent("config.json"))
        let index: [String: Any] = ["metadata": ["total_size": profile.bytes], "weight_map": ["weight": profile.shards[0]]]
        try JSONSerialization.data(withJSONObject: index).write(to: candidate.appendingPathComponent("model.safetensors.index.json"))
        for name in ["tokenizer_config.json", "tiktoken.model", profile.shards[0]] {
            try Data([0x01]).write(to: candidate.appendingPathComponent(name))
        }
        let attempts = AttemptCounter()
        let session = SetupSession(configured: false, portOverride: nil,
            loadProfile: { $0 == profile.variant ? profile : Self.profile },
            install: { _, _, _ in _ = await attempts.next() })
        session.next()
        session.selectFolder(parent)
        XCTAssertEqual(session.variant, "oq2_5e")
        XCTAssertEqual(session.source?.resolvingSymlinksInPath().path, candidate.resolvingSymlinksInPath().path)
        session.next()
        await session.waitForOperation()
        XCTAssertEqual(session.step, .generation)
        XCTAssertNotEqual(session.phase, .downloading)
        let count = await attempts.value
        XCTAssertEqual(count, 0)
    }

    @MainActor
    func testEmptyFolderIsDownloadTargetAndCancelResetsDraft() async throws {
        let parent = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: parent) }
        let stored = AppLanguage.stored
        let session = SetupSession(configured: false)
        XCTAssertTrue(session.selectingLanguage)
        session.language = .japanese
        session.continueFromLanguage()
        XCTAssertFalse(session.selectingLanguage)
        session.selectVariant("oq2_5e")
        session.selectFolder(parent)
        XCTAssertNil(session.source)
        XCTAssertEqual(session.downloadRoot.path, parent.resolvingSymlinksInPath().appendingPathComponent("sumire-models").path)
        session.mtp = "on"
        session.cancel()
        XCTAssertTrue(session.selectingLanguage)
        XCTAssertEqual(session.language, .preferred)
        XCTAssertEqual(session.variant, LocalModelImport.variant)
        XCTAssertEqual(session.mtp, "off")
        XCTAssertEqual(session.downloadRoot, SumirePaths.modelsDir)
        XCTAssertEqual(session.phase, .idle)
        XCTAssertEqual(session.contextInput, String(SetupTuning().context.max_total_tokens))
        XCTAssertEqual(AppLanguage.stored, stored)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: parent.path), [])
    }
}
