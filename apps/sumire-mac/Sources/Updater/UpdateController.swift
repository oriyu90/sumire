// UpdateController — sumire-specific update checking via GitHub Releases.
// Only checks sumire's own repository. oMLX updates are never checked.

import AppKit
import Foundation

enum UpdateChannel: String, Codable, CaseIterable, Identifiable, Sendable {
    case stable

    var id: String { rawValue }
    var displayName: String { "Stable" }
}

struct AvailableUpdate: Equatable, Identifiable, Sendable {
    let version: String
    let sizeText: String?
    let notes: String
    let htmlURL: URL
    let dmgURL: URL?

    var id: String { version }
}

@MainActor
@Observable
final class UpdateController {
    static let stateDidChangeNotification = Notification.Name("SumireUpdateControllerStateDidChange")

    enum CheckState: Equatable, Sendable {
        case idle(lastChecked: Date?)
        case checking
        case downloading(percent: Int)
        case available(AvailableUpdate)
        case ready(AvailableUpdate)
        case disabled(String)
    }

    private(set) var state: CheckState = .idle(lastChecked: nil) {
        didSet {
            NotificationCenter.default.post(
                name: Self.stateDidChangeNotification,
                object: self
            )
        }
    }
    private(set) var lastError: String?
    private(set) var confirmationUpdate: AvailableUpdate?
    var channel: UpdateChannel = .stable
    var autoCheck: Bool = false {
        didSet {
            if autoCheck {
                backgroundCheck()
                scheduleBackgroundChecker()
            } else {
                backgroundTimer?.invalidate()
                backgroundTimer = nil
            }
        }
    }
    var autoNotify: Bool = false
    var backgroundDownload: Bool = false

    private let storeURL: URL
    private let currentVersion: String
    private var checkTask: Task<Void, Never>?
    private var updater: UpdateInstaller?
    private var downloadGeneration = 0
    private var backgroundDownloadInfo: AvailableUpdate?
    private var backgroundTimer: Timer?
    private var terminateForUpdate: (@MainActor () -> Void)?
    private var presentUpdateConfirmation: (@MainActor () -> Void)?
    private var deferredPromptVersion: String?

    init(
        storeURL: URL = SumirePaths.cachesRoot.appendingPathComponent("update-prefs.json"),
        currentVersion: String = ProductIdentity.shortVersionString
    ) {
        self.storeURL = storeURL
        self.currentVersion = currentVersion
        let prefs = Self.readPrefs(from: storeURL) ?? Prefs(channel: .stable, autoCheck: false, autoNotify: false, backgroundDownload: false)
        self.channel = prefs.channel
        self.autoCheck = prefs.autoCheck
        self.autoNotify = prefs.autoNotify
        self.backgroundDownload = prefs.backgroundDownload
        self.deferredPromptVersion = prefs.deferredPromptVersion
    }

    func bootstrap() {
        if autoCheck {
            backgroundCheck()
            scheduleBackgroundChecker()
        } else {
            state = .disabled("Auto-check disabled. Enable in Settings → Maintenance.")
        }
    }

    func setTerminateForUpdate(_ handler: @escaping @MainActor () -> Void) {
        self.terminateForUpdate = handler
    }

    func setPresentUpdateConfirmation(_ handler: @escaping @MainActor () -> Void) {
        self.presentUpdateConfirmation = handler
    }

    func checkForUpdates() {
        // If owner not configured, update is disabled
        guard !ProductIdentity.githubOwner.isEmpty else {
            state = .disabled("Update source not configured (owner not set).")
            return
        }
        checkTask?.cancel()
        cancelDownload()
        state = .checking
        lastError = nil
        checkTask = Task { [weak self] in
            guard let self else { return }
            await self.runCheck(userInitiated: true)
        }
    }

    func requestUpdateConfirmation() {
        switch state {
        case .available(let info):
            guard info.dmgURL != nil else {
                lastError = "No installable DMG attached to this release."
                return
            }
            presentConfirmation(for: info, automatic: false)
        case .ready(let info):
            presentConfirmation(for: info, automatic: false)
        default:
            break
        }
    }

    func dismissUpdateConfirmation() {
        confirmationUpdate = nil
    }

    func deferUpdate(_ info: AvailableUpdate) {
        deferredPromptVersion = info.version
        persist()
        confirmationUpdate = nil
    }

    func confirmUpdate(_ info: AvailableUpdate) {
        lastError = nil
        installAndRestart(matchingVersion: info.version)
        if lastError == nil {
            confirmationUpdate = nil
        }
    }

    func installAndRestart() {
        installAndRestart(matchingVersion: nil)
    }

    private func installAndRestart(matchingVersion: String?) {
        switch state {
        case .available(let info):
            guard matchingVersion == nil || matchingVersion == info.version else { return }
            guard let dmg = info.dmgURL else {
                lastError = "No installable DMG attached to this release."
                return
            }
            startDownload(info: info, dmgURL: dmg, autoInstall: true)
        case .ready(let info):
            guard matchingVersion == nil || matchingVersion == info.version else { return }
            DispatchQueue.main.async { [weak self] in self?.performSwap(version: info.version) }
        default:
            break
        }
    }

    private func performSwap(version: String) {
        guard case .ready(let ready) = state, ready.version == version else { return }
        if UpdateInstaller.performSwapAndRelaunch() {
            for sheet in NSApp.windows where sheet.sheetParent != nil {
                sheet.sheetParent?.endSheet(sheet)
            }
            if let terminateForUpdate {
                terminateForUpdate()
            } else {
                NSApp.terminate(nil)
            }
        } else {
            lastError = "Could not find the staged update. Try downloading again."
            state = .idle(lastChecked: Date())
        }
    }

    private func backgroundCheck() {
        guard !ProductIdentity.githubOwner.isEmpty else { return }
        guard updater == nil else { return }
        checkTask?.cancel()
        checkTask = Task { [weak self] in
            guard let self else { return }
            await self.runCheck(userInitiated: false)
        }
    }

    private func scheduleBackgroundChecker() {
        backgroundTimer?.invalidate()
        backgroundTimer = Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.autoCheck { self.backgroundCheck() }
            }
        }
    }

    private func runCheck(userInitiated: Bool) async {
        do {
            let result = try await ReleasesChecker.check(
                currentVersion: currentVersion,
                channel: channel,
                owner: ProductIdentity.githubOwner,
                repo: ProductIdentity.githubRepo
            )
            try Task.checkCancellation()
            guard updater == nil else { return }
            lastError = nil
            guard let release = result else {
                state = .idle(lastChecked: Date())
                await UpdateInstaller.discardStaged()
                return
            }
            let info = AvailableUpdate(
                version: release.version,
                sizeText: release.dmgSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) },
                notes: release.notes,
                htmlURL: release.htmlURL,
                dmgURL: release.dmgURL
            )
            var stagedReady = false
            if case .ready(let ready) = state, ready.version == info.version {
                stagedReady = true
            } else {
                state = .available(info)
                stagedReady = await UpdateInstaller.stagedBundleMatches(version: info.version)
                try Task.checkCancellation()
                guard updater == nil else { return }
                if !stagedReady {
                    await UpdateInstaller.discardStaged()
                    try Task.checkCancellation()
                    guard updater == nil else { return }
                }
            }
            if stagedReady {
                state = .ready(info)
                if userInitiated || autoNotify {
                    presentConfirmation(for: info, automatic: !userInitiated)
                }
                return
            }
            if userInitiated {
                if info.dmgURL == nil {
                    lastError = "No installable DMG attached to this release."
                } else {
                    presentConfirmation(for: info, automatic: false)
                }
            } else if backgroundDownload, confirmationUpdate == nil, let dmg = info.dmgURL {
                startDownload(info: info, dmgURL: dmg, autoInstall: false, notifyWhenDone: autoNotify)
            } else if autoNotify, info.dmgURL != nil {
                presentConfirmation(for: info, automatic: true)
            }
        } catch is CancellationError {
        } catch {
            NSLog("sumire: update check failed — %@", String(describing: error))
            if userInitiated {
                lastError = String(describing: error)
            }
            if case .ready = state { return }
            state = .idle(lastChecked: Date())
        }
    }

    private func startDownload(
        info: AvailableUpdate,
        dmgURL: URL,
        autoInstall: Bool,
        notifyWhenDone: Bool = false
    ) {
        cancelDownload()
        backgroundDownloadInfo = autoInstall ? nil : info
        let generation = downloadGeneration
        let updater = UpdateInstaller(
            dmgURL: dmgURL,
            version: info.version,
            allowsMeteredNetwork: autoInstall,
            onProgress: { [weak self] progress in
                guard let self, generation == self.downloadGeneration else { return }
                switch progress {
                case .starting, .mounting, .staging:
                    if case .downloading = self.state { } else {
                        self.state = .downloading(percent: 0)
                    }
                case .downloading(let pct, _, _):
                    self.state = .downloading(percent: pct)
                case .ready:
                    self.state = .ready(info)
                }
            },
            onError: { [weak self] err in
                guard let self, generation == self.downloadGeneration else { return }
                if autoInstall {
                    self.lastError = String(describing: err)
                }
                self.state = .available(info)
                self.updater = nil
                self.backgroundDownloadInfo = nil
                if autoInstall {
                    self.presentConfirmation(for: info, automatic: false)
                } else if notifyWhenDone {
                    self.presentConfirmation(for: info, automatic: true)
                }
            },
            onReady: { [weak self] in
                guard let self, generation == self.downloadGeneration else { return }
                self.state = .ready(info)
                self.lastError = nil
                self.updater = nil
                self.backgroundDownloadInfo = nil
                if autoInstall {
                    self.performSwap(version: info.version)
                } else if notifyWhenDone {
                    self.presentConfirmation(for: info, automatic: true)
                }
            }
        )
        self.updater = updater
        updater.start()
    }

    private func cancelDownload() {
        updater?.cancel()
        updater = nil
        backgroundDownloadInfo = nil
        downloadGeneration += 1
    }

    private func presentConfirmation(for info: AvailableUpdate, automatic: Bool) {
        if automatic, deferredPromptVersion == info.version {
            return
        }
        confirmationUpdate = info
        presentUpdateConfirmation?()
    }

    // MARK: - Persistence

    private struct Prefs: Codable {
        var channel: UpdateChannel
        var autoCheck: Bool
        var autoNotify: Bool
        var backgroundDownload: Bool
        var deferredPromptVersion: String?

        enum CodingKeys: String, CodingKey {
            case channel, autoCheck, autoNotify, backgroundDownload, deferredPromptVersion
        }

        init(channel: UpdateChannel, autoCheck: Bool, autoNotify: Bool, backgroundDownload: Bool, deferredPromptVersion: String? = nil) {
            self.channel = channel
            self.autoCheck = autoCheck
            self.autoNotify = autoNotify
            self.backgroundDownload = backgroundDownload
            self.deferredPromptVersion = deferredPromptVersion
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            channel = try container.decodeIfPresent(UpdateChannel.self, forKey: .channel) ?? .stable
            autoCheck = try container.decodeIfPresent(Bool.self, forKey: .autoCheck) ?? false
            autoNotify = try container.decodeIfPresent(Bool.self, forKey: .autoNotify) ?? false
            backgroundDownload = try container.decodeIfPresent(Bool.self, forKey: .backgroundDownload) ?? false
            deferredPromptVersion = try container.decodeIfPresent(String.self, forKey: .deferredPromptVersion)
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(channel, forKey: .channel)
            try container.encode(autoCheck, forKey: .autoCheck)
            try container.encode(autoNotify, forKey: .autoNotify)
            try container.encode(backgroundDownload, forKey: .backgroundDownload)
            try container.encodeIfPresent(deferredPromptVersion, forKey: .deferredPromptVersion)
        }
    }

    private static func readPrefs(from url: URL) -> Prefs? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Prefs.self, from: data)
    }

    private func persist() {
        let prefs = Prefs(
            channel: channel,
            autoCheck: autoCheck,
            autoNotify: autoNotify,
            backgroundDownload: backgroundDownload,
            deferredPromptVersion: deferredPromptVersion
        )
        guard let data = try? JSONEncoder().encode(prefs) else { return }
        try? FileManager.default.createDirectory(at: storeURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: storeURL, options: [.atomic])
    }
}

// MARK: - ReleasesChecker (sumire-specific)

struct ReleasesChecker {
    struct ReleaseInfo: Sendable {
        let version: String
        let notes: String
        let htmlURL: URL
        let dmgURL: URL?
        let dmgSize: Int64?
    }

    static func check(
        currentVersion: String,
        channel: UpdateChannel,
        owner: String,
        repo: String
    ) async throws -> ReleaseInfo? {
        guard !owner.isEmpty else { return nil }

        let url = URL(string: "https://api.github.com/repos/\(owner)/\(repo)/releases")!
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("sumire/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 15

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw URLError(.badServerResponse)
        }

        guard let releases = try JSONSerialization.jsonObject(with: data) as? [[String: Any]] else {
            return nil
        }

        for release in releases {
            guard let tagName = release["tag_name"] as? String,
                  let isDraft = release["draft"] as? Bool,
                  let isPrerelease = release["prerelease"] as? Bool,
                  let assets = release["assets"] as? [[String: Any]],
                  let htmlURLStr = release["html_url"] as? String,
                  let htmlURL = URL(string: htmlURLStr),
                  let body = release["body"] as? String
            else { continue }

            if isDraft { continue }
            if channel == .stable && isPrerelease { continue }

            let version = tagName.hasPrefix("v") ? String(tagName.dropFirst()) : tagName
            guard version.compare(currentVersion, options: .numeric) == .orderedDescending else { continue }

            // Find arm64 DMG
            var dmgURL: URL?
            var dmgSize: Int64?
            for asset in assets {
                guard let name = asset["name"] as? String,
                      let browserURLStr = asset["browser_download_url"] as? String,
                      let browserURL = URL(string: browserURLStr),
                      let size = asset["size"] as? Int64
                else { continue }
                if name.hasSuffix("-arm64.dmg") && name.hasPrefix("sumire-") {
                    dmgURL = browserURL
                    dmgSize = size
                    break
                }
            }

            return ReleaseInfo(
                version: version,
                notes: body,
                htmlURL: htmlURL,
                dmgURL: dmgURL,
                dmgSize: dmgSize
            )
        }
        return nil
    }
}

// MARK: - UpdateInstaller (stub - to be implemented)

struct UpdateInstaller {
    enum Progress: Sendable {
        case starting
        case mounting
        case staging
        case downloading(Int, Int64, Int64)  // percent, current, total
        case ready
    }

    struct WorkerRequest: Sendable { let version: String }
    struct WorkerResponse: Sendable { let success: Bool; let message: String? }

    init(
        dmgURL: URL,
        version: String,
        allowsMeteredNetwork: Bool,
        onProgress: @escaping @MainActor @Sendable (Progress) -> Void,
        onError: @escaping @MainActor @Sendable (Error) -> Void,
        onReady: @escaping @MainActor @Sendable () -> Void
    ) {}

    func start() {}
    func cancel() {}

    static func performSwapAndRelaunch() -> Bool { false }
    static func stagedBundleMatches(version: String) async -> Bool { false }
    static func discardStaged() async {}
    static func cleanupStaged(currentVersion: String, keepPending: Bool) {}

    static func workerRequest(from args: [String]) -> WorkerRequest? { nil }
    static func runWorker(_ request: WorkerRequest) -> Int32 { 0 }
}
