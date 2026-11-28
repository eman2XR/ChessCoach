import Foundation

/// How a rival likes to play, which tilts the moves it picks among those good enough for its rating.
public enum RivalStyle: String, Codable, Sendable, CaseIterable {
    case attacker
    case wall
    case grinder
    case hustler
}

/// A character to play against, with a playing style and a strength set relative to the player's level.
public struct Rival: Codable, Sendable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var title: String
    public var blurb: String
    public var style: RivalStyle
    /// Points above or below the player's level.
    public var ratingOffset: Int
    /// An SF Symbol for the rival's portrait.
    public var symbol: String

    public var fullName: String { "\(name), \(title)" }
}

public enum Rivals {
    public static let cast = [
        Rival(id: "lou", name: "Lucky Lou", title: "the Hustler", blurb: "Sets little traps and hopes you'll walk into them.",
              style: .hustler, ratingOffset: -100, symbol: "theatermasks.fill"),
        Rival(id: "margot", name: "Margot", title: "the Wall", blurb: "Solid and patient. She waits for you to overreach.",
              style: .wall, ratingOffset: -50, symbol: "shield.lefthalf.filled"),
        Rival(id: "tom", name: "Old Tom", title: "the Grinder", blurb: "Trades pieces and outlasts you in the endgame.",
              style: .grinder, ratingOffset: 50, symbol: "hourglass"),
        Rival(id: "viktor", name: "Viktor", title: "the Attacker", blurb: "Goes for your king from the first moves, and loves a sacrifice.",
              style: .attacker, ratingOffset: 100, symbol: "flame.fill"),
    ]

    public static func rival(id: String) -> Rival? { cast.first { $0.id == id } }

    /// How far below the best move a rival of this rating may play, in centipawns: generous for beginners, tight
    /// for strong players.
    public static func tolerance(rating: Int) -> Int {
        Int(max(12, 300 * exp(-Double(rating - 600) / 700)))
    }

    /// The rival's move: one of the engine's lines within its tolerance of the best, picked with a lean towards its
    /// style. Below club strength it now and then slips, as players that strong do.
    public static func choose(style: RivalStyle, rating: Int, analysis: EngineAnalysis,
                              using random: inout some RandomNumberGenerator) -> String? {
        let lines = analysis.lines.filter { !$0.moves.isEmpty }
        guard let best = lines.first else { return nil }
        let top = GameStanding.centipawns(best.score)
        let skill = min(1, max(0, Double(rating - 400) / 1600))
        if lines.count > 1, Double.random(in: 0..<1, using: &random) < (1 - skill) * 0.10 {
            return lines.last?.moves.first
        }
        let tolerance = Double(tolerance(rating: rating))
        let candidates = lines.filter { Double(top - GameStanding.centipawns($0.score)) <= tolerance }
        let weights = candidates.map { line -> Double in
            let loss = Double(top - GameStanding.centipawns(line.score))
            return exp(-loss / tolerance) * exp(2.2 * styleScore(style, fen: analysis.fen, uci: line.moves[0]))
        }
        var pick = Double.random(in: 0..<weights.reduce(0, +), using: &random)
        for (line, weight) in zip(candidates, weights) {
            pick -= weight
            if pick <= 0 { return line.moves.first }
        }
        return best.moves.first
    }

    /// How much a move suits a style, from 0 (not at all) to about 1.
    public static func styleScore(_ style: RivalStyle, fen: String, uci: String) -> Double {
        guard let before = Snapshot(fen: fen), let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = before[from], let after = before.applying(uci: uci) else { return 0 }
        let side = mover.side
        let victim = before[to]
        let capture = victim != nil || (mover.kind == .pawn && Squares.file(from) != Squares.file(to))
        let check = after.isInCheck(side.opponent)
        func distance(_ a: Int, _ b: Int) -> Int { max(abs(Squares.file(a) - Squares.file(b)), abs(Squares.rank(a) - Squares.rank(b))) }
        func material(_ side: Side) -> Int { before.squares(of: side).compactMap { before[$0]?.kind }.filter { $0 != .king }.map(\.value).reduce(0, +) }
        let enemyKing = before.kingSquare(of: side.opponent)
        let ownKing = before.kingSquare(of: side)
        switch style {
        case .attacker:
            let closer = enemyKing.map { distance(to, $0) < distance(from, $0) } ?? false
            return (check ? 0.5 : 0) + (capture ? 0.25 : 0) + (closer && mover.kind != .king ? 0.3 : 0)
        case .wall:
            let castle = mover.kind == .king && abs(Squares.file(to) - Squares.file(from)) == 2
            let homeward = side == .white ? Squares.rank(to) < Squares.rank(from) : Squares.rank(to) > Squares.rank(from)
            let shieldPawn = mover.kind == .pawn && (ownKing.map { abs(Squares.file($0) - Squares.file(from)) <= 1 && distance(from, $0) <= 2 } ?? false)
            return (!capture && !check ? 0.3 : 0) + (castle ? 0.5 : 0) + (homeward && mover.kind != .king ? 0.2 : 0) - (shieldPawn ? 0.3 : 0)
        case .grinder:
            let even = victim.map { abs($0.kind.value - mover.kind.value) <= 1 } ?? false
            let endgame = material(.white) + material(.black) <= 26
            return (capture ? (even ? 0.6 : 0.3) : 0) + (mover.kind == .king && endgame ? 0.3 : 0)
        case .hustler:
            let tricky = TacticsDetector.motifs(for: uci, in: before).contains {
                $0.side == side && [.fork, .pin, .skewer, .discoveredAttack, .threat].contains($0.kind)
            }
            // Bait: the moved piece can be taken, but it is guarded.
            let bait = after.isAttacked(to, by: side.opponent) && !after.attackers(of: to, by: side).isEmpty
            return (tricky ? 0.5 : 0) + (check ? 0.2 : 0) + (bait && !capture ? 0.3 : 0)
        }
    }
}

/// A seeded random number generator, so the same week's tournament always plays out the same way.
public struct SeededRandom: RandomNumberGenerator, Sendable {
    private var state: UInt64

    public init(seed: UInt64) { state = seed }

    public init(text: String) {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 { hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3 }
        state = hash
    }

    public mutating func next() -> UInt64 {
        state &+= 0x9e37_79b9_7f4a_7c15
        var z = state
        z = (z ^ (z >> 30)) &* 0xbf58_476d_1ce4_e5b9
        z = (z ^ (z >> 27)) &* 0x94d0_49bb_1331_11eb
        return z ^ (z >> 31)
    }
}

/// The week's round robin: the player and the four rivals, five rounds, each playing every other once and sitting
/// out one round. The rivals' games against each other are played out from their ratings as the player's rounds
/// are done.
public struct Tournament: Codable, Sendable, Hashable {
    public struct Entrant: Codable, Sendable, Hashable, Identifiable {
        public var id: String
        public var name: String
        public var rating: Int
    }

    public struct Game: Codable, Sendable, Hashable {
        public var round: Int
        public var white: String
        public var black: String
        /// White's score: 1, a half or 0, once played.
        public var result: Double?

        public func involves(_ id: String) -> Bool { white == id || black == id }

        public func score(for id: String) -> Double? {
            guard let result else { return nil }
            return white == id ? result : 1 - result
        }
    }

    public struct Standing: Sendable, Hashable {
        public var entrant: Entrant
        public var points: Double
        public var played: Int
    }

    public static let playerID = "you"
    public static let roundCount = 5

    public var weekID: String
    public var entrants: [Entrant]
    public var games: [Game]

    /// A new tournament for the week, with the rivals' ratings set around the player's.
    public static func make(weekID: String, playerRating: Int, cast: [Rival] = Rivals.cast) -> Tournament {
        let round50 = { (rating: Int) in max(400, Int((Double(rating) / 50).rounded()) * 50) }
        let entrants = [Entrant(id: playerID, name: "You", rating: round50(playerRating))]
            + cast.map { Entrant(id: $0.id, name: $0.name, rating: round50(playerRating + $0.ratingOffset)) }
        // The circle method with an empty seat: the player stays put, the rest turn, and whoever faces the empty
        // seat sits the round out. The empty seat starts beside the player, so the player rests in the last round.
        var seats: [String?] = [entrants[0].id, nil] + entrants.dropFirst().map(\.id)
        var games: [Game] = []
        for round in 1...roundCount {
            for index in 0..<(seats.count / 2) {
                guard let a = seats[index], let b = seats[seats.count - 1 - index] else { continue }
                let swap = (round + index).isMultiple(of: 2)
                games.append(Game(round: round, white: swap ? b : a, black: swap ? a : b))
            }
            let turning = seats.removeLast()
            seats.insert(turning, at: 1)
        }
        return Tournament(weekID: weekID, entrants: entrants, games: games)
    }

    public func entrant(_ id: String) -> Entrant? { entrants.first { $0.id == id } }

    /// The player's next game, in round order.
    public var nextGame: Game? {
        games.filter { $0.involves(Self.playerID) && $0.result == nil }.min { $0.round < $1.round }
    }

    public var isFinished: Bool { games.allSatisfy { $0.result != nil } }

    /// The round the tournament is in: the first with a game still to play.
    public var currentRound: Int {
        games.filter { $0.result == nil }.map(\.round).min() ?? Self.roundCount
    }

    /// Records the player's result against a rival, then plays out the rivals' games up to that round, including
    /// a following round the player sits out.
    public mutating func record(playerScore: Double, against rivalID: String) {
        guard let index = games.firstIndex(where: { $0.result == nil && $0.involves(Self.playerID) && $0.involves(rivalID) }) else { return }
        games[index].result = games[index].white == Self.playerID ? playerScore : 1 - playerScore
        var lastRound = games[index].round
        // A round the player sits out comes straight after the one they finished.
        while lastRound < Self.roundCount, !games.contains(where: { $0.round == lastRound + 1 && $0.involves(Self.playerID) }) {
            lastRound += 1
        }
        simulate(through: lastRound)
    }

    /// Ends the week: games the player didn't play count as losses, and everything else is played out.
    public mutating func finishWeek() {
        for index in games.indices where games[index].result == nil && games[index].involves(Self.playerID) {
            games[index].result = games[index].white == Self.playerID ? 0 : 1
        }
        simulate(through: Self.roundCount)
    }

    /// Plays the rivals' unplayed games up to `round`, each from the players' ratings and a seed that depends only on
    /// the week and the pairing, so the same week always gives the same results.
    mutating func simulate(through round: Int) {
        for index in games.indices where games[index].result == nil && games[index].round <= round && !games[index].involves(Self.playerID) {
            let game = games[index]
            guard let white = entrant(game.white), let black = entrant(game.black) else { continue }
            var random = SeededRandom(text: "\(weekID)-\(game.white)-\(game.black)")
            let expected = 1 / (1 + pow(10, Double(black.rating - white.rating) / 400))
            let roll = Double.random(in: 0..<1, using: &random)
            games[index].result = roll < expected - 0.12 ? 1 : (roll < expected + 0.12 ? 0.5 : 0)
        }
    }

    /// The table: most points first, then head to head, then the higher rating, as players are seeded.
    public func standings() -> [Standing] {
        let rows = entrants.map { entrant in
            let mine = games.filter { $0.involves(entrant.id) && $0.result != nil }
            return Standing(entrant: entrant, points: mine.compactMap { $0.score(for: entrant.id) }.reduce(0, +), played: mine.count)
        }
        return rows.sorted { a, b in
            if a.points != b.points { return a.points > b.points }
            if let game = games.first(where: { $0.involves(a.entrant.id) && $0.involves(b.entrant.id) }), let score = game.score(for: a.entrant.id),
               score != 0.5 {
                return score > 0.5
            }
            return a.entrant.rating > b.entrant.rating
        }
    }

    /// The player's place in the table, from 1.
    public var playerPlace: Int {
        (standings().firstIndex { $0.entrant.id == Self.playerID } ?? 0) + 1
    }
}

/// Something won and kept in the study: a tournament placing or a rating milestone.
public struct Trophy: Codable, Sendable, Hashable, Identifiable {
    public enum Kind: String, Codable, Sendable {
        case tournamentWin
        case tournamentRunnerUp
        case milestone
    }

    public var id: String
    public var kind: Kind
    public var title: String
    public var detail: String
    public var date: Date

    public init(id: String, kind: Kind, title: String, detail: String, date: Date) {
        self.id = id
        self.kind = kind
        self.title = title
        self.detail = detail
        self.date = date
    }

    /// The trophy a finished tournament earns the player, if any.
    public static func forTournament(_ tournament: Tournament, date: Date = .now) -> Trophy? {
        guard tournament.isFinished else { return nil }
        let points = tournament.standings().first { $0.entrant.id == Tournament.playerID }?.points ?? 0
        let score = points == points.rounded() ? "\(Int(points))" : String(format: "%.1f", points)
        switch tournament.playerPlace {
        case 1:
            return Trophy(id: "tournament-\(tournament.weekID)", kind: .tournamentWin, title: "Tournament winner",
                          detail: "Week of \(tournament.weekID), \(score) out of 4", date: date)
        case 2:
            return Trophy(id: "tournament-\(tournament.weekID)", kind: .tournamentRunnerUp, title: "Tournament runner-up",
                          detail: "Week of \(tournament.weekID), \(score) out of 4", date: date)
        default:
            return nil
        }
    }

    public static func forMilestone(_ milestone: RatingMilestone, date: Date = .now) -> Trophy {
        Trophy(id: "milestone-\(milestone.id)", kind: .milestone, title: "\(milestone.rating) in \(milestone.timeClass.title)",
               detail: "Reached on chess.com", date: date)
    }
}
