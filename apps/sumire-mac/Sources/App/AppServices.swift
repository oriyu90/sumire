// AppServices — central service container shared via SwiftUI environment.

import Foundation
import SwiftUI

@MainActor
@Observable
final class AppServices {
    var config = AppConfig.load()
    var setupComplete = false
    var changingModel = false
    var showModelSetup: (() -> Void)?
    var server: ServerProcess?
    var client: SumireClient?
    var updates = UpdateController()
    var askAI = AskAIService()

    var requestedSection: SettingsSection? = nil
    var modelDetailID: String? = nil

    var relaunchApp: (() -> Void)?

    func updateConfig(_ newConfig: AppConfig) {
        config = newConfig
    }

    func bind(server: ServerProcess) {
        self.server = server
        self.client = SumireClient(server: server)
    }
}

// MARK: - SumireClient (IPC client for communicating with worker)

final class SumireClient: @unchecked Sendable {
    private let server: ServerProcess
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(server: ServerProcess) {
        self.server = server
    }

    /// Send a request to the worker and wait for response (with timeout).
    func sendRequest<T: Encodable, R: Decodable>(
        _ request: T,
        timeout: TimeInterval = 5
    ) async throws -> R {
        // Encode request
        let requestData = try encoder.encode(request)
        server.sendIPCMessage(["type": "request", "payload": try JSONSerialization.jsonObject(with: requestData)])

        // Wait for response (simplified - real implementation would use async/await with continuation)
        // For now, throw not implemented
        throw NSError(domain: "SumireClient", code: -1, userInfo: [NSLocalizedDescriptionKey: "IPC client not fully implemented"])
    }

    /// Send a fire-and-forget notification to the worker.
    func sendNotification<T: Encodable>(_ notification: T) {
        let data = try? encoder.encode(notification)
        if let json = try? JSONSerialization.jsonObject(with: data ?? Data()) {
            server.sendIPCMessage(["type": "notification", "payload": json])
        }
    }
}

// MARK: - AskAIService (placeholder for Ask AI feature)

@MainActor
@Observable
final class AskAIService {
    func start(services: AppServices, onTrigger: @escaping () -> Void) {
        // Global hotkey setup would go here
    }

    func shutdown() {
        // Cleanup
    }
}
