import Foundation

/// How talkative the coach is.
public enum Verbosity: String, Codable, Sendable, CaseIterable {
    case quiet
    case normal
    case chatty
}

/// What the coach has already talked about in the current game.
public struct CoachMemory: Sendable {
    public private(set) var topicPlies: [String: Int] = [:]
    public private(set) var lastUnpromptedPly: Int?

    public init() {}

    /// Strategy topics not to raise at `ply`: every idea already explained this game, and all of them while the
    /// last one is too recent.
    public func strategyTopicsToAvoid(at ply: Int, verbosity: Verbosity) -> Set<String> {
        var avoid = Set(topicPlies.keys.filter { $0.hasPrefix("strategy:") })
        let gap = verbosity == .chatty ? 4 : 8
        if verbosity == .quiet || (plies(since: "strategy", at: ply) ?? Int.max) < gap {
            avoid.insert("strategy")
        }
        return avoid
    }

    /// Plies since `topic` (or a topic family such as "threat") was last mentioned, or nil if it never was.
    public func plies(since topic: String, at ply: Int) -> Int? {
        topicPlies[topic].map { ply - $0 }
    }

    /// Whether the coach spoke unprompted fewer than `plies` half-moves ago.
    public func spoke(within plies: Int, of ply: Int) -> Bool {
        lastUnpromptedPly.map { ply - $0 < plies } ?? false
    }

    public mutating func record(topic: String?, ply: Int, unprompted: Bool) {
        if let topic {
            topicPlies[topic] = ply
            if let family = topic.split(separator: ":").first, family.count < topic.count {
                topicPlies[String(family)] = ply
            }
        }
        if unprompted { lastUnpromptedPly = ply }
    }
}

public enum SpeechDecision: String, Sendable {
    case silent
    case speak
    /// Speak, but only as a one-line reminder, because the topic came up recently.
    case remind
}

/// Decides when the coach speaks without being asked. Errors and real threats come first; in quiet stretches the
/// coach praises good moves with a reason, explains the opponent's moves, and brings up principles, without
/// repeating a topic it raised recently.
public struct CoachPolicy: Sendable {
    public var verbosity: Verbosity

    public init(verbosity: Verbosity) {
        self.verbosity = verbosity
    }

    public func decide(_ brief: CoachBrief, memory: CoachMemory, ply: Int) -> SpeechDecision {
        let decision: SpeechDecision
        switch brief.kind {
        case .hint, .question, .gameStart, .gameOver:
            return .speak
        case .playerMove:
            decision = decidePlayerMove(brief, memory: memory, ply: ply)
        case .opponentMove:
            decision = decideOpponentMove(brief, memory: memory, ply: ply)
        }
        // A coach at the board doesn't talk on every move: comments are spaced out, unless the moment matters.
        if decision != .silent, !Self.matters(brief), memory.spoke(within: paceGap, of: ply) { return .silent }
        return decision
    }

    /// Half-moves to wait after an unprompted comment before the next one about something that isn't urgent.
    var paceGap: Int {
        switch verbosity {
        case .quiet: 5
        case .normal: 3
        case .chatty: 2
        }
    }

    /// Blunders, serious threats and real finds are worth a word even right after another comment.
    static func matters(_ brief: CoachBrief) -> Bool {
        brief.quality == .blunder || brief.severity >= 4 || brief.topic == "praise:only_move" || brief.topic == "praise:tactic"
    }

    func decidePlayerMove(_ brief: CoachBrief, memory: CoachMemory, ply: Int) -> SpeechDecision {
        guard brief.isConcrete, let topic = brief.topic else { return .silent }
        let since = memory.plies(since: topic, at: ply) ?? Int.max

        if topic.hasPrefix("praise") {
            let sincePraise = memory.plies(since: "praise", at: ply) ?? Int.max
            // A great find or a winning tactic is worth a word even in a quiet stretch, but not on every move.
            if topic == "praise:only_move" || topic == "praise:tactic" {
                return sincePraise < 4 ? .silent : .speak
            }
            guard verbosity != .quiet else { return .silent }
            let familyGap = verbosity == .chatty ? 3 : 5
            if sincePraise < familyGap { return .silent }
            // The plain "top choice" praise is the most common, so it comes less often than praise with a reason.
            if topic == "praise:best", sincePraise < familyGap * 2 { return .silent }
            return since < 10 ? .silent : .speak
        }

        switch brief.quality {
        case .blunder?:
            return since < 8 ? .remind : .speak
        case .mistake?:
            guard verbosity != .quiet else { return .silent }
            return since < 10 ? .silent : .speak
        case .inaccuracy?:
            guard verbosity == .chatty else { return .silent }
            return since < 12 ? .silent : .speak
        default:
            return .silent
        }
    }

    func decideOpponentMove(_ brief: CoachBrief, memory: CoachMemory, ply: Int) -> SpeechDecision {
        guard brief.isConcrete, let topic = brief.topic else { return .silent }
        let repeatGap = topic.hasPrefix("principle") || topic.hasPrefix("strategy") ? 1000 : (topic.hasPrefix("opponent_idea") ? 0 : 6)
        if let since = memory.plies(since: topic, at: ply), since < repeatGap { return .silent }

        if topic.hasPrefix("strategy") {
            switch verbosity {
            case .quiet: return .silent
            case .normal: return memory.spoke(within: 4, of: ply) ? .silent : .speak
            case .chatty: return memory.spoke(within: 2, of: ply) ? .silent : .speak
            }
        }

        if topic.hasPrefix("threat") {
            if topic == "threat_mate", let since = memory.plies(since: "threat_mate", at: ply), since < 8 { return .silent }
            if brief.severity < 4, let since = memory.plies(since: "threat", at: ply), since < 3 { return .silent }
        }

        if brief.severity >= 2 {
            switch verbosity {
            case .quiet: return brief.severity >= 4 ? .speak : .silent
            case .normal: return brief.severity >= 3 ? .speak : .silent
            case .chatty: return .speak
            }
        }

        switch verbosity {
        case .quiet: return .silent
        case .normal: return memory.spoke(within: 6, of: ply) ? .silent : .speak
        case .chatty: return memory.spoke(within: 3, of: ply) ? .silent : .speak
        }
    }
}
