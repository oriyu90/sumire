// PortConflictResolver — detect and resolve port conflicts.

import Foundation
import Darwin

struct PortConflictResolver {
    let host: String
    let port: Int

    init(host: String, port: Int) {
        self.host = host
        self.port = port
    }

    // Check if port is in use (synchronous, for pre-spawn check)
    func isPortInUseSync() -> Bool {
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_NUMERICHOST

        var result: UnsafeMutablePointer<addrinfo>?
        let portStr = String(port)
        let ret = getaddrinfo(host, portStr, &hints, &result)
        guard ret == 0, let ai = result else { return false }
        defer { freeaddrinfo(result) }

        let sock = socket(ai.pointee.ai_family, SOCK_STREAM, 0)
        guard sock >= 0 else { return false }
        defer { close(sock) }

        var optval: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &optval, socklen_t(MemoryLayout<Int32>.size))
        return connect(sock, ai.pointee.ai_addr, ai.pointee.ai_addrlen) == 0
    }

    // Get conflict details (PID, whether it's sumire)
    func conflictSync() -> PortConflict {
        var conflictPid: pid_t?
        var conflictIsSumire = false

        // Use lsof to find the process listening on the port
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        task.arguments = ["-ti", "-i", "tcp:\(port)"]
        let pipe = Pipe()
        task.standardOutput = pipe
        task.standardError = Pipe()

        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let output = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
               let pid = Int32(output.split(separator: "\n").first ?? "") {
                conflictPid = pid
                conflictIsSumire = isSumireProcess(pid: pid)
            }
        } catch {
            // Ignore errors, return partial info
        }

        return PortConflict(pid: conflictPid, isSumire: conflictIsSumire)
    }

    // Async version for non-blocking checks
    func probeHealth() async -> HealthProbeResult {
        let url = AppConfig.httpURL(host: host, port: port, path: "/health") ?? URL(fileURLWithPath: "/")
        let start = Date()
        do {
            var request = URLRequest(url: url)
            request.timeoutInterval = 3
            let (data, response) = try await URLSession.shared.data(for: request)
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            if let http = response as? HTTPURLResponse, http.statusCode == 200,
               let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], object["status"] as? String == "ok" {
                return HealthProbeResult(ok: true, url: url, latencyMs: latency, statusCode: http.statusCode, errorDescription: nil)
            } else {
                let status = (response as? HTTPURLResponse)?.statusCode
                return HealthProbeResult(ok: false, url: url, latencyMs: latency, statusCode: status, errorDescription: "HTTP \(status ?? 0)")
            }
        } catch {
            let latency = Int(Date().timeIntervalSince(start) * 1000)
            return HealthProbeResult(ok: false, url: url, latencyMs: latency, statusCode: nil, errorDescription: error.localizedDescription)
        }
    }

    func killExternal(_ pid: Int32, timeout: TimeInterval) async -> Bool {
        kill(pid, SIGTERM)
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if kill(pid, 0) != 0 { return true }
            try? await Task.sleep(for: .milliseconds(100))
        }
        if kill(pid, 0) == 0 {
            kill(pid, SIGKILL)
            try? await Task.sleep(for: .seconds(0.5))
        }
        return kill(pid, 0) != 0
    }

    private func isSumireProcess(pid: Int32) -> Bool {
        // Check if the process is a sumire worker by looking at its command line
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/ps")
        task.arguments = ["-p", String(pid), "-o", "command="]
        let pipe = Pipe()
        task.standardOutput = pipe
        do {
            try task.run()
            task.waitUntilExit()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            if let cmd = String(data: data, encoding: .utf8) {
                return cmd.contains("sumire.runtime.bootstrap") || cmd.contains("sumire")
            }
        } catch { }
        return false
    }
}
