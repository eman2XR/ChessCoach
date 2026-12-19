import CoachCore
import Foundation
#if canImport(GenAIBridge)
import GenAIBridge
#endif

/// A Messages API request with a configurable endpoint: Anthropic's API with an API key, or a gateway that speaks
/// the same API with a bearer token. Swift has no official Anthropic SDK, so this uses plain HTTPS.
struct ClaudeClient: Sendable {
    static let anthropicEndpoint = "https://api.anthropic.com/v1/messages"
    /// GenAIBridge running inside this app: it signs in with AppleConnect and calls Floodgate itself.
    static let genAIBridgeInApp = "genai-bridge:in-app"
    /// GenAIBridge, Apple's internal local gateway to Floodgate: it signs requests itself, so no key is needed.
    static let genAIBridgeEndpoint = "http://localhost:11211/api/anthropic/v1/messages"

    /// GenAIBridge in the app when this build includes it, otherwise Anthropic's API with the player's key.
    static var defaultEndpoint: String {
        #if canImport(GenAIBridge)
        genAIBridgeInApp
        #else
        anthropicEndpoint
        #endif
    }

    /// Whether Claude can be reached: GenAIBridge is built in, or the player saved a key or a gateway token.
    static var isConfigured: Bool {
        #if canImport(GenAIBridge)
        return true
        #else
        return KeychainStore.read(KeychainStore.anthropicAccount) != nil || KeychainStore.read(KeychainStore.claudeGatewayAccount) != nil
        #endif
    }

    enum Credential: Sendable {
        case apiKey(String)
        case bearer(String)
        /// A local gateway that adds its own authentication.
        case gateway
        /// GenAIBridge's framework in this process.
        case inAppBridge
    }

    enum Failure: LocalizedError {
        case badEndpoint
        case http(status: Int, body: String)
        case refusal
        case missingText

        var errorDescription: String? {
            switch self {
            case .badEndpoint: "The Claude endpoint address is invalid."
            case .http(let status, let body): "Claude returned status \(status): \(body)"
            case .refusal: "Claude declined to answer."
            case .missingText: "Claude's response had no text."
            }
        }
    }

    let endpoint: String
    let credential: Credential
    let model: String

    /// The credential saved on this device: a gateway token if one is saved, otherwise an Anthropic API key.
    static func saved(endpoint: String, model: String) -> ClaudeClient? {
        if endpoint == genAIBridgeInApp {
            return ClaudeClient(endpoint: endpoint, credential: .inAppBridge, model: model)
        }
        if let host = URL(string: endpoint)?.host, ["localhost", "127.0.0.1"].contains(host) {
            return ClaudeClient(endpoint: endpoint, credential: .gateway, model: model)
        }
        if let token = KeychainStore.read(KeychainStore.claudeGatewayAccount), !token.isEmpty {
            return ClaudeClient(endpoint: endpoint, credential: .bearer(token), model: model)
        }
        if let key = KeychainStore.read(KeychainStore.anthropicAccount), !key.isEmpty {
            return ClaudeClient(endpoint: endpoint, credential: .apiKey(key), model: model)
        }
        // Without a key, GenAIBridge in this app signs in with AppleConnect, so Claude still works; a build without
        // it has no Claude until the player saves a key.
        #if canImport(GenAIBridge)
        return ClaudeClient(endpoint: genAIBridgeInApp, credential: .inAppBridge, model: model)
        #else
        return nil
        #endif
    }

    private struct MessagesResponse: Decodable {
        struct Block: Decodable {
            let type: String
            let text: String?
        }

        let content: [Block]
        let stopReason: String?

        enum CodingKeys: String, CodingKey {
            case content
            case stopReason = "stop_reason"
        }
    }

    /// Sends one request with a JSON schema for the answer and returns the answer's text.
    func structured(system: String, message: String, schema: [String: Any], effort: String = "low", timeout: TimeInterval = 20) async throws -> String {
        guard let url = URL(string: credential.isInAppBridge ? ClaudeClient.anthropicEndpoint : endpoint) else { throw Failure.badEndpoint }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": [["type": "text", "text": system]],
            "messages": [["role": "user", "content": message]],
            "output_config": ["effort": effort, "format": ["type": "json_schema", "schema": schema]],
        ]
        switch credential {
        case .apiKey(let key): request.setValue(key, forHTTPHeaderField: "x-api-key")
        case .bearer(let token): request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        case .gateway, .inAppBridge: break
        }
        if case .gateway = credential {
            // GenAIBridge forwards to Floodgate, which takes the original API version and no beta features.
            request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        } else {
            request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
            request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
            body["fallbacks"] = "default"
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response): (Data, URLResponse)
        if case .inAppBridge = credential {
            (data, response) = try await InAppBridge.send(body)
        } else {
            (data, response) = try await URLSession.shared.data(for: request)
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw Failure.http(status: status, body: String(decoding: data.prefix(300), as: UTF8.self)) }
        let decoded = try JSONDecoder().decode(MessagesResponse.self, from: data)
        if decoded.stopReason == "refusal" { throw Failure.refusal }
        guard let text = decoded.content.first(where: { $0.type == "text" })?.text else { throw Failure.missingText }
        return text
    }
}

extension ClaudeClient.Credential {
    var isInAppBridge: Bool {
        if case .inAppBridge = self { return true }
        return false
    }
}

/// GenAIBridge's client in this process, signed in once with AppleConnect. Each step has a time limit, so a
/// sign-in that waits or a request that hangs falls back to the engine instead of stalling the game.
@MainActor
enum InAppBridge {
    enum Failure: LocalizedError {
        case timedOut(String)
        case unavailable

        var errorDescription: String? {
            switch self {
            case .timedOut(let step): "GenAIBridge timed out while \(step)"
            case .unavailable: "GenAIBridge isn't built into this version of the app"
            }
        }
    }

    #if canImport(GenAIBridge)
    private static let client = GenAIBridgeClient()
    #endif
    private static var signedIn = false
    /// Where each step got to, for the game log.
    static var onStep: ((String) -> Void)?

    static func send(_ body: [String: Any]) async throws -> (Data, URLResponse) {
        #if canImport(GenAIBridge)
        if !signedIn {
            onStep?("GenAIBridge: signing in with AppleConnect")
            let started = Date.now
            try await withTimeout(20, step: "signing in with AppleConnect") { try await client.authenticate() }
            signedIn = true
            onStep?("GenAIBridge: signed in after \(String(format: "%.1f", Date.now.timeIntervalSince(started))) s")
        }
        return try await withTimeout(25, step: "waiting for Floodgate") {
            try await client.data(for: body, from: .anthropicMessages)
        }
        #else
        // The framework has no simulator build; use the GenAIBridge app on the Mac instead.
        throw Failure.unavailable
        #endif
    }

    /// Runs `work`, or throws once `seconds` pass first.
    private static func withTimeout<T: Sendable>(_ seconds: Double, step: String, _ work: @escaping @MainActor () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            // The work closure itself hops to MainActor. Keep the task group child nonisolated.
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(for: .seconds(seconds))
                throw Failure.timedOut(step)
            }
            guard let first = try await group.next() else { throw Failure.timedOut(step) }
            group.cancelAll()
            return first
        }
    }
}
