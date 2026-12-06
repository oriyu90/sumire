import Foundation

/// Persists only supervisor-generated fault codes, never worker stdout/stderr,
/// request content, keys, or user paths. This is not an access log.
struct WorkerFaultLog {
    enum Fault: String { case spawn_failed, worker_exit, model_load_failed }
    static let capacity = 16 * 1024

    static func record(_ fault: Fault, code: Int32? = nil, at url: URL, now: Date = Date()) throws {
        let fm = FileManager.default
        let directory = url.deletingLastPathComponent()
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        var existing = Data()
        if let info = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
           info.isRegularFile == true, info.isSymbolicLink != true,
           let size = info.fileSize, size <= capacity,
           let previous = try? Data(contentsOf: url), previous.count <= capacity {
            // Ignore older non-structured / raw stderr logs instead of retaining them.
            let text = String(decoding: previous, as: UTF8.self)
            if text.split(separator: "\n").allSatisfy({ $0.hasPrefix("sumire-event-v1 ") }) {
                existing = previous
            }
        }
        let date = ISO8601DateFormatter().string(from: now)
        let value = code.map { " status=\($0)" } ?? ""
        let entry = Data("sumire-event-v1 \(date) \(fault.rawValue)\(value)\n".utf8)
        let allowed = capacity - entry.count
        if existing.count > allowed {
            existing = Data(existing.suffix(allowed))
            if let firstLine = existing.firstIndex(of: 0x0a) { existing.removeSubrange(...firstLine) }
            else { existing = Data() }
        }
        existing.append(entry)
        try existing.write(to: url, options: [.atomic])
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
