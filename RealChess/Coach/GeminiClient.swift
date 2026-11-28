import CoachCore
import Foundation
import OSLog

/// Gemini text generation through the Gemini API, with replies held to a JSON schema. The key is the one saved for
/// the Gemini voice.
struct GeminiClient: Sendable {
    let key: String

    enum Failure: LocalizedError {
        case http(Int, String)
        case empty

        var errorDescription: String? {
            switch self {
            case .http(let status, let body): "Gemini returned status \(status): \(body)"
            case .empty: "Gemini returned no text"
            }
        }
    }

    private static let log = Logger(subsystem: "com.emanuelapple.RealChess", category: "GeminiClient")
    private static let modelDefaultsKey = "geminiTextModel"
    /// Tried when the API's model list can't be read.
    private static let fallbackModel = "gemini-2.5-flash"

    /// The client for the saved Gemini key, or nil when none is saved.
    static func saved() -> GeminiClient? {
        guard let key = KeychainStore.read(KeychainStore.geminiAccount)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return GeminiClient(key: key)
    }

    /// Sends a system prompt and a message and returns the reply's JSON text, shaped by `schema`. A model that is
    /// busy, out of quota or gone is skipped for the next one, and the one that answered is tried first next time. A
    /// model that refuses the schema field gets the schema written into the instructions instead.
    func structured(system: String, message: String, schema: [String: Any], timeout: TimeInterval = 30) async throws -> String {
        // Models that were just busy or out of quota wait a while, unless every one is.
        let all = await Self.textModels(key: key)
        let rested = all.filter { (Self.restingUntil[$0] ?? .distantPast) < .now }
        let models = rested.isEmpty ? all : rested
        var lastError: Error = Failure.empty
        let overall = Date.now
        for model in models.prefix(4) {
            // Trying more models stops once the whole answer has taken half again as long as one may.
            if Date.now.timeIntervalSince(overall) > timeout * 1.5 { break }
            let started = Date.now
            do {
                let text = try await answer(model: model, system: system, message: message, schema: schema, timeout: timeout)
                GeminiSpeech.record("text ok \(model) \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s")
                UserDefaults.standard.set(model, forKey: Self.modelDefaultsKey)
                return text
            } catch {
                GeminiSpeech.record("text \(model) failed after \(String(format: "%.1f", Date.now.timeIntervalSince(started)))s: \(error.localizedDescription.prefix(200))")
                lastError = error
                // Busy, out of quota, gone or too slow: another model may answer. A refused key won't.
                guard case Failure.http(let status, _) = error, [404, 429, 500, 503, 504].contains(status) else {
                    if (error as? URLError)?.code == .timedOut {
                        Self.restingUntil[model] = Date.now.addingTimeInterval(10 * 60)
                        continue
                    }
                    break
                }
                Self.restingUntil[model] = Date.now.addingTimeInterval(status == 429 ? 30 * 60 : 10 * 60)
            }
        }
        throw lastError
    }

    private func answer(model: String, system: String, message: String, schema: [String: Any], timeout: TimeInterval) async throws -> String {
        // Short coaching lines need little reasoning, and less of it keeps a spoken answer quick. A model that
        // rejects the setting is asked again without it.
        do {
            return try await generate(model: model, system: system, message: message, schema: schema, timeout: timeout,
                                      thinking: Self.lightThinking(for: model))
        } catch Failure.http(400, _) {}
        do {
            return try await generate(model: model, system: system, message: message, schema: schema, timeout: timeout)
        } catch Failure.http(400, _) {
            let written = String(decoding: try JSONSerialization.data(withJSONObject: schema), as: UTF8.self)
            return try await generate(model: model, system: system + "\n\nReply with only a JSON object matching this JSON Schema: " + written,
                                      message: message, schema: nil, timeout: timeout)
        }
    }

    /// The lightest reasoning setting for a model: a budget of zero for 2.x models, a low level for newer ones.
    private static func lightThinking(for model: String) -> [String: Any] {
        model.hasPrefix("gemini-2") ? ["thinkingBudget": 0] : ["thinkingLevel": "low"]
    }

    private func generate(model: String, system: String, message: String, schema: [String: Any]?, timeout: TimeInterval,
                          thinking: [String: Any]? = nil) async throws -> String {
        guard let url = URL(string: "\(GeminiSpeech.baseURL)/models/\(model):generateContent") else { throw Failure.empty }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        var config: [String: Any] = ["responseMimeType": "application/json"]
        if let schema { config["responseJsonSchema"] = schema }
        if let thinking { config["thinkingConfig"] = thinking }
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": message]]]],
            "generationConfig": config,
        ])
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let body = String(decoding: data.prefix(400), as: UTF8.self)
            Self.log.error("Gemini text failed with status \(status): \(body, privacy: .public)")
            throw Failure.http(status, body)
        }
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let candidates = object["candidates"] as? [[String: Any]],
              let parts = (candidates.first?["content"] as? [String: Any])?["parts"] as? [[String: Any]] else {
            throw Failure.empty
        }
        // Thought summaries, when a model sends them, are marked and skipped.
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        guard !text.isEmpty else { throw Failure.empty }
        return text
    }

    /// Gemini's Flash text models, best first: the one that last answered, then the rest by version, newest first.
    /// Found once from the API's model list.
    private static func textModels(key: String) async -> [String] {
        var ranked: [String] = []
        if let url = URL(string: "\(GeminiSpeech.baseURL)/models?pageSize=1000") {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
            if let cached = Self.cachedModels {
                ranked = cached
            } else if let (data, response) = try? await URLSession.shared.data(for: request),
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let models = object["models"] as? [[String: Any]] {
                let excluded = ["tts", "image", "live", "audio", "embedding", "thinking", "exp", "native", "robotics"]
                ranked = models
                    .filter { ($0["supportedGenerationMethods"] as? [String])?.contains("generateContent") ?? true }
                    .compactMap { ($0["name"] as? String)?.replacingOccurrences(of: "models/", with: "") }
                    .filter { name in name.hasPrefix("gemini-") && name.contains("flash") && !excluded.contains { name.contains($0) } }
                    .sorted { rank($0) > rank($1) }
                Self.cachedModels = ranked
                GeminiSpeech.record("text models to try: \(ranked.prefix(6).joined(separator: ", "))")
            }
        }
        if ranked.isEmpty { ranked = [fallbackModel] }
        if let worked = UserDefaults.standard.string(forKey: modelDefaultsKey), ranked.contains(worked) {
            ranked.removeAll { $0 == worked }
            ranked.insert(worked, at: 0)
        }
        return ranked
    }

    nonisolated(unsafe) private static var cachedModels: [String]?
    /// Models skipped until the time given, after being busy, out of quota or too slow.
    nonisolated(unsafe) private static var restingUntil: [String: Date] = [:]

    /// Prefers higher version numbers, then released models over previews.
    private static func rank(_ name: String) -> Double {
        let version = name.split(separator: "-").compactMap { Double($0) }.first ?? 0
        // Lite models are a fallback for when the full ones are busy.
        return version * 10 + (name.contains("preview") ? 0 : 1) - (name.contains("lite") ? 100 : 0)
    }
}

/// Gemini writes the coach's words for a brief, with the same instructions Claude gets.
struct GeminiBrain: CoachBrain {
    let client: GeminiClient
    /// Whether a joke is welcome this time, and the coach's recent lines.
    var cues = ""

    var name: String { "Gemini" }

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        let system = PromptBuilder.instructions(learningNotation: brief.notation) + "\n\n" + CoachMoveChoice.personality
        var message = PromptBuilder.userMessage(for: brief)
        if !cues.isEmpty { message += "\n" + cues }
        // A comment during the game is only worth waiting for briefly; the built-in coach covers a slow one.
        let text = try await client.structured(system: system, message: message,
                                               schema: CoachReply.jsonSchema(refIDs: brief.refs.map(\.id)), timeout: 8)
        return try JSONDecoder().decode(CoachReply.self, from: Data(text.utf8))
    }
}
