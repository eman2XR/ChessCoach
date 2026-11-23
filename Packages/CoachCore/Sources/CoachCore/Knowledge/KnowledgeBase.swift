import Foundation

/// Plans and pitfalls for an opening family.
public struct OpeningIdeas: Codable, Sendable, Hashable {
    public var family: String
    /// Other names that appear in opening names, for example "Russian Game" for the Petrov.
    public var aliases: [String]
    public var whitePlans: [String]
    public var blackPlans: [String]
    public var pitfalls: [String]
}

/// A general principle the coach can cite.
public struct Principle: Codable, Sendable, Hashable {
    public var id: String
    /// "opening", "middlegame", "endgame" or "any".
    public var phase: String
    public var title: String
    public var text: String
    public var tags: [String]
}

/// Explains a tactical motif and how to spot it.
public struct MotifGuide: Codable, Sendable, Hashable {
    public var kind: MotifKind
    public var name: String
    public var definition: String
    public var howToSpot: String
}

/// Key ideas for an endgame type.
public struct EndgameGuide: Codable, Sendable, Hashable {
    public var type: EndgameType
    public var name: String
    public var keyIdeas: [String]
}

/// Curated chess knowledge bundled with CoachCore.
public final class KnowledgeBase: Sendable {
    public let openings: [OpeningIdeas]
    public let principles: [Principle]
    public let motifs: [MotifGuide]
    public let endgames: [EndgameGuide]

    public init(openings: [OpeningIdeas], principles: [Principle], motifs: [MotifGuide], endgames: [EndgameGuide]) {
        self.openings = openings
        self.principles = principles
        self.motifs = motifs
        self.endgames = endgames
    }

    public static let empty = KnowledgeBase(openings: [], principles: [], motifs: [], endgames: [])

    public static func loadBundled() throws -> KnowledgeBase {
        func decode<T: Decodable>(_ name: String) throws -> T {
            guard let url = CoachCoreBundle.bundle.url(forResource: name, withExtension: "json", subdirectory: "Knowledge") else {
                throw CocoaError(.fileNoSuchFile)
            }
            return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
        }
        return KnowledgeBase(
            openings: try decode("openings"),
            principles: try decode("principles"),
            motifs: try decode("motifs"),
            endgames: try decode("endgames")
        )
    }

    /// Ideas for the most specific family or alias contained in an opening name.
    public func ideas(forOpeningNamed name: String) -> OpeningIdeas? {
        var best: (ideas: OpeningIdeas, end: Int)?
        for ideas in openings {
            for term in [ideas.family] + ideas.aliases {
                guard let range = name.range(of: term, options: [.caseInsensitive, .diacriticInsensitive]) else { continue }
                let end = name.distance(from: name.startIndex, to: range.upperBound)
                if end > (best?.end ?? -1) {
                    best = (ideas, end)
                }
            }
        }
        return best?.ideas
    }

    /// Principles sharing a tag with `tags`, in the order they appear in the knowledge file.
    public func principles(tagged tags: Set<String>, phase: GamePhase? = nil, limit: Int = 3) -> [Principle] {
        let matching = principles.filter { principle in
            guard !tags.isDisjoint(with: principle.tags) else { return false }
            guard let phase else { return true }
            return principle.phase == "any" || principle.phase == phase.rawValue
        }
        return Array(matching.prefix(limit))
    }

    public func guide(for kind: MotifKind) -> MotifGuide? {
        motifs.first { $0.kind == kind }
    }

    public func guide(for type: EndgameType) -> EndgameGuide? {
        endgames.first { $0.type == type }
    }
}
