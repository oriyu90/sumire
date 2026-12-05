// IPCClient — native side of the private IPC protocol with the Python worker.
//
// Protocol:
//   - Transport: socketpair(AF_UNIX, SOCK_STREAM), worker FD passed via SUMIRE_IPC_FD
//   - Frame: 4-byte big-endian length (uint32) + UTF-8 JSON
//   - Max frame size: 256 KiB
//   - Messages have: type (string), id (optional string for request/response), payload (object)
//
// Worker → Native messages:
//   runtime.ready { protocol_version, worker_epoch, build }
//   runtime.status { state, model, memory, active, waiting }
//   config.applied { revision }
//   config.aborted { reason }
//   engine.prepared { }
//   model.imported { variant, path }
//   model.verified { variant, ok, issues }
//   cache.cleared { }
//   diagnostics.started { session_id }
//   diagnostics.stopped { session_id, path }
//   worker.shutdown { reason }
//
// Native → Worker messages:
//   runtime.hello { protocol_version, native_epoch, installation_id, config_path }
//   runtime.shutdown { }
//   config.prepare { revision, config_json }
//   config.apply { revision }
//   config.abort { revision }
//   engine.prepare { variant }
//   model.import { variant, source_path }
//   model.verify { variant }
//   cache.clear { }
//   diagnostics.start { duration_seconds, max_bytes }
//   diagnostics.stop { }

import Foundation

actor IPCClient {
    private let socketFD: Int32
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var pendingRequests: [String: CheckedContinuation<Data, Error>] = [:]
    private var readerTask: Task<Void, Never>?
    private let maxFrameSize = 256 * 1024
    private let nativeEpoch: String

    init(socketFD: Int32) {
        self.socketFD = socketFD
        self.nativeEpoch = UUID().uuidString
    }

    deinit {
        readerTask?.cancel()
        close()
    }

    func start() {
        readerTask = Task.detached { [weak self] in
            await self?.readLoop()
        }
    }

    func close() {
        readerTask?.cancel()
        readerTask = nil
        if socketFD >= 0 {
            Darwin.close(socketFD)
        }
    }

    // MARK: - Send

    func send(_ message: IPCMessage) async throws {
        let data = try encoder.encode(message)
        guard data.count <= maxFrameSize else {
            throw IPCError.frameTooLarge(data.count)
        }
        var length = UInt32(data.count).bigEndian
        var buffer = Data()
        buffer.append(Data(bytes: &length, count: 4))
        buffer.append(data)
        let written = buffer.withUnsafeBytes { ptr in
            write(socketFD, ptr.baseAddress!, buffer.count)
        }
        if written != buffer.count {
            throw IPCError.writeFailed
        }
    }

    func sendRequest<Request: Encodable, Response: Decodable>(
        _ request: Request,
        type: String,
        timeout: TimeInterval = 5
    ) async throws -> Response {
        let id = UUID().uuidString
        let message = IPCMessage(type: type, id: id, payload: try JSONSerialization.jsonObject(with: encoder.encode(request)) as? [String: Any] ?? [:])

        let data: Data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            pendingRequests[id] = continuation
            Task {
                try await send(message)
            }
            // Timeout
            Task {
                try await Task.sleep(for: .seconds(timeout))
                if let cont = pendingRequests.removeValue(forKey: id) {
                    cont.resume(throwing: IPCError.timeout)
                }
            }
        }
        return try decoder.decode(Response.self, from: data)
    }

    // MARK: - Read loop

    private func readLoop() async {
        var buffer = Data()
        while !Task.isCancelled {
            var chunk = Data(count: 4096)
            let bytesRead = chunk.withUnsafeMutableBytes { ptr in
                read(socketFD, ptr.baseAddress!, ptr.count)
            }
            if bytesRead <= 0 { break }
            chunk.count = bytesRead
            buffer.append(chunk)

            while buffer.count >= 4 {
                let length = buffer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 0, as: UInt32.self).bigEndian }
                guard length <= maxFrameSize else {
                    NSLog("IPC: frame too large: \(length)")
                    return
                }
                guard buffer.count >= 4 + Int(length) else { break }
                let messageData = buffer.subdata(in: 4..<4+Int(length))
                buffer.removeFirst(4 + Int(length))
                handleMessage(messageData)
            }
        }
    }

    private func handleMessage(_ data: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else { return }

        if let id = json["id"] as? String,
           let continuation = pendingRequests.removeValue(forKey: id) {
            continuation.resume(returning: data)
            return
        }

        // Handle notifications (no response expected)
        switch type {
        case "runtime.ready":
            // Worker is ready - could notify observers
            break
        case "runtime.status":
            // Status update
            break
        case "worker.shutdown":
            // Worker is shutting down
            break
        default:
            break
        }
    }
}

// MARK: - Message types

struct IPCMessage: Encodable {
    let type: String
    let id: String?
    let payload: [String: Any]

    enum CodingKeys: String, CodingKey {
        case type, id, payload
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(type, forKey: .type)
        if let id { try container.encode(id, forKey: .id) }
        // Encode payload as JSON object
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let obj = try? JSONSerialization.jsonObject(with: data) {
            try container.encode(AnyEncodable(obj), forKey: .payload)
        }
    }
}

struct AnyEncodable: Encodable {
    let value: Any
    init(_ value: Any) { self.value = value }
    func encode(to encoder: Encoder) throws {
        if let dict = value as? [String: Any] {
            var container = encoder.container(keyedBy: AnyKey.self)
            for (key, val) in dict {
                try container.encode(AnyEncodable(val), forKey: AnyKey(stringValue: key)!)
            }
        } else if let arr = value as? [Any] {
            var container = encoder.unkeyedContainer()
            for val in arr {
                try container.encode(AnyEncodable(val))
            }
        } else if let str = value as? String {
            var container = encoder.singleValueContainer()
            try container.encode(str)
        } else if let num = value as? Int {
            var container = encoder.singleValueContainer()
            try container.encode(num)
        } else if let num = value as? Double {
            var container = encoder.singleValueContainer()
            try container.encode(num)
        } else if let bool = value as? Bool {
            var container = encoder.singleValueContainer()
            try container.encode(bool)
        } else if value is NSNull {
            var container = encoder.singleValueContainer()
            try container.encodeNil()
        }
    }
}

struct AnyKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { return nil }
}

// MARK: - Errors

enum IPCError: Error, LocalizedError {
    case frameTooLarge(Int)
    case writeFailed
    case timeout
    case invalidResponse
    case connectionClosed

    var errorDescription: String? {
        switch self {
        case .frameTooLarge(let size): return "IPC frame too large: \(size) bytes (max 256 KiB)"
        case .writeFailed: return "Failed to write to IPC socket"
        case .timeout: return "IPC request timed out"
        case .invalidResponse: return "Invalid IPC response"
        case .connectionClosed: return "IPC connection closed"
        }
    }
}

// MARK: - Worker message payloads (for decoding)

struct WorkerReadyPayload: Decodable {
    let protocol_version: Int
    let worker_epoch: String
    let build: String
}

struct WorkerStatusPayload: Decodable {
    let state: String
    let model: String?
    let memory: WorkerMemoryInfo?
    let active: Int
    let waiting: Int
}

struct WorkerMemoryInfo: Decodable {
    let model_gib: Double
    let cache_gib: Double
    let total_gib: Double
}

struct ConfigAppliedPayload: Decodable {
    let revision: Int
}

struct ConfigAbortedPayload: Decodable {
    let revision: Int
    let reason: String
}

struct ModelImportedPayload: Decodable {
    let variant: String
    let path: String
}

struct ModelVerifiedPayload: Decodable {
    let variant: String
    let ok: Bool
    let issues: [String]?
}

struct DiagnosticsStartedPayload: Decodable {
    let session_id: String
}

struct DiagnosticsStoppedPayload: Decodable {
    let session_id: String
    let path: String
}

struct WorkerShutdownPayload: Decodable {
    let reason: String
}
