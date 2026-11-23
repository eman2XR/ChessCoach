import ChessKit
import Foundation

/// Anything that can analyze a position: the app's engine service or the Mac lab's engine process.
public protocol PositionAnalyzing: Sendable {
    func analyze(fen: String, multiPV: Int, movetimeMs: Int) async -> EngineAnalysis?
}

/// Runs the engine over a saved game and records how good each of the student's moves was and why.
public struct GameReviewer: Sendable {
    public let builder: MomentBuilder
    /// Search time per position. Two positions are searched for each of the student's moves.
    public var movetimeMs: Int

    public init(builder: MomentBuilder, movetimeMs: Int = 250) {
        self.builder = builder
        self.movetimeMs = movetimeMs
    }

    /// The record with every student move rated. `progress` gets the fraction done, from 0 to 1.
    public func review(
        _ record: GameRecord,
        with analyzer: some PositionAnalyzing,
        progress: @Sendable (Double) -> Void = { _ in }
    ) async -> GameRecord {
        var reviewed = record
        let fens = record.moves.map(\.fenBefore) + [fenAfterLastMove(record)].compactMap { $0 }
        let indices = record.moves.indices.filter { record.moves[$0].side == record.playerSide }
        for (count, index) in indices.enumerated() {
            if Task.isCancelled { return record }
            progress(Double(count) / Double(max(1, indices.count)))
            let move = record.moves[index]
            guard let before = await analyzer.analyze(fen: move.fenBefore, multiPV: 3, movetimeMs: movetimeMs) else { continue }
            let afterFEN = index + 1 < fens.count ? fens[index + 1] : nil
            let terminal: TerminalOutcome? = afterFEN.flatMap(Self.terminal(of:))
            let after = afterFEN != nil && terminal == nil ? await analyzer.analyze(fen: afterFEN!, multiPV: 1, movetimeMs: movetimeMs) : nil

            let inputs = MomentInputs(
                kind: .playerMove, playerSide: record.playerSide, fen: afterFEN ?? move.fenBefore, fenBefore: move.fenBefore,
                lastMoveUCI: move.uci, analysisBefore: before, analysisNow: after, terminal: terminal,
                gameFENs: Array(fens.prefix(index + 2))
            )
            let moment = builder.build(inputs, profile: StudentProfile())
            let assessment = moment?.assessment ?? MoveClassifier.assess(before: before, after: after, playedUCI: move.uci, terminal: terminal)
            var updated = move
            updated.quality = assessment.quality
            updated.loss = assessment.loss
            updated.bestUCI = assessment.bestUCI
            updated.bestSAN = assessment.bestSAN
            updated.goodUCIs = Self.goodMoves(in: before)
            updated.phase = moment?.phase
            updated.themes = moment?.mistakeThemes ?? []
            reviewed.moves[index] = updated
        }
        progress(1)
        reviewed.isReviewed = true
        reviewed.reviewVersion = Self.version
        return reviewed
    }

    /// Raised whenever the ratings or themes change, so stored games are reviewed again.
    public static let version = 2

    /// Moves within three percentage points of the best one.
    public static func goodMoves(in analysis: EngineAnalysis) -> [String] {
        guard let best = analysis.best else { return [] }
        let top = WinProbability.forSideToMove(best.score)
        return analysis.lines.filter { top - WinProbability.forSideToMove($0.score) <= 3 }.compactMap(\.moves.first)
    }

    func fenAfterLastMove(_ record: GameRecord) -> String? {
        guard let last = record.moves.last else { return nil }
        return Snapshot(fen: last.fenBefore)?.applying(uci: last.uci)?.fen
    }

    /// Checkmate or stalemate when the side to move has no legal move, using ChessKit's move generation.
    static func terminal(of fen: String) -> TerminalOutcome? {
        guard let position = Position(fen: fen), let snapshot = Snapshot(fen: fen) else { return nil }
        let board = Board(position: position)
        let side = snapshot.sideToMove
        let canMove = snapshot.squares(of: side).contains { !board.legalMoves(forPieceAt: Square(Squares.name($0))).isEmpty }
        if canMove { return nil }
        return snapshot.isInCheck(side) ? .checkmate : .draw
    }
}
