import Foundation

/// The captures that follow a move, told as what each side gives and gets. Used when the right move still loses
/// something, such as taking a piece while the queen is attacked, so the student hears why it is the best deal.
public struct ExchangeStory: Sendable, Equatable {
    /// The sentence to say, written with "your opponent's" for the other side.
    public var text: String
    /// The moves of the exchange, starting with the student's move.
    public var moves: [String]
    /// Material the student comes out with, in pawns: positive when they gain.
    public var balance: Int

    /// Tells the run of captures that starts with `line[0]`, played by the side to move in `fen`. Returns nil
    /// when the opponent takes nothing back, since there is no exchange to explain.
    public static func story(fen: String, line: [String], maxPlies: Int = 6) -> ExchangeStory? {
        guard var snapshot = Snapshot(fen: fen), let first = line.first else { return nil }
        let student = snapshot.sideToMove
        var gained: [PieceKind] = []
        var lost: [PieceKind] = []
        var replies: [String] = []
        var moves: [String] = []
        var lastCaptureSquare: Int?

        for (index, uci) in line.prefix(maxPlies).enumerated() {
            guard let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
                  let mover = snapshot[from], let next = snapshot.applying(uci: uci) else { break }
            guard let captured = snapshot[to] else {
                if index == 0 { return nil }
                break
            }
            let moverName = mover.side == student ? "your \(mover.kind.rawValue)" : "your opponent's \(mover.kind.rawValue)"
            if index > 0 {
                if to == lastCaptureSquare {
                    replies.append("\(moverName) takes it back")
                } else {
                    let victim = captured.side == student ? "your \(captured.kind.rawValue)" : "your opponent's \(captured.kind.rawValue)"
                    replies.append("\(moverName) takes \(victim)")
                }
            }
            if captured.side == student { lost.append(captured.kind) } else { gained.append(captured.kind) }
            lastCaptureSquare = to
            moves.append(uci)
            snapshot = next
        }
        guard moves.first == first, !lost.isEmpty, !replies.isEmpty else { return nil }

        let balance = gained.reduce(0) { $0 + $1.value } - lost.reduce(0) { $0 + $1.value }
        let got = PlainDescriber.list(gained.map { "a \($0.rawValue)" })
        let gave = PlainDescriber.list(lost.map { "your \($0.rawValue)" })
        let outcome: String
        if balance > 0 {
            outcome = "You get \(got) for \(gave), so you come out ahead."
        } else if balance == 0 {
            outcome = "You get \(got) for \(gave), an even trade."
        } else {
            outcome = "You get \(got) for \(gave). That's the best deal on the board, because nothing saves everything here."
        }
        let sequence = replies.joined(separator: ", then ")
        let text = sequence.prefix(1).uppercased() + sequence.dropFirst() + ". " + outcome
        return ExchangeStory(text: text, moves: moves, balance: balance)
    }
}
