import ChessKit
import Foundation

/// A named opening.
public struct OpeningInfo: Codable, Sendable, Hashable {
    public var eco: String
    public var name: String
    /// Number of plies in the defining line.
    public var ply: Int

    public init(eco: String, name: String, ply: Int) {
        self.eco = eco
        self.name = name
        self.ply = ply
    }

    /// The family name before any colon, for example "Sicilian Defense".
    public var family: String {
        String(name.split(separator: ":").first ?? Substring(name)).trimmingCharacters(in: .whitespaces)
    }
}

/// Maps positions to opening names so that transpositions are recognised.
public final class OpeningBook: Sendable {
    private let entries: [String: OpeningInfo]

    public init(entries: [String: OpeningInfo]) {
        self.entries = entries
    }

    public var count: Int { entries.count }

    /// Lookup key made of piece placement, side to move and castling rights.
    public static func key(forFEN fen: String) -> String {
        fen.split(separator: " ").prefix(3).joined(separator: " ")
    }

    public func opening(forFEN fen: String) -> OpeningInfo? {
        entries[Self.key(forFEN: fen)]
    }

    /// The deepest named opening along a game, given the FEN of every position from the start.
    public func latestOpening(along fens: [String]) -> OpeningInfo? {
        for fen in fens.reversed() {
            if let info = opening(forFEN: fen) { return info }
        }
        return nil
    }

    /// Loads TSV files in the lichess chess-openings format: eco, name and pgn columns with a header row.
    public static func load(tsvFiles: [URL]) throws -> OpeningBook {
        var entries: [String: OpeningInfo] = [:]
        for url in tsvFiles {
            let text = try String(contentsOf: url, encoding: .utf8)
            for line in text.split(separator: "\n").dropFirst() {
                let columns = line.split(separator: "\t", omittingEmptySubsequences: false)
                guard columns.count >= 3 else { continue }
                let sanMoves = columns[2].split(separator: " ").filter { !$0.hasSuffix(".") }
                var board = Board()
                var ply = 0
                var complete = true
                for san in sanMoves {
                    guard let move = Move(san: String(san), position: board.position),
                          board.move(pieceAt: move.start, to: move.end) != nil
                    else {
                        complete = false
                        break
                    }
                    if case .promotion(let pending) = board.state {
                        board.completePromotion(of: pending, to: move.promotedPiece?.kind ?? .queen)
                    }
                    ply += 1
                }
                guard complete else { continue }
                let key = key(forFEN: board.position.fen)
                if entries[key] == nil {
                    entries[key] = OpeningInfo(eco: String(columns[0]), name: String(columns[1]), ply: ply)
                }
            }
        }
        return OpeningBook(entries: entries)
    }

    /// Loads the opening files bundled with CoachCore, preferring the precomputed position index.
    public static func loadBundled() throws -> OpeningBook {
        if let indexURL = CoachCoreBundle.bundle.url(forResource: "index", withExtension: "json", subdirectory: "Openings") {
            return try load(indexData: Data(contentsOf: indexURL))
        }
        let urls = ["a", "b", "c", "d", "e"].compactMap {
            CoachCoreBundle.bundle.url(forResource: $0, withExtension: "tsv", subdirectory: "Openings")
        }
        guard urls.count == 5 else { throw CocoaError(.fileNoSuchFile) }
        return try load(tsvFiles: urls)
    }

    /// URLs of the bundled TSV files.
    public static func bundledTSVFiles() -> [URL] {
        ["a", "b", "c", "d", "e"].compactMap {
            CoachCoreBundle.bundle.url(forResource: $0, withExtension: "tsv", subdirectory: "Openings")
        }
    }

    /// The position index as JSON, keyed by `key(forFEN:)`.
    public func indexData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(entries)
    }

    public static func load(indexData: Data) throws -> OpeningBook {
        OpeningBook(entries: try JSONDecoder().decode([String: OpeningInfo].self, from: indexData))
    }
}
