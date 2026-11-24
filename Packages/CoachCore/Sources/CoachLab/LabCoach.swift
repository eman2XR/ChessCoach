import CoachCore
import Foundation

/// Mirrors the app's coach session: policy, memory, reply source and verification.
final class LabCoach {
    struct Outcome {
        var decision: SpeechDecision
        var brief: CoachBrief
        var reply: CoachReply?
        var source: String
        /// Why a model reply was discarded, if one was.
        var discarded: [String]
    }

    private var memory = CoachMemory()
    /// The strategy idea the lesson is about.
    var focus: String?
    private(set) var recent: [String] = []
    private var variant = 0
    private let policy: CoachPolicy
    private let llm: LabLLM?
    private let notation: Bool

    init(verbosity: Verbosity, llm: LabLLM?, notation: Bool) {
        policy = CoachPolicy(verbosity: verbosity)
        self.llm = llm
        self.notation = notation
    }

    func handle(_ moment: CoachMoment, ply: Int, unprompted: Bool) async -> Outcome {
        let avoid = memory.strategyTopicsToAvoid(at: ply, verbosity: policy.verbosity)
        var brief = BriefBuilder.build(from: moment, recentLines: recent, notation: notation, focus: focus, avoid: avoid)
        let decision = unprompted ? policy.decide(brief, memory: memory, ply: ply) : .speak
        guard decision != .silent else {
            return Outcome(decision: decision, brief: brief, reply: nil, source: "", discarded: [])
        }
        brief.isReminder = decision == .remind

        var discarded: [String] = []
        var reply: CoachReply?
        var source = "Built-in coach"
        if let llm {
            do {
                var candidate = try await llm.reply(to: brief)
                candidate.say = PromptBuilder.cleaned(candidate.say)
                let problems = ReplyVerifier.problems(with: candidate, for: brief)
                if problems.isEmpty {
                    reply = candidate
                    source = llm.name
                } else {
                    discarded = problems + ["\"\(candidate.say)\""]
                }
            } catch {
                discarded = ["\(error)"]
            }
        }
        var final = reply ?? PlainCoach.reply(for: brief, variant: variant)
        final.say = PerspectiveRewriter.firstPerson(final.say, coach: moment.playerSide.opponent)
        variant += 1
        memory.record(topic: brief.topic, ply: ply, unprompted: unprompted)
        recent.append(final.say)
        if recent.count > 3 { recent.removeFirst() }
        return Outcome(decision: decision, brief: brief, reply: final, source: source, discarded: discarded)
    }
}

enum LabError: Error, CustomStringConvertible {
    case http(Int, String)
    case noText

    var description: String {
        switch self {
        case .http(let status, let body): "HTTP \(status): \(body)"
        case .noText: "the response had no text"
        }
    }
}

/// Claude through the local Apple Claude Code proxy, which forwards to Floodgate.
final class LabLLM {
    let baseURL: URL
    let model: String
    private let headers: [String: String]
    private var token: String?

    var name: String { "Claude via Floodgate" }

    init(baseURL: URL, model: String, headers: [String: String]) {
        self.baseURL = baseURL
        self.model = model
        self.headers = headers
    }

    static func fromEnvironment(model: String?) -> LabLLM? {
        let environment = ProcessInfo.processInfo.environment
        guard let base = environment["ANTHROPIC_BASE_URL"], let url = URL(string: base) else { return nil }
        var headers: [String: String] = [:]
        for line in (environment["ANTHROPIC_CUSTOM_HEADERS"] ?? "").split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: ":", maxSplits: 1)
            guard parts.count == 2 else { continue }
            headers[parts[0].trimmingCharacters(in: .whitespaces)] = parts[1].trimmingCharacters(in: .whitespaces)
        }
        return LabLLM(baseURL: url, model: model ?? "claude-opus-5-5", headers: headers)
    }

    func reply(to brief: CoachBrief) async throws -> CoachReply {
        var request = URLRequest(url: baseURL.appendingPathComponent("v1/messages"))
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        if let token = currentToken() {
            request.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        }
        let body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": PromptBuilder.instructions(learningNotation: brief.notation),
            "messages": [["role": "user", "content": PromptBuilder.userMessage(for: brief)]],
            "output_config": [
                "effort": "low",
                "format": ["type": "json_schema", "schema": CoachReply.jsonSchema(refIDs: brief.refs.map(\.id))],
            ],
        ]
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else { throw LabError.http(status, String(decoding: data.prefix(300), as: UTF8.self)) }

        struct Response: Decodable {
            struct Block: Decodable {
                let type: String
                let text: String?
            }
            let content: [Block]
        }
        let decoded = try JSONDecoder().decode(Response.self, from: data)
        guard let text = decoded.content.first(where: { $0.type == "text" })?.text else { throw LabError.noText }
        return try JSONDecoder().decode(CoachReply.self, from: Data(text.utf8))
    }

    /// The Floodgate bearer token from Apple Claude Code's helper script, fetched once per run and never printed.
    private func currentToken() -> String? {
        if let token { return token }
        let script = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/apple/get-apple-token.sh")
        guard FileManager.default.isExecutableFile(atPath: script.path) else { return nil }
        let process = Process()
        let output = Pipe()
        process.executableURL = script
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        token = value.isEmpty ? nil : value
        return token
    }
}
