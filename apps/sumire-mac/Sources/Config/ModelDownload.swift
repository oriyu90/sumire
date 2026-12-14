import CryptoKit
import Darwin
import Foundation

struct ModelDownload {
    static let ownershipReceiptName = ".sumire-download-v1"
    typealias Progress = @Sendable (Int64, Int64) -> Void
    typealias Transfer = (URL, Int64, @escaping @Sendable (Int64) -> Void) async throws -> URL

    enum Failure: LocalizedError, Equatable {
        case invalidManifest, busy, insufficientSpace, integrity(String), unexpectedReply, network

        var errorDescription: String? { message(in: AppLanguage.current.bundle) }

        func message(in bundle: Bundle) -> String {
            switch self {
            case .invalidManifest: return String(localized: "setup.download.manifest", defaultValue: "The app’s model manifest is invalid.", bundle: bundle)
            case .busy: return String(localized: "setup.download.busy", defaultValue: "This model is already being installed.", bundle: bundle)
            case .insufficientSpace: return String(localized: "setup.download.space", defaultValue: "Not enough free storage. Free up space and try again.", bundle: bundle)
            case .integrity(let name):
                let format = bundle.localizedString(forKey: "setup.download.integrity", value: "Model file failed verification: %@. Try again.", table: nil)
                return String.localizedStringWithFormat(format, name)
            case .unexpectedReply: return String(localized: "setup.download.reply", defaultValue: "The model host returned an unexpected response. Try again.", bundle: bundle)
            case .network: return String(localized: "setup.download.network", defaultValue: "Could not download from Hugging Face. Check your connection and try again.", bundle: bundle)
            }
        }
    }

    static func install(_ profile: LocalModelImport.Profile, in models: URL, discardOnCancel: Bool = false,
                        progress: @escaping Progress) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 4 * 60 * 60
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        try await install(profile, in: models, discardOnCancel: discardOnCancel, progress: progress) { url, size, report in
            try await transfer(url, size: size, session: session, progress: report)
        }
    }

    static func install(_ profile: LocalModelImport.Profile, in models: URL, discardOnCancel: Bool = false,
                        progress: @escaping Progress, transfer: Transfer) async throws {
        let destination = try LocalModelImport.destination(profile: profile, modelsRoot: models)
        let displayName = LocalModelImport.modelName(profile.variant)
        let repo = "studio-rizi/Qwen4-35B-A3B-Uncensored-\(displayName)"
        guard profile.repo == repo, let artifacts = profile.artifacts,
              Set(artifacts.keys) == Set(profile.dataFiles), artifacts.count <= 32,
              artifacts.values.allSatisfy({ (1...8_000_000_000).contains($0.bytes) && $0.sha256.range(of: "^[a-f0-9]{64}$", options: .regularExpression) != nil }) else {
            throw Failure.invalidManifest
        }
        let fm = FileManager.default
        let parent = destination.deletingLastPathComponent()
        try Task.checkCancellation()
        try fm.createDirectory(at: models, withIntermediateDirectories: true)
        try requireRealDirectory(models)
        try fm.createDirectory(at: parent, withIntermediateDirectories: true)
        try requireRealDirectory(parent)
        let lock = parent.appendingPathComponent(".download-\(profile.revision).lock")
        let fd = open(lock.path, O_CREAT | O_CLOEXEC | O_NOFOLLOW | O_RDWR, 0o600)
        guard fd >= 0 else { throw CocoaError(.fileWriteNoPermission) }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw Failure.busy }
        if fm.fileExists(atPath: destination.path) {
            try requireRealDirectory(destination)
            try LocalModelImport.validate(destination, profile: profile)
            return
        }
        let stage = parent.appendingPathComponent(".download-\(profile.revision)", isDirectory: true)
        let createdStage = !fm.fileExists(atPath: stage.path)
        if createdStage {
            try fm.createDirectory(at: stage, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        }
        try requireRealDirectory(stage)
        var written: [URL] = []
        defer {
            // Drop only files downloaded in this run; never remove earlier verified files
            // or the published checkpoint. The advisory lock is still held here.
            if discardOnCancel && Task.isCancelled {
                for file in written { try? fm.removeItem(at: file) }
                if createdStage { _ = rmdir(stage.path) }
            }
        }
        let existing = try fm.contentsOfDirectory(atPath: stage.path)
        let receipt = stage.appendingPathComponent(ownershipReceiptName)
        let receiptData = Data(profile.revision.utf8)
        let hadReceipt = existing.contains(ownershipReceiptName)
        guard Set(existing).subtracting([ownershipReceiptName]).isSubset(of: Set(artifacts.keys)) else { throw Failure.invalidManifest }
        if hadReceipt {
            // A crash between writing the receipt and publishing the revision
            // must not prevent resuming an otherwise valid download.
            let flags = try receipt.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
            guard flags.isRegularFile == true, flags.isSymbolicLink != true,
                  flags.fileSize == receiptData.count, try Data(contentsOf: receipt) == receiptData
            else { throw Failure.invalidManifest }
        }

        let total = profile.downloadBytes
        var received: Int64 = 0
        var remaining: [String] = []
        for name in profile.dataFiles {
            try Task.checkCancellation()
            guard let artifact = artifacts[name] else { throw Failure.invalidManifest }
            let file = stage.appendingPathComponent(name)
            if existing.contains(name) {
                let flags = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                guard flags.isRegularFile == true, flags.isSymbolicLink != true else { throw Failure.integrity(name) }
                do {
                    try verify(file, artifact: artifact, name: name)
                    received += artifact.bytes
                    progress(received, total)
                    continue
                } catch Failure.integrity {
                    // Only discard a corrupt file inside this revision's download staging directory.
                    try fm.removeItem(at: file)
                }
            }
            remaining.append(name)
        }
        try checkSpace(at: parent, needed: total - received)
        progress(received, total)
        for name in remaining {
            try Task.checkCancellation()
            guard let artifact = artifacts[name],
                  let url = URL(string: "https://huggingface.co/\(repo)/resolve/\(profile.revision)/\(name)") else {
                throw Failure.invalidManifest
            }
            let prior = received
            let temporary = try await transfer(url, artifact.bytes) { bytes in
                progress(prior + min(max(0, bytes), artifact.bytes), total)
            }
            defer { try? fm.removeItem(at: temporary) }
            try verify(temporary, artifact: artifact, name: name)
            try Task.checkCancellation()
            let file = stage.appendingPathComponent(name)
            try fm.moveItem(at: temporary, to: file)
            written.append(file)
            received += artifact.bytes
            progress(received, total)
        }
        try LocalModelImport.validate(stage, profile: profile)
        try Task.checkCancellation()
        if !hadReceipt { try receiptData.write(to: receipt, options: .withoutOverwriting) }
        try fm.moveItem(at: stage, to: destination)
    }

    private static func requireRealDirectory(_ url: URL) throws {
        let flags = try url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        guard flags.isDirectory == true, flags.isSymbolicLink != true else { throw Failure.invalidManifest }
    }

    static func checkSpace(at directory: URL, needed: Int64) throws {
        guard needed > 0 else { return }
        let attributes = try FileManager.default.attributesOfFileSystem(forPath: directory.path)
        guard let capacity = attributes[.systemFreeSize] as? NSNumber,
              capacity.int64Value >= needed + 128 * 1024 * 1024 else { throw Failure.insufficientSpace }
    }

    static func verify(_ file: URL, artifact: LocalModelImport.Artifact, name: String) throws {
        let flags = try file.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey])
        guard flags.isRegularFile == true, flags.isSymbolicLink != true,
              flags.fileSize.map(Int64.init) == artifact.bytes else { throw Failure.integrity(name) }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256()
        while let chunk = try handle.read(upToCount: 2 << 20), !chunk.isEmpty {
            try Task.checkCancellation()
            hash.update(data: chunk)
        }
        let digest = hash.finalize().map { String(format: "%02x", $0) }.joined()
        guard digest == artifact.sha256 else { throw Failure.integrity(name) }
    }

    private static func transfer(_ url: URL, size: Int64, session: URLSession,
                                 progress: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let monitor = DownloadMonitor(size: size, progress: progress)
        let result: (URL, URLResponse)
        do {
            result = try await session.download(for: URLRequest(url: url), delegate: monitor)
        } catch {
            try Task.checkCancellation()
            if monitor.rejected { throw Failure.unexpectedReply }
            if (error as NSError).code == NSFileWriteOutOfSpaceError { throw Failure.insufficientSpace }
            throw Failure.network
        }
        guard let response = result.1 as? HTTPURLResponse, response.statusCode == 200,
              allows(response.url) else {
            try? FileManager.default.removeItem(at: result.0)
            throw Failure.unexpectedReply
        }
        return result.0
    }

    static func allows(_ url: URL?) -> Bool {
        guard let url, url.scheme == "https", let host = url.host?.lowercased(),
              url.user == nil, url.password == nil, url.port == nil || url.port == 443 else { return false }
        return host == "huggingface.co" || host.hasSuffix(".huggingface.co") || host.hasSuffix(".hf.co")
    }

    private final class DownloadMonitor: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        let size: Int64
        let progress: @Sendable (Int64) -> Void
        private let lock = NSLock()
        private var reported: Int64 = 0
        private var wasRejected = false
        var rejected: Bool { lock.withLock { wasRejected } }

        init(size: Int64, progress: @escaping @Sendable (Int64) -> Void) {
            self.size = size
            self.progress = progress
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(ModelDownload.allows(request.url) ? request : nil)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
            if totalBytesWritten > size || totalBytesExpectedToWrite > size {
                lock.withLock { wasRejected = true }
                downloadTask.cancel()
                return
            }
            let shouldReport = lock.withLock {
                guard totalBytesWritten >= reported + 16 * 1024 * 1024 else { return false }
                reported = totalBytesWritten
                return true
            }
            if shouldReport { progress(totalBytesWritten) }
        }
    }
}
