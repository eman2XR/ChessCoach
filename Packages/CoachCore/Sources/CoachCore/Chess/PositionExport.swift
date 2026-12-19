import Foundation

/// A single position written as PGN, so it can be pasted into notes or opened in any chess program.
public enum PositionExport {
    /// A PGN game that starts from `fen`, with the answer as its only move when one is known. `title` and `note`
    /// become the event name and a comment.
    public static func pgn(fen: String, title: String, date: Date, solutionUCI: String? = nil, note: String? = nil,
                           explanation: String? = nil) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy.MM.dd"
        var lines = [
            "[Event \"\(tagValue(title))\"]",
            "[Site \"Real Chess\"]",
            "[Date \"\(formatter.string(from: date))\"]",
            "[White \"?\"]",
            "[Black \"?\"]",
            "[Result \"*\"]",
            "[SetUp \"1\"]",
            "[FEN \"\(fen)\"]",
            "",
        ]
        var movetext: [String] = []
        if let note, !note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            movetext.append("{ \(comment(note)) }")
        }
        if let uci = solutionUCI, let san = SANFormatter.san(for: uci, from: fen) {
            let fields = fen.split(separator: " ")
            let number = fields.count > 5 ? Int(fields[5]) ?? 1 : 1
            let whiteToMove = fields.count > 1 ? fields[1] == "w" : true
            movetext.append(whiteToMove ? "\(number). \(san)" : "\(number)... \(san)")
            if let explanation, !explanation.isEmpty {
                movetext.append("{ \(comment(explanation)) }")
            }
        }
        movetext.append("*")
        lines.append(movetext.joined(separator: " "))
        return lines.joined(separator: "\n") + "\n"
    }

    /// Text safe inside a PGN tag, which ends at a quote.
    static func tagValue(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "").replacingOccurrences(of: "\"", with: "'")
    }

    /// Text safe inside a PGN comment, which ends at a closing brace.
    static func comment(_ text: String) -> String {
        text.replacingOccurrences(of: "}", with: ")").replacingOccurrences(of: "{", with: "(")
            .replacingOccurrences(of: "\n", with: " ")
    }
}
