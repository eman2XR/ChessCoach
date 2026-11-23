import Foundation

/// One game from a PGN file: its header tags, its moves in SAN, and the clock after each move when recorded.
public struct PGNGame: Sendable, Hashable {
    public var headers: [String: String]
    public var sanMoves: [String]
    /// Seconds left on the mover's clock after each move, from `[%clk h:mm:ss]` comments.
    public var clocks: [Double?]
}

/// Reads PGN as exported by chess.com and lichess: tags, moves, comments with clock times, and variations,
/// which are skipped.
public enum PGNParser {
    public static func parse(_ text: String) -> [PGNGame] {
        var games: [PGNGame] = []
        var headers: [String: String] = [:]
        var movetext = ""
        var inMoves = false

        func finish() {
            if !headers.isEmpty || !movetext.isEmpty {
                let (moves, clocks) = parseMovetext(movetext)
                if !moves.isEmpty { games.append(PGNGame(headers: headers, sanMoves: moves, clocks: clocks)) }
            }
            headers = [:]
            movetext = ""
            inMoves = false
        }

        for rawLine in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("[") && line.hasSuffix("]") && !line.hasPrefix("[%") {
                if inMoves { finish() }
                if let tag = parseTag(line) { headers[tag.key] = tag.value }
            } else if !line.isEmpty {
                inMoves = true
                movetext += line + " "
            }
        }
        finish()
        return games
    }

    static func parseTag(_ line: String) -> (key: String, value: String)? {
        let inner = line.dropFirst().dropLast()
        guard let space = inner.firstIndex(of: " ") else { return nil }
        let key = String(inner[..<space])
        let value = inner[inner.index(after: space)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        return (key, value)
    }

    static func parseMovetext(_ text: String) -> ([String], [Double?]) {
        var moves: [String] = []
        var clocks: [Double?] = []
        var token = ""
        var depth = 0
        var comment: String?

        func flush() {
            defer { token = "" }
            guard depth == 0, !token.isEmpty else { return }
            var move = token
            if let dot = move.lastIndex(of: ".") { move = String(move[move.index(after: dot)...]) }
            move = move.trimmingCharacters(in: CharacterSet(charactersIn: "!?"))
            guard !move.isEmpty, !move.hasPrefix("$"), !["1-0", "0-1", "1/2-1/2", "*"].contains(move) else { return }
            moves.append(move)
            clocks.append(nil)
        }

        for character in text {
            if var open = comment {
                if character == "}" {
                    if depth == 0, !clocks.isEmpty, let seconds = clockSeconds(in: open) { clocks[clocks.count - 1] = seconds }
                    comment = nil
                } else {
                    open.append(character)
                    comment = open
                }
                continue
            }
            switch character {
            case "{":
                flush()
                comment = ""
            case "(":
                flush()
                depth += 1
            case ")":
                flush()
                depth = max(0, depth - 1)
            case " ", "\t", "\r":
                flush()
            default:
                token.append(character)
            }
        }
        flush()
        return (moves, clocks)
    }

    /// Seconds in a `[%clk 0:09:58.3]` command.
    static func clockSeconds(in comment: String) -> Double? {
        guard let range = comment.range(of: "[%clk ") else { return nil }
        let rest = comment[range.upperBound...]
        guard let end = rest.firstIndex(of: "]") else { return nil }
        let parts = rest[..<end].split(separator: ":").compactMap { Double($0) }
        guard !parts.isEmpty else { return nil }
        return parts.reduce(0) { $0 * 60 + $1 }
    }
}
