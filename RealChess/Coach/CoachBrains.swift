import CoachCore
import Foundation
import FoundationModels

/// Writes the coach's words for a brief.
protocol CoachBrain: Sendable {
    var name: String { get }
    func reply(to brief: CoachBrief) async throws -> CoachReply
}

/// Claude through the Messages API. Swift has no official Anthropic SDK, so this uses plain HTTPS.
struct ClaudeBrain: CoachBrain {
    let apiKey: String
    let model: String

    var name: String { "Claude" }

    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")

    enum Failure: LocalizedError {
        case badEndpoint
        case http(status: Int, body: String)
        case refusal
        case missingText

        var errorDescription: String? {
            switch self {
            case .badEndpoint: "The Messages API address is invalid."
            case .http(let status, let body): "The Messages API returned status \(status): \(body)"
            case .refusal: "The model declined to answer."
            case .missingText: "The response had no text."
            }
        }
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

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        guard let endpoint = Self.endpoint else { throw Failure.badEndpoint }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        request.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")

        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": [["type": "text", "text": PromptBuilder.instructions(learningNotation: brief.notation)]],
            "messages": [["role": "user", "content": PromptBuilder.userMessage(for: brief)]],
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": CoachReply.jsonSchema(refIDs: brief.refs.map(\.id))],
            ],
            "fallbacks": "default",
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            throw Failure.http(status: status, body: String(decoding: data.prefix(400), as: UTF8.self))
        }
        let decoded = try JSONDecoder().decode(MessagesResponse.self, from: data)
        if decoded.stopReason == "refusal" { throw Failure.refusal }
        guard let text = decoded.content.first(where: { $0.type == "text" })?.text else { throw Failure.missingText }
        return try JSONDecoder().decode(CoachReply.self, from: Data(text.utf8))
    }
}

@Generable
struct GeneratedCoachReply {
    @Guide(description: "What the coach says out loud: one or two short sentences of plain words, with no chess notation or square names.")
    var say: String

    @Guide(description: "Ids of the pieces the reply talks about, taken from the list of pieces you may highlight.")
    var highlight: [String]
}

/// Apple's on-device model. Experimental: its replies are checked like any other and replaced when they fail.
struct OnDeviceBrain: CoachBrain {
    var name: String { "On-device model" }

    static var isAvailable: Bool {
        SystemLanguageModel.default.availability == .available
    }

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        let session = LanguageModelSession(instructions: PromptBuilder.compactInstructions)
        let response = try await session.respond(
            to: PromptBuilder.compactBrief(for: brief),
            generating: GeneratedCoachReply.self
        )
        return CoachReply(
            say: response.content.say,
            highlight: response.content.highlight,
            arrowFrom: brief.arrow?.fromID ?? "",
            arrowTo: brief.arrow?.toID ?? ""
        )
    }
}
