import CoachCore
import Foundation

/// Talks UCI to a native Stockfish process.
final class UCIEngine {
    struct Search {
        var bestMove: String?
        var lines: [EngineLine]
    }

    private let process = Process()
    private let inputPipe = Pipe()
    private let outputPipe = Pipe()
    private var buffer = Data()

    init(executable: URL, bigNetwork: URL, smallNetwork: URL, threads: Int = 4) throws {
        process.executableURL = executable
        process.standardInput = inputPipe
        process.standardOutput = outputPipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        send("uci")
        _ = read(until: "uciok")
        send("setoption name EvalFile value \(bigNetwork.path)")
        send("setoption name EvalFileSmall value \(smallNetwork.path)")
        send("setoption name Threads value \(threads)")
        send("setoption name Hash value 64")
        send("isready")
        _ = read(until: "readyok")
    }

    func shutDown() {
        send("quit")
        process.waitUntilExit()
    }

    func send(_ command: String) {
        inputPipe.fileHandleForWriting.write(Data((command + "\n").utf8))
    }

    /// Reads lines until one starts with `prefix`, and returns every line read.
    func read(until prefix: String) -> [String] {
        var lines: [String] = []
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = String(decoding: buffer[buffer.startIndex..<newline], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...newline)
                lines.append(line)
                if line.hasPrefix(prefix) { return lines }
                continue
            }
            let chunk = outputPipe.fileHandleForReading.availableData
            if chunk.isEmpty { return lines }
            buffer.append(chunk)
        }
    }

    /// Searches `fen`. A non-nil `limitElo` plays at that strength; otherwise the search is full strength.
    func search(fen: String, multiPV: Int = 1, movetime: Int, limitElo: Int? = nil, searchMoves: [String]? = nil) -> Search {
        if let limitElo {
            send("setoption name UCI_LimitStrength value true")
            send("setoption name UCI_Elo value \(limitElo)")
        } else {
            send("setoption name UCI_LimitStrength value false")
        }
        send("setoption name MultiPV value \(multiPV)")
        send("position fen \(fen)")
        if let searchMoves, !searchMoves.isEmpty {
            // searchmoves must come last: UCI reads every token after it as a move.
            send("go movetime \(movetime) searchmoves \(searchMoves.joined(separator: " "))")
        } else {
            send("go movetime \(movetime)")
        }

        var lines: [Int: EngineLine] = [:]
        var best: String?
        for line in read(until: "bestmove") {
            let tokens = line.split(separator: " ").map(String.init)
            if tokens.first == "bestmove" {
                best = tokens.count > 1 && tokens[1] != "(none)" ? tokens[1] : nil
                continue
            }
            guard tokens.first == "info",
                  let pv = tokens.firstIndex(of: "pv"), pv + 1 < tokens.count,
                  let score = tokens.firstIndex(of: "score"), score + 2 < tokens.count,
                  !tokens.contains("lowerbound"), !tokens.contains("upperbound")
            else { continue }
            let rank = tokens.firstIndex(of: "multipv").flatMap { Int(tokens[$0 + 1]) } ?? 1
            let depth = tokens.firstIndex(of: "depth").flatMap { Int(tokens[$0 + 1]) } ?? 0
            let value = Int(tokens[score + 2]) ?? 0
            let engineScore: EngineScore = tokens[score + 1] == "mate" ? .mate(value) : .centipawns(value)
            lines[rank] = EngineLine(rank: rank, depth: depth, score: engineScore, moves: Array(tokens[(pv + 1)...]))
        }
        return Search(bestMove: best, lines: lines.values.sorted { $0.rank < $1.rank })
    }

    func analyze(fen: String, multiPV: Int, movetime: Int, searchMoves: [String]? = nil) -> EngineAnalysis? {
        let result = search(fen: fen, multiPV: multiPV, movetime: movetime, searchMoves: searchMoves)
        return result.lines.isEmpty ? nil : EngineAnalysis(fen: fen, lines: result.lines)
    }
}
