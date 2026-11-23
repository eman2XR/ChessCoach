import ChessKit
import Foundation

/// A move in a saved game, with the engine's verdict on the student's moves once the game is reviewed.
public struct MoveRecord: Codable, Sendable, Hashable {
    /// Counting both sides from 1.
    public var ply: Int
    public var side: Side
    public var san: String
    public var uci: String
    public var fenBefore: String
    /// Time spent on the move, when known.
    public var thinkSeconds: Double?
    public var quality: MoveQuality?
    /// Winning chances given up, in percentage points.
    public var loss: Double?
    public var bestUCI: String?
    public var bestSAN: String?
    /// Moves about as good as the best one, for checking a drill answer.
    public var goodUCIs: [String] = []
    public var phase: GamePhase?
    public var themes: [String] = []

    public init(ply: Int, side: Side, san: String, uci: String, fenBefore: String, thinkSeconds: Double? = nil) {
        self.ply = ply
        self.side = side
        self.san = san
        self.uci = uci
        self.fenBefore = fenBefore
        self.thinkSeconds = thinkSeconds
    }
}

/// A finished game the student played, in the app or on chess.com.
public struct GameRecord: Codable, Sendable, Hashable, Identifiable {
    public enum Source: String, Codable, Sendable {
        case app
        case chessCom
    }

    public enum Result: String, Codable, Sendable {
        case win
        case loss
        case draw
        case unfinished
    }

    public var id: String
    public var source: Source
    public var date: Date
    public var playerSide: Side
    public var opponentName: String
    public var opponentRating: Int?
    public var playerRating: Int?
    public var result: Result
    public var timeControl: String?
    public var openingName: String?
    public var moves: [MoveRecord]
    public var isReviewed: Bool
    /// The version of the review logic that rated the moves; older reviews are redone.
    public var reviewVersion: Int?

    public init(
        id: String, source: Source, date: Date, playerSide: Side, opponentName: String, opponentRating: Int? = nil,
        playerRating: Int? = nil, result: Result, timeControl: String? = nil, openingName: String? = nil,
        moves: [MoveRecord], isReviewed: Bool = false
    ) {
        self.id = id
        self.source = source
        self.date = date
        self.playerSide = playerSide
        self.opponentName = opponentName
        self.opponentRating = opponentRating
        self.playerRating = playerRating
        self.result = result
        self.timeControl = timeControl
        self.openingName = openingName
        self.moves = moves
        self.isReviewed = isReviewed
    }

    /// The student's own moves.
    public var playerMoves: [MoveRecord] { moves.filter { $0.side == playerSide } }

    /// Average accuracy of the student's reviewed moves.
    public var accuracy: Double? {
        let losses = playerMoves.compactMap(\.loss)
        guard !losses.isEmpty else { return nil }
        return losses.map(MoveReviewer.accuracy(loss:)).reduce(0, +) / Double(losses.count)
    }

    /// For example "your game against Magnus on Nov 12".
    public var description: String {
        "your game against \(opponentName) on \(date.formatted(.dateTime.month(.abbreviated).day()))"
    }
}

extension GameRecord {
    /// A chess.com game as a record from `username`'s side, or nil if they did not play in it or it is a variant.
    public static func fromPGN(_ game: PGNGame, username: String) -> GameRecord? {
        let headers = game.headers
        let user = username.lowercased()
        let side: Side
        if headers["White"]?.lowercased() == user {
            side = .white
        } else if headers["Black"]?.lowercased() == user {
            side = .black
        } else {
            return nil
        }
        if let variant = headers["Variant"], !variant.isEmpty, variant.lowercased() != "standard" { return nil }
        let startFEN = headers["SetUp"] == "1" ? (headers["FEN"] ?? Snapshot.startingFEN) : Snapshot.startingFEN
        guard let position = Position(fen: startFEN) else { return nil }

        var board = Board(position: position)
        var moves: [MoveRecord] = []
        let control = TimeControl(headers["TimeControl"])
        var lastClock: [Side: Double] = [:]
        for (index, san) in game.sanMoves.enumerated() {
            let fenBefore = board.position.fen
            let mover: Side = board.position.sideToMove == .white ? .white : .black
            guard let parsed = Move(san: san, position: board.position),
                  let applied = SANFormatter.apply(uci: parsed.lan, to: &board) else { break }
            var think: Double?
            if let clock = index < game.clocks.count ? game.clocks[index] : nil, let base = control?.base {
                let before = lastClock[mover] ?? base
                think = max(0, before - clock + (control?.increment ?? 0))
                lastClock[mover] = clock
            }
            moves.append(MoveRecord(ply: index + 1, side: mover, san: applied.san, uci: applied.lan, fenBefore: fenBefore, thinkSeconds: think))
        }
        guard !moves.isEmpty else { return nil }

        let result: Result = switch headers["Result"] {
        case "1-0": side == .white ? .win : .loss
        case "0-1": side == .black ? .win : .loss
        case "1/2-1/2": .draw
        default: .unfinished
        }
        let opponent = side == .white ? headers["Black"] : headers["White"]
        let rating = { (key: String) in headers[key].flatMap { Int($0) } }
        let id = headers["Link"] ?? "\(headers["UTCDate"] ?? headers["Date"] ?? "")-\(headers["UTCTime"] ?? "")-\(game.sanMoves.prefix(10).joined())"
        return GameRecord(
            id: id,
            source: .chessCom,
            date: date(headers),
            playerSide: side,
            opponentName: opponent ?? "an opponent",
            opponentRating: rating(side == .white ? "BlackElo" : "WhiteElo"),
            playerRating: rating(side == .white ? "WhiteElo" : "BlackElo"),
            result: result,
            timeControl: headers["TimeControl"],
            openingName: openingName(headers),
            moves: moves
        )
    }

    static func date(_ headers: [String: String]) -> Date {
        let day = headers["UTCDate"] ?? headers["Date"] ?? ""
        let time = headers["UTCTime"] ?? "12:00:00"
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy.MM.dd HH:mm:ss"
        return formatter.date(from: "\(day) \(time)") ?? Date(timeIntervalSince1970: 0)
    }

    /// chess.com puts the opening in an ECOUrl tag such as ".../openings/Italian-Game-Two-Knights-Defense".
    static func openingName(_ headers: [String: String]) -> String? {
        if let name = headers["Opening"], !name.isEmpty { return name }
        guard let url = headers["ECOUrl"], let last = url.split(separator: "/").last else { return nil }
        let words = last.split(separator: "-").filter { !$0.allSatisfy(\.isNumber) && !$0.contains(".") }
        return words.prefix(5).joined(separator: " ")
    }
}

/// A PGN TimeControl tag such as "600+5". Daily games ("1/86400") have no clock worth reading.
struct TimeControl {
    let base: Double
    let increment: Double

    init?(_ tag: String?) {
        guard let tag, !tag.contains("/"), tag != "-" else { return nil }
        let parts = tag.split(separator: "+").compactMap { Double($0) }
        guard let base = parts.first else { return nil }
        self.base = base
        increment = parts.count > 1 ? parts[1] : 0
    }
}
