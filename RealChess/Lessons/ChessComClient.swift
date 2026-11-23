import CoachCore
import Foundation

/// Reads a player's games from chess.com's public data API. No account or password is involved.
struct ChessComClient {
    enum Failure: LocalizedError {
        case noSuchPlayer(String)
        case http(Int)
        case noGames

        var errorDescription: String? {
            switch self {
            case .noSuchPlayer(let name): "chess.com has no player named \(name)."
            case .http(let status): "chess.com returned status \(status)."
            case .noGames: "No standard chess games were found."
            }
        }
    }

    private struct Archives: Decodable {
        let archives: [String]
    }

    private struct Month: Decodable {
        struct Game: Decodable {
            let pgn: String?
            let rules: String?
            let endTime: Int?

            enum CodingKeys: String, CodingKey {
                case pgn, rules
                case endTime = "end_time"
            }
        }

        let games: [Game]
    }

    /// The player's most recent `count` standard games, newest last.
    func recentGames(of username: String, count: Int) async throws -> [GameRecord] {
        let name = username.trimmingCharacters(in: .whitespaces).lowercased()
        guard let archivesURL = URL(string: "https://api.chess.com/pub/player/\(name)/games/archives") else {
            throw Failure.noSuchPlayer(username)
        }
        let archives: Archives = try await fetch(archivesURL, player: username)
        var pgns: [(Int, String)] = []
        for archive in archives.archives.reversed() {
            guard let url = URL(string: archive) else { continue }
            let month: Month = try await fetch(url, player: username)
            pgns += month.games.compactMap { game in
                guard (game.rules ?? "chess") == "chess", let pgn = game.pgn else { return nil }
                return (game.endTime ?? 0, pgn)
            }
            if pgns.count >= count { break }
        }
        let newest = pgns.sorted { $0.0 < $1.0 }.suffix(count)
        let records = newest.compactMap { PGNParser.parse($0.1).first.flatMap { GameRecord.fromPGN($0, username: name) } }
        guard !records.isEmpty else { throw Failure.noGames }
        return records
    }

    private func fetch<Value: Decodable>(_ url: URL, player: String) async throws -> Value {
        var request = URLRequest(url: url)
        request.setValue("RealChess/1.0 (personal chess training app)", forHTTPHeaderField: "User-Agent")
        request.timeoutInterval = 30
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { throw Failure.noSuchPlayer(player) }
        guard status == 200 else { throw Failure.http(status) }
        return try JSONDecoder().decode(Value.self, from: data)
    }
}
