import Foundation

/// Rewrites coaching text for a coach who is also the student's opponent: "your opponent's knight" becomes
/// "my knight", and pieces named by color become "my" or "your". The live voice copies the wording of the facts it
/// is given, so the facts must already speak from its seat.
public enum PerspectiveRewriter {
    /// Rewrites facts for the voice with explicit owners and no pronouns: "your opponent's knight" and "Black's
    /// knight" (when the coach plays Black) become "the coach's knight", "your bishop" becomes "the student's bishop".
    /// Facts reach the model as system messages, where "my" and "your" are ambiguous; the model turns these labels
    /// into "my" and "your" when it speaks.
    public static func labeled(_ text: String, coach: Side) -> String {
        let student = coach.opponent
        let mine = coach.rawValue
        let theirs = student.rawValue
        let pieces = "(king|queen|rook|bishop|knight|pawn|pawns|rooks|bishops|knights)"
        let rules: [(String, String)] = [
            (#"\b[Aa]fter every move your opponent makes\b"#, "After every move the coach makes"),
            (#"\b[Yy]our opponent's\b"#, "the coach's"),
            (#"\b[Tt]he opponent's\b"#, "the coach's"),
            (#"\b[Yy]our opponent\b"#, "the coach"),
            (#"\b[Tt]he opponent\b"#, "the coach"),
            ("\\b[Tt]he \(mine) \(pieces)\\b", "the coach's $1"),
            ("\\b[Tt]he \(theirs) \(pieces)\\b", "the student's $1"),
            ("\\b\(mine.capitalized)'s\\b", "the coach's"),
            ("\\b\(mine)'s\\b", "the coach's"),
            ("\\b\(theirs.capitalized)'s\\b", "the student's"),
            ("\\b\(theirs)'s\\b", "the student's"),
            ("\\b[Yy]our \(pieces)\\b", "the student's $1"),
            ("\\b[Yy]our own \(pieces)\\b", "the student's own $1"),
            ("\\b[Yy]our pieces\\b", "the student's pieces"),
            // A side named as a player: "White can now force checkmate".
            ("\\b\(mine.capitalized) (can|could|is|threatens|wants|has|will)\\b", "the coach $1"),
            ("\\b\(theirs.capitalized) (can|could|is|threatens|wants|has|will)\\b", "the student $1"),
            ("\\b[Yy]our king's\\b", "the student's king's"),
        ]
        var result = text
        for (pattern, replacement) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: replacement)
        }
        if let regex = try? NSRegularExpression(pattern: #"(^|[.!?]\s+)the "#) {
            for match in regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed() {
                guard let range = Range(match.range, in: result) else { continue }
                result.replaceSubrange(range, with: result[range].replacingOccurrences(of: "the ", with: "The "))
            }
        }
        return result
    }

    /// For a game against someone other than the coach: "your opponent" becomes their name.
    public static func named(_ text: String, opponent name: String) -> String {
        text.replacingOccurrences(of: #"\b[Yy]our opponent's\b"#, with: "\(name)'s", options: .regularExpression)
            .replacingOccurrences(of: #"\b[Yy]our opponent\b"#, with: name, options: .regularExpression)
    }

    public static func firstPerson(_ text: String, coach: Side) -> String {
        let student = coach.opponent
        let mine = coach.rawValue
        let theirs = student.rawValue
        let rules: [(String, String)] = [
            (#"\b[Aa]fter every move your opponent makes\b"#, "After every move I make"),
            (#"\byour opponent makes\b"#, "I make"),
            (#"\byour opponent moves first\b"#, "I move first"),
            (#"\byour opponent doesn't\b"#, "I don't"),
            (#"\byour opponent can\b"#, "I can"),
            (#"\byour opponent could\b"#, "I could"),
            (#"\byour opponent threatens\b"#, "I threaten"),
            (#"\byour opponent wants\b"#, "I want"),
            (#"\byour opponent has\b"#, "I have"),
            (#"\byour opponent is\b"#, "I am"),
            (#"\byour opponent (won|played|will|would|took|had|got|gave|lost)\b"#, "I $1"),
            // A verb after "your opponent" changes with it: "your opponent takes" becomes "I take".
            (#"\byour opponent (go|push|miss|reach|watch|catch|fix)es\b"#, "I $1"),
            (#"\byour opponent tries\b"#, "I try"),
            (#"\byour opponent (take|win|play|get|give|lose|need|keep|attack|capture|answer|reply|castle|see|find|use|put|bring|start|leave|trade|move|defend|guard|grab|land|pin|fork|check|mate|hit|chase|trap|offer|sacrifice|threaten)s\b"#, "I $1"),
            (#"\b[Yy]our opponent's\b"#, "my"),
            (#"\b[Tt]he opponent's\b"#, "my"),
            (#"\byour opponent\b"#, "me"),
            (#"\bthe opponent\b"#, "me"),
            // The coach's side named as a player.
            ("\\b\(mine.capitalized) is threatening ([^.!?]*?) with their\\b", "I'm threatening $1 with my"),
            ("\\b\(mine.capitalized) threatens ([^.!?]*?) with their\\b", "I threaten $1 with my"),
            ("\\b\(mine.capitalized) is threatening\\b", "I'm threatening"),
            ("\\b\(mine.capitalized) threatens\\b", "I threaten"),
            ("\\b\(mine.capitalized) wants\\b", "I want"),
            ("\\b\(mine.capitalized) can\\b", "I can"),
            // Pieces named by color.
            ("\\b[Tt]he \(mine) (king|queen|rook|bishop|knight|pawn)", "my $1"),
            ("\\b[Tt]he \(theirs) (king|queen|rook|bishop|knight|pawn)", "your $1"),
            ("\\b\(mine.capitalized)'s\\b", "my"),
            ("\\b\(mine)'s\\b", "my"),
            ("\\b\(theirs.capitalized)'s\\b", "your"),
            ("\\b\(theirs)'s\\b", "your"),
        ]
        var result = text
        for (pattern, replacement) in rules {
            guard let regex = try? NSRegularExpression(pattern: pattern) else { continue }
            result = regex.stringByReplacingMatches(in: result, range: NSRange(result.startIndex..., in: result), withTemplate: replacement)
        }
        // A sentence that now starts with "my" or "your" needs a capital.
        if let regex = try? NSRegularExpression(pattern: #"(^|[.!?]\s+)(my|your|me) "#) {
            let matches = regex.matches(in: result, range: NSRange(result.startIndex..., in: result)).reversed()
            for match in matches {
                guard let range = Range(match.range(at: 2), in: result) else { continue }
                result.replaceSubrange(range, with: result[range].prefix(1).uppercased() + result[range].dropFirst())
            }
        }
        return result
    }
}
