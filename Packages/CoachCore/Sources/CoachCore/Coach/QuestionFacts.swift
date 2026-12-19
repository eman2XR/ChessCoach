import Foundation

/// Plain facts about a position for answering a question: which pieces are attacked or undefended, which are pinned,
/// and how a named square stands. Pieces are named "your knight on g5" for the student and "Black's bishop on c5"
/// for the other side, so the owner is never in doubt.
public struct BoardFacts: Sendable {
    public let snapshot: Snapshot
    public let student: Side

    public init(snapshot: Snapshot, student: Side) {
        self.snapshot = snapshot
        self.student = student
    }

    /// "your knight on g5" or "Black's bishop on c5"; the square name when it is empty.
    public func name(_ square: Int) -> String {
        guard let piece = snapshot[square] else { return Squares.name(square) }
        return "\(owner(piece.side)) \(piece.kind.rawValue) on \(Squares.name(square))"
    }

    func owner(_ side: Side) -> String {
        side == student ? "your" : "\(side.rawValue.capitalized)'s"
    }

    /// Pieces of the owner's side that guard the piece on `square`.
    public func defenders(of square: Int) -> [Int] {
        guard let piece = snapshot[square] else { return [] }
        return snapshot.attackers(of: square, by: piece.side)
    }

    /// Pieces of the other side that could really take the piece on `square`.
    public func attackers(of square: Int) -> [Int] {
        guard let piece = snapshot[square] else { return [] }
        return snapshot.legalAttackers(of: square, by: piece.side.opponent)
    }

    /// How the piece on `square` stands: who attacks it and who defends it.
    public func status(of square: Int) -> String? {
        guard let piece = snapshot[square], piece.kind != .king else { return nil }
        let attacking = attackers(of: square).map(name)
        let defending = defenders(of: square).map(name)
        var text = name(square).capitalizedFirst + " is "
        text += defending.isEmpty ? "not defended" : "defended by " + PlainDescriber.list(defending)
        text += attacking.isEmpty ? ", and nothing attacks it." : ", and attacked by " + PlainDescriber.list(attacking) + "."
        return text
    }

    /// Pieces that are attacked and either undefended or attacked by something cheaper, the student's first.
    public var threatenedPieces: [String] { threatenedPieces(skipping: []) }

    /// The same, leaving out squares already described.
    public func threatenedPieces(skipping: Set<Int>) -> [String] {
        let squares = snapshot.squares(of: student) + snapshot.squares(of: student.opponent)
        return squares.compactMap { square -> String? in
            guard !skipping.contains(square), let piece = snapshot[square], piece.kind != .king else { return nil }
            let attacking = attackers(of: square)
            guard !attacking.isEmpty else { return nil }
            let cheapest = attacking.compactMap { snapshot[$0]?.kind.value }.min() ?? 99
            let defended = !defenders(of: square).isEmpty
            guard !defended || cheapest < piece.kind.value else { return nil }
            let by = PlainDescriber.list(attacking.map(name))
            return defended
                ? "\(name(square).capitalizedFirst) is attacked by \(by), which is worth less, so defending it isn't enough."
                : "\(name(square).capitalizedFirst) is attacked by \(by) and nothing defends it."
        }
    }

    /// The student's pieces and pawns that nothing defends, attacked or not.
    public var undefendedPieces: [String] {
        snapshot.squares(of: student).compactMap { square in
            guard let piece = snapshot[square], piece.kind != .king, defenders(of: square).isEmpty else { return nil }
            return name(square)
        }
    }

    /// Every pin on the board: a piece that can't move without exposing a more valuable piece, or its king, behind it.
    public var pins: [String] {
        var result: [String] = []
        let directions: [(Int, Int, Bool)] = [(1, 0, false), (-1, 0, false), (0, 1, false), (0, -1, false),
                                              (1, 1, true), (1, -1, true), (-1, 1, true), (-1, -1, true)]
        for side in [student.opponent, student] {
            for from in snapshot.squares(of: side) {
                guard let slider = snapshot[from] else { continue }
                for (fileStep, rankStep, diagonal) in directions {
                    switch slider.kind {
                    case .queen: break
                    case .bishop where diagonal: break
                    case .rook where !diagonal: break
                    default: continue
                    }
                    var file = Squares.file(from) + fileStep
                    var rank = Squares.rank(from) + rankStep
                    var front: Int?
                    while (0..<8).contains(file), (0..<8).contains(rank) {
                        let square = rank * 8 + file
                        if let piece = snapshot[square] {
                            if piece.side == side { break }
                            if let pinned = front {
                                let frontValue = snapshot[pinned]?.kind.value ?? 0
                                if piece.kind == .king {
                                    result.append("\(name(pinned).capitalizedFirst) is pinned to \(owner(piece.side)) king by \(name(from)): it can't move at all.")
                                } else if piece.kind.value > frontValue, frontValue >= 3 || piece.kind.value >= 5 {
                                    result.append("\(name(pinned).capitalizedFirst) is pinned to \(name(square)) by \(name(from)): if it moves, \(name(square)) can be taken.")
                                }
                                break
                            }
                            front = square
                        }
                        file += fileStep
                        rank += rankStep
                    }
                }
            }
        }
        return result
    }

    /// Squares named in a question, such as "e4" or "e four", in the order they appear.
    public static func squares(in text: String) -> [Int] {
        let words = text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let numbers = ["one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8]
        var result: [Int] = []
        for (index, word) in words.enumerated() {
            var name: String?
            if word.count == 2, let file = word.first, ("a"..."h").contains(file), let rank = word.last?.wholeNumberValue,
               (1...8).contains(rank) {
                name = word
            } else if word.count == 1, ("a"..."h").contains(word), index + 1 < words.count {
                let next = words[index + 1]
                if let rank = Int(next) ?? numbers[next], (1...8).contains(rank) { name = "\(word)\(rank)" }
            }
            if let name, let square = Squares.parse(name), !result.contains(square) { result.append(square) }
        }
        return result
    }
}

/// Facts worked out for one spoken question, so an answer can rest on the board and the engine instead of guesses:
/// every move the question names, played out by the engine from each position it could mean; the squares and
/// pieces it names; what is attacked, undefended or pinned; and the opponent's threat.
public enum QuestionFacts {
    /// Asks the engine about a position: `multiPV` lines searched for about `movetimeMs`.
    public typealias Analyze = @Sendable (_ fen: String, _ multiPV: Int, _ movetimeMs: Int) async -> EngineAnalysis?

    /// A position the question could be about, with where it comes from, written to follow "In":
    /// "the position on the board now".
    public struct Position: Sendable {
        public var fen: String
        public var label: String
        /// A move from this position that is always played out, such as the student's last move or the move from
        /// their game, with how it is named: "your last move" or "the move you played in the game".
        public var move: (uci: String, label: String)?

        public init(fen: String, label: String, move: (uci: String, label: String)? = nil) {
            self.fen = fen
            self.label = label
            self.move = move
        }
    }

    static let pieceWords: [String: PieceKind] = [
        "queen": .queen, "rook": .rook, "bishop": .bishop, "knight": .knight, "night": .knight, "horse": .knight,
    ]

    /// Remembers searches, so a position asked about twice is searched once.
    actor Memo {
        let analyze: Analyze
        let scale: Double
        var results: [String: EngineAnalysis] = [:]

        init(analyze: @escaping Analyze, scale: Double) {
            self.analyze = analyze
            self.scale = scale
        }

        func run(_ fen: String, _ multiPV: Int, _ movetimeMs: Int) async -> EngineAnalysis? {
            let key = "\(multiPV) \(fen)"
            if let known = results[key] { return known }
            let found = await analyze(fen, multiPV, max(100, Int(Double(movetimeMs) * scale)))
            if let found { results[key] = found }
            return found
        }
    }

    /// The facts for `question`, the position on the board first in `positions`. `searchScale` shortens or
    /// lengthens every search: about half a second each at 1, so a question is answered within a few seconds.
    public static func lines(question: String, positions: [Position], student: Side, searchScale: Double = 1,
                             analyze: @escaping Analyze) async -> [String] {
        let memo = Memo(analyze: analyze, scale: searchScale)
        let analyze: Analyze = { fen, multiPV, movetime in await memo.run(fen, multiPV, movetime) }
        guard let now = positions.first, let board = Snapshot(fen: now.fen) else { return [] }
        let facts = BoardFacts(snapshot: board, student: student)
        var result: [String] = []

        // The moves a question is most often about: the student's last move and the move from their game.
        var checked = Set<String>()
        for position in positions {
            guard let move = position.move, checked.insert(position.fen + move.uci).inserted,
                  let fact = await moveFact(move.uci, in: position, student: student, analyze: analyze, named: move.label) else { continue }
            result.append(fact)
        }
        // Moves the question names, from every position where the side to move can play them, then captures it
        // asks about without a square ("why not trade bishops?").
        var named = 0
        for position in positions {
            let candidates = SpokenMoveParser.candidates(in: question, fen: position.fen).prefix(2)
                + SpokenMoveParser.namedCaptures(in: question, fen: position.fen).prefix(2)
            for candidate in candidates where named < 2 {
                guard checked.insert(position.fen + candidate.uci).inserted,
                      let fact = await moveFact(candidate.uci, in: position, student: student, analyze: analyze) else { continue }
                result.append(fact)
                named += 1
            }
        }
        // When the student is to move and only one move holds, that is worth saying plainly.
        if board.sideToMove == student, let only = await onlyMoveFact(fen: now.fen, student: student, analyze: analyze) {
            result.append(only)
        }

        // Squares named, and pieces named by kind.
        let lowered = question.lowercased()
        for square in BoardFacts.squares(in: question).prefix(3) {
            if let status = facts.status(of: square) { result.append(status) }
        }
        var described = Set(BoardFacts.squares(in: question).prefix(3))
        let words = Set(lowered.split { !$0.isLetter }.map(String.init))
        let kinds = Set(words.compactMap { pieceWords[$0.hasSuffix("s") ? String($0.dropLast()) : $0] })
        var byKind = 0
        for square in board.squares(of: student) + board.squares(of: student.opponent) where byKind < 3 {
            guard let piece = board[square], kinds.contains(piece.kind), !described.contains(square),
                  !facts.attackers(of: square).isEmpty || facts.defenders(of: square).isEmpty,
                  let status = facts.status(of: square) else { continue }
            result.append(status)
            described.insert(square)
            byKind += 1
        }

        // What is attacked, undefended or pinned.
        result += facts.threatenedPieces(skipping: described).prefix(4)
        if ["undefended", "unprotected", "unguarded", "defended", "protected", "guard", "hanging", "loose"].contains(where: lowered.contains) {
            let loose = facts.undefendedPieces
            result.append(loose.isEmpty ? "Every one of your pieces and pawns is defended."
                          : "Of your pieces and pawns, nothing defends " + PlainDescriber.list(loose) + ".")
        }
        let pins = facts.pins
        if pins.isEmpty {
            if lowered.contains("pin") { result.append("Nothing is pinned on the board right now.") }
        } else {
            result += pins.prefix(3)
        }

        // The opponent's threat, when it is the student's move.
        if board.sideToMove == student, let threat = await threatFact(fen: now.fen, student: student, analyze: analyze) {
            result.append(threat)
        }
        return result
    }

    /// What happens after `uci` in `position`: the engine's best answer, the captures that follow, and how the
    /// move compares with the best one there.
    static func moveFact(_ uci: String, in position: Position, student: Side, analyze: Analyze, named: String? = nil) async -> String? {
        guard let snapshot = Snapshot(fen: position.fen), let after = snapshot.applying(uci: uci),
              let san = SANFormatter.san(for: uci, from: position.fen) else { return nil }
        let mover = snapshot.sideToMove
        let words = SpokenNotation.speak(san: san)
        let who = mover == student ? "your move" : "\(mover.rawValue.capitalized)'s move"
        // One search at a time: an engine answers a single search at once.
        let best = await analyze(position.fen, 3, 500)
        let reply = await analyze(after.fen, 1, 500)
        var text = named.map { "\($0.capitalizedFirst), \(words) (\(san)) in \(position.label)" } ?? "In \(position.label), \(words) (\(san), \(who))"
        if let line = reply?.best, !line.moves.isEmpty {
            let replySAN = SANFormatter.san(for: Array(line.moves.prefix(6)), from: after.fen).joined(separator: " ")
            text += ": Stockfish's best answer is \(replySAN)."
            if let captures = captureStory(fen: after.fen, line: line.moves, student: student, includingFirst: (uci, snapshot)) {
                text += " " + captures
            } else if let story = LineStoryteller.story(fen: after.fen, uci: line.moves, score: line.score),
                      let words = BriefBuilder(notation: true).explanation(of: story, from: after.fen, student: student) {
                text += " " + words
            }
            let score = mover == student ? line.score.negated : line.score
            text += " Score after it: \(describe(score)) for you."
            if mover == student, let recapture = await skippedRecapture(after: after, line: line.moves, student: student, analyze: analyze) {
                text += " " + recapture
            }
        } else {
            text += after.isInCheck(after.sideToMove) ? ": it is checkmate." : ": it leaves no legal moves, a stalemate."
            return text
        }
        if let bestLine = best?.best, let bestMove = bestLine.moves.first {
            if bestMove == uci {
                text += " It is Stockfish's best move there."
            } else if let bestSAN = SANFormatter.san(for: bestMove, from: position.fen) {
                let bestScore = mover == student ? bestLine.score : bestLine.score.negated
                text += " Stockfish's best move there is \(SpokenNotation.speak(san: bestSAN)) (\(bestSAN)), scoring \(describe(bestScore)) for you."
            }
        }
        return text
    }

    /// The captures at the start of a line, in order, and what they add up to for the student, for example
    /// "Black's knight takes your bishop on c4, your queen takes back on c4, Black's queen takes your knight on g5:
    /// in all, you lose a knight." Nil when nothing is taken.
    static func captureStory(fen: String, line: [String], student: Side, includingFirst first: (uci: String, before: Snapshot)? = nil) -> String? {
        var steps: [String] = []
        var balance = 0
        var gained: [PieceKind] = []
        var lost: [PieceKind] = []
        func record(_ uci: String, in snapshot: Snapshot) -> Snapshot? {
            guard let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
                  let mover = snapshot[from], let next = snapshot.applying(uci: uci) else { return nil }
            let facts = BoardFacts(snapshot: snapshot, student: student)
            if let victim = snapshot[to], victim.side != mover.side {
                let moverName = facts.owner(mover.side) + " " + mover.kind.rawValue
                steps.append("\(moverName) takes \(facts.name(to))")
                balance += victim.side == student ? -victim.kind.value : victim.kind.value
                if victim.side == student { lost.append(victim.kind) } else { gained.append(victim.kind) }
            }
            return next
        }
        if let first, record(first.uci, in: first.before) == nil { return nil }
        guard var snapshot = Snapshot(fen: fen) else { return nil }
        for (index, uci) in line.prefix(8).enumerated() {
            let isCapture = Squares.parse(uci.dropFirst(2).prefix(2)).flatMap { snapshot[$0] } != nil
            // The story ends once the captures stop, after the first two moves.
            if index >= 2, !isCapture { break }
            guard let next = record(uci, in: snapshot) else { break }
            snapshot = next
        }
        guard !steps.isEmpty else { return nil }
        let named = { (kinds: [PieceKind]) in PlainDescriber.list(kinds.map { "a \($0.rawValue)" }) }
        let outcome: String
        switch (gained.isEmpty, lost.isEmpty) {
        case (false, false):
            let deal = "you get \(named(gained)) for \(named(lost).replacingOccurrences(of: "a ", with: "your "))"
            outcome = deal + (balance == 0 ? ", an even trade" : balance > 0 ? ", so you come out ahead" : ", so you come out behind")
        case (false, true): outcome = "you win \(named(gained))"
        case (true, false): outcome = "you lose \(named(lost).replacingOccurrences(of: "a ", with: "your "))"
        case (true, true): outcome = "nothing is taken"
        }
        return steps.joined(separator: ", then ").capitalizedFirst + ": in all, \(outcome)."
    }

    /// When the engine's answer takes one of the student's pieces and its line doesn't take back, what taking back
    /// would run into, since "why not just take back?" is the next question.
    static func skippedRecapture(after: Snapshot, line: [String], student: Side, analyze: Analyze) async -> String? {
        guard line.count >= 2, let to = Squares.parse(line[0].dropFirst(2).prefix(2)), after[to]?.side == student,
              let afterCapture = after.applying(uci: line[0]),
              Squares.parse(line[1].dropFirst(2).prefix(2)) != to else { return nil }
        let takers = afterCapture.legalAttackers(of: to, by: student).sorted {
            (afterCapture[$0]?.kind.tradeValue ?? 99) < (afterCapture[$1]?.kind.tradeValue ?? 99)
        }
        guard let from = takers.first else { return nil }
        let uci = Squares.name(from) + Squares.name(to)
        guard let san = SANFormatter.san(for: uci, from: afterCapture.fen), let taken = afterCapture.applying(uci: uci),
              let reply = await analyze(taken.fen, 1, 400)?.best, !reply.moves.isEmpty else { return nil }
        let replySAN = SANFormatter.san(for: Array(reply.moves.prefix(4)), from: taken.fen).joined(separator: " ")
        var text = "If you take back with \(SpokenNotation.speak(san: san)) (\(san)), Stockfish answers \(replySAN)"
        if let captures = captureStory(fen: taken.fen, line: reply.moves, student: student) { text += ": " + captures.lowercasedFirst }
        else { text += "." }
        return text + " Score: \(describe(reply.score.negated)) for you."
    }

    /// When one move is far better than every other, which is what "is there anything I can do?" asks.
    static func onlyMoveFact(fen: String, student: Side, analyze: Analyze) async -> String? {
        guard let lines = await analyze(fen, 3, 500)?.lines, lines.count >= 2, let bestMove = lines[0].moves.first,
              let bestSAN = SANFormatter.san(for: bestMove, from: fen) else { return nil }
        let best = WinProbability.forSideToMove(lines[0].score)
        let second = WinProbability.forSideToMove(lines[1].score)
        guard best - second >= 25 else { return nil }
        let line = SANFormatter.san(for: Array(lines[0].moves.prefix(6)), from: fen).joined(separator: " ")
        let secondSAN = lines[1].moves.first.flatMap { SANFormatter.san(for: $0, from: fen) } ?? "the next best move"
        return "Only one move holds here: \(SpokenNotation.speak(san: bestSAN)) (\(bestSAN)), Stockfish's line \(line), "
            + "scoring \(describe(lines[0].score)) for you. The next best, \(secondSAN), scores \(describe(lines[1].score))."
    }

    /// What the opponent would play if it were their move, when it wins material or mates.
    static func threatFact(fen: String, student: Side, analyze: Analyze) async -> String? {
        guard let passed = Snapshot(fen: fen)?.passingTurn(), let line = await analyze(passed.fen, 1, 400)?.best,
              let story = LineStoryteller.story(fen: passed.fen, uci: line.moves, score: line.score),
              story.deliversMate || story.materialSwing >= 2,
              let words = BriefBuilder(notation: true).explanation(of: story, from: passed.fen, student: student) else { return nil }
        return "Your opponent's threat, if you ignored it: " + words
    }

    /// A score for the student in words a coach can use: "+0.4", "-3.6", "a forced mate for you in 3".
    static func describe(_ score: EngineScore) -> String {
        switch score {
        case .centipawns(let value): String(format: "%+.1f", Double(value) / 100)
        case .mate(let moves) where moves > 0: "a forced mate in \(moves)"
        case .mate(let moves): "getting mated in \(-moves)"
        }
    }
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
    var lowercasedFirst: String { prefix(1).lowercased() + dropFirst() }
}
