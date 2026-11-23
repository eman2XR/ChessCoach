import CoachCore
import Foundation
import os

/// Runs Stockfish 17 inside the app. One search runs at a time; callers wait their turn.
actor EngineService {
    struct SearchOutcome: Sendable {
        var bestMove: String?
        var lines: [EngineLine]
    }

    private let engine = Engine(type: .stockfish)
    private let logger = Logger(subsystem: "com.emanuelapple.RealChess", category: "Engine")
    private var listener: Task<Void, Never>?
    private var isReady = false
    private var isStarting = false
    private var searching = false
    private var pending: CheckedContinuation<SearchOutcome, Never>?
    private var lines: [Int: EngineLine] = [:]

    /// Starts the engine if needed. Returns false if it does not become ready.
    func start() async -> Bool {
        if isReady { return true }
        while isStarting {
            try? await Task.sleep(for: .milliseconds(50))
            if isReady { return true }
        }
        isStarting = true
        defer { isStarting = false }

        let cores = ProcessInfo.processInfo.activeProcessorCount
        await engine.start(coreCount: max(2, min(cores, 5)), multipv: 1)
        for _ in 0..<150 {
            if await engine.isRunning { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard await engine.isRunning, let stream = await engine.responseStream else {
            logger.error("Stockfish did not become ready")
            return false
        }
        listener = Task { [weak self] in
            for await response in stream {
                await self?.handle(response)
            }
        }
        await engine.send(command: .setoption(id: "Hash", value: "64"))
        isReady = true
        logger.info("Stockfish is ready")
        return true
    }

    /// Full-strength analysis of `fen` with `multiPV` lines.
    func analyze(fen: String, multiPV: Int, movetimeMs: Int, searchMoves: [String]? = nil) async -> EngineAnalysis? {
        let outcome = await search(fen: fen, multiPV: multiPV, movetimeMs: movetimeMs, limitElo: nil, searchMoves: searchMoves)
        guard !outcome.lines.isEmpty else { return nil }
        return EngineAnalysis(fen: fen, lines: outcome.lines)
    }

    /// The opponent's move. A nil `elo` plays at full strength. Below the engine's own lowest rating, the move is
    /// picked among several engine lines so the opponent makes human-sized slips.
    func chooseMove(fen: String, elo: Int?, movetimeMs: Int) async -> String? {
        if let elo, elo < OpponentPicker.engineMinimumRating {
            let outcome = await search(fen: fen, multiPV: 5, movetimeMs: min(movetimeMs, 400), limitElo: nil)
            var random = SystemRandomNumberGenerator()
            return OpponentPicker.choose(from: EngineAnalysis(fen: fen, lines: outcome.lines), rating: elo, using: &random) ?? outcome.bestMove
        }
        return await search(fen: fen, multiPV: 1, movetimeMs: movetimeMs, limitElo: elo).bestMove
    }

    private func search(fen: String, multiPV: Int, movetimeMs: Int, limitElo: Int?, searchMoves: [String]? = nil) async -> SearchOutcome {
        guard await start() else { return SearchOutcome(bestMove: nil, lines: []) }
        while searching {
            try? await Task.sleep(for: .milliseconds(20))
        }
        searching = true
        defer { searching = false }

        lines = [:]
        if let limitElo {
            await engine.send(command: .setoption(id: "UCI_LimitStrength", value: "true"))
            await engine.send(command: .setoption(id: "UCI_Elo", value: "\(limitElo)"))
        } else {
            await engine.send(command: .setoption(id: "UCI_LimitStrength", value: "false"))
        }
        await engine.send(command: .setoption(id: "MultiPV", value: "\(multiPV)"))
        await engine.send(command: .position(.fen(fen)))

        return await withCheckedContinuation { continuation in
            pending = continuation
            Task { await self.sendGo(movetimeMs: movetimeMs, searchMoves: searchMoves) }
        }
    }

    private func sendGo(movetimeMs: Int, searchMoves: [String]?) async {
        await engine.send(command: .go(searchmoves: searchMoves, movetime: movetimeMs))
    }

    private func handle(_ response: EngineResponse) {
        switch response {
        case .info(let info):
            guard pending != nil, let moves = info.pv, !moves.isEmpty, let score = info.score else { return }
            guard score.lowerbound != true, score.upperbound != true else { return }
            let value: EngineScore
            if let mate = score.mate {
                value = .mate(mate)
            } else if let centipawns = score.cp {
                value = .centipawns(Int(centipawns))
            } else {
                return
            }
            let rank = info.multipv ?? 1
            lines[rank] = EngineLine(rank: rank, depth: info.depth ?? 0, score: value, moves: moves)
        case .bestmove(let move, _):
            guard let continuation = pending else { return }
            pending = nil
            let best = move == "(none)" ? nil : move
            continuation.resume(returning: SearchOutcome(bestMove: best, lines: lines.values.sorted { $0.rank < $1.rank }))
        default:
            break
        }
    }
}

/// Lets saved-game reviews use the app's engine.
struct EngineAnalyzer: PositionAnalyzing {
    let engine: EngineService

    func analyze(fen: String, multiPV: Int, movetimeMs: Int) async -> EngineAnalysis? {
        await engine.analyze(fen: fen, multiPV: multiPV, movetimeMs: movetimeMs)
    }
}
