import Foundation

/// Rewrites coaching text for a coach who is also the student's opponent: "your opponent's knight" becomes
/// "my knight", and pieces named by color become "my" or "your". The live voice copies the wording of the facts it
/// is given, so the facts must already speak from its seat.
public enum PerspectiveRewriter {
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
            (#"\b[Yy]our opponent's\b"#, "my"),
            (#"\b[Tt]he opponent's\b"#, "my"),
            (#"\byour opponent\b"#, "me"),
            (#"\bthe opponent\b"#, "me"),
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
