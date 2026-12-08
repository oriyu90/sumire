// AppControlServer — local control socket for external tools (e.g., CLI, update helper).
// Listens on a Unix domain socket at ~/Library/Application Support/sumire/Runtime/control.sock
// Accepts commands: status, start, stop, restart.

import Foundation
import Darwin

final class AppControlServer {
    enum Command: String, Sendable { case status, start, stop, restart }
    struct Response: Sendable {
        let status: String  // "ok" | "error" | "port_conflict" | "unavailable"
        let state: ServerProcess.State?
        let server: ServerProcess?
        let message: String?
    }

    var handler: AppControlHandling?
    private var listenerFD: Int32 = -1
    private var acceptTask: Task<Void, Never>?
    private let socketURL: URL

    init() {
        self.socketURL = SumirePaths.runtimeDir.appendingPathComponent("control.sock")
    }

    func start() throws {
        try FileManager.default.createDirectory(at: socketURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        _ = try? FileManager.default.removeItem(at: socketURL)

        listenerFD = socket(AF_UNIX, SOCK_STREAM, 0)
        guard listenerFD >= 0 else { throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "socket() failed"]) }

        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let path = socketURL.path
        _ = withUnsafeMutableBytes(of: &addr.sun_path) { ptr in
            path.withCString { str in
                strncpy(ptr.baseAddress!.assumingMemoryBound(to: CChar.self), str, ptr.count - 1)
            }
        }

        let addrLen = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bindResult = withUnsafePointer(to: &addr) { addrPtr -> Int32 in
            addrPtr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
                bind(listenerFD, sockAddr, addrLen)
            }
        }
        guard bindResult == 0 else {
            close(listenerFD)
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "bind() failed"])
        }
        guard listen(listenerFD, 5) == 0 else {
            close(listenerFD)
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "listen() failed"])
        }

        acceptTask = Task.detached { [weak self] in
            await self?.acceptLoop()
        }
    }

    func stop() {
        acceptTask?.cancel()
        acceptTask = nil
        if listenerFD >= 0 {
            close(listenerFD)
            listenerFD = -1
        }
        try? FileManager.default.removeItem(at: socketURL)
    }

    private func acceptLoop() async {
        while !Task.isCancelled {
            var clientAddr = sockaddr_un()
            var clientLen = socklen_t(MemoryLayout<sockaddr_un>.size)
            let clientFD = withUnsafeMutablePointer(to: &clientAddr) { ptr -> Int32 in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockAddr in
                    Darwin.accept(listenerFD, sockAddr, &clientLen)
                }
            }
            guard clientFD >= 0 else { continue }
            var noSignal: Int32 = 1
            guard setsockopt(clientFD, SOL_SOCKET, SO_NOSIGPIPE, &noSignal,
                             socklen_t(MemoryLayout<Int32>.size)) == 0 else {
                close(clientFD)
                continue
            }
            Task.detached { [weak self] in
                if let self { await self.handleClient(clientFD) }
                else { close(clientFD) }
            }
        }
    }

    private func handleClient(_ fd: Int32) async {
        defer { close(fd) }

        // Read 4-byte length prefix + JSON
        var lengthBytes = [UInt8](repeating: 0, count: 4)
        var totalRead = 0
        while totalRead < 4 {
            let n = read(fd, &lengthBytes[totalRead], 4 - totalRead)
            guard n > 0 else { return }
            totalRead += n
        }
        let length = UInt32(bytes: lengthBytes).bigEndian
        guard length > 0 && length < 1_000_000 else { return }

        var buffer = Data(count: Int(length))
        totalRead = 0
        while totalRead < length {
            let n = buffer.withUnsafeMutableBytes { ptr in
                read(fd, ptr.baseAddress!.advanced(by: totalRead), Int(length) - totalRead)
            }
            guard n > 0 else { return }
            totalRead += n
        }

        guard let request = try? JSONSerialization.jsonObject(with: buffer) as? [String: Any],
              let cmdStr = request["command"] as? String,
              let command = Command(rawValue: cmdStr),
              let handler else {
            sendResponse(fd, Response(status: "error", state: nil, server: nil, message: "Invalid request or no handler"))
            return
        }

        let response = await handler.handleAppControl(command)
        sendResponse(fd, response)
    }

    private func sendResponse(_ fd: Int32, _ response: Response) {
        var dict: [String: Any] = ["status": response.status]
        if let state = response.state {
            dict["state"] = String(describing: state)
        }
        if let message = response.message {
            dict["message"] = message
        }
        guard let data = try? JSONSerialization.data(withJSONObject: dict) else { return }
        var length = UInt32(data.count).bigEndian
        var buffer = Data()
        buffer.append(Data(bytes: &length, count: 4))
        buffer.append(data)
        _ = buffer.withUnsafeBytes { write(fd, $0.baseAddress!, buffer.count) }
    }
}

// Helper to decode UInt32 from bytes
extension UInt32 {
    init(bytes: [UInt8]) {
        self = (UInt32(bytes[0]) << 24) | (UInt32(bytes[1]) << 16) | (UInt32(bytes[2]) << 8) | UInt32(bytes[3])
    }
}
