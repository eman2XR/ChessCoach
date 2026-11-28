import Foundation

/// Inputs the app gathers for one coaching moment.
public struct MomentInputs: Sendable {
    public var kind: MomentKind
    public var playerSide: Side
    /// The current position.
    public var fen: String
    /// The position before the last move, when there was one.
    public var fenBefore: String?
    public var lastMoveUCI: String?
    /// Multi-line analysis of `fenBefore`.
    public var analysisBefore: EngineAnalysis?
    /// Analysis of `fen`.
    public var analysisNow: EngineAnalysis?
    /// Analysis of `fen` with the opponent to move, used to find threats.
    public var threatAnalysis: EngineAnalysis?
    /// First move of the threat that existed when the student was about to move.
    public var priorThreatUCI: String?
    public var terminal: TerminalOutcome?
    /// FEN of every position from the start of the game, used to name the opening.
    public var gameFENs: [String]
    public var previousOpening: OpeningInfo?
    public var hintLevel: Int?
    public var question: String?
    public var candidates: [CandidateCheck]
    public var recentCoachLines: [String]
    public var result: String?
    public var lessonNotes: [String]

    public init(
        kind: MomentKind,
        playerSide: Side,
        fen: String,
        fenBefore: String? = nil,
        lastMoveUCI: String? = nil,
        analysisBefore: EngineAnalysis? = nil,
        analysisNow: EngineAnalysis? = nil,
        threatAnalysis: EngineAnalysis? = nil,
        priorThreatUCI: String? = nil,
        terminal: TerminalOutcome? = nil,
        gameFENs: [String] = [],
        previousOpening: OpeningInfo? = nil,
        hintLevel: Int? = nil,
        question: String? = nil,
        candidates: [CandidateCheck] = [],
        recentCoachLines: [String] = [],
        result: String? = nil,
        lessonNotes: [String] = []
    ) {
        self.kind = kind
        self.playerSide = playerSide
        self.fen = fen
        self.fenBefore = fenBefore
        self.lastMoveUCI = lastMoveUCI
        self.analysisBefore = analysisBefore
        self.analysisNow = analysisNow
        self.threatAnalysis = threatAnalysis
        self.priorThreatUCI = priorThreatUCI
        self.terminal = terminal
        self.gameFENs = gameFENs
        self.previousOpening = previousOpening
        self.hintLevel = hintLevel
        self.question = question
        self.candidates = candidates
        self.recentCoachLines = recentCoachLines
        self.result = result
        self.lessonNotes = lessonNotes
    }
}

/// Assembles a `CoachMoment` from engine analysis, board facts and the knowledge base.
public struct MomentBuilder: Sendable {
    public let book: OpeningBook?
    public let knowledge: KnowledgeBase

    static let tacticalKinds: Set<MotifKind> = [.fork, .pin, .skewer, .discoveredAttack, .discoveredCheck, .doubleCheck]

    public init(book: OpeningBook?, knowledge: KnowledgeBase) {
        self.book = book
        self.knowledge = knowledge
    }

    public func build(_ inputs: MomentInputs, profile: StudentProfile) -> CoachMoment? {
        guard let snapshot = Snapshot(fen: inputs.fen) else { return nil }
        let features = FeatureExtractor.features(of: snapshot)
        let player = inputs.playerSide
        let plyCount = snapshot.plyCount

        let opening = plyCount <= 40 ? book?.latestOpening(along: inputs.gameFENs) : nil
        let openingIsNew = opening != nil && opening?.name != inputs.previousOpening?.name
        let openingIdeas = plyCount <= 30 ? opening.flatMap { knowledge.ideas(forOpeningNamed: $0.name) } : nil
        let inBook = book?.opening(forFEN: inputs.fen) != nil

        let beforeSnapshot = inputs.fenBefore.flatMap { Snapshot(fen: $0) }
        let lastMoveSAN = inputs.lastMoveUCI.flatMap { uci in inputs.fenBefore.flatMap { SANFormatter.san(for: uci, from: $0) } }

        var assessment: MoveAssessment?
        var playedLine: LineStory?
        var leftHanging: [Motif] = []
        var bestLine: LineStory?
        var refutation: LineStory?
        var threat: LineStory?
        var opportunity: LineStory?
        var themes: [String] = []

        switch inputs.kind {
        case .playerMove:
            if let before = inputs.analysisBefore, let uci = inputs.lastMoveUCI, let fenBefore = inputs.fenBefore {
                let assessed = MoveClassifier.assess(
                    before: before, after: inputs.analysisNow, playedUCI: uci,
                    terminal: inputs.terminal, isBookMove: inBook
                )
                assessment = assessed
                playedLine = LineStoryteller.story(fen: fenBefore, uci: [uci], maxPlies: 1)
                if let beforeSnapshot {
                    leftHanging = TacticsDetector.motifs(for: uci, in: beforeSnapshot).filter { $0.kind == .hangingPiece }
                }
                if assessed.quality.isError || assessed.quality == .great, let best = before.best {
                    bestLine = LineStoryteller.story(fen: fenBefore, uci: best.moves, score: best.score)
                }
                if assessed.quality.isError, let reply = inputs.analysisNow?.best {
                    refutation = LineStoryteller.story(fen: inputs.fen, uci: reply.moves, score: reply.score)
                }
                if assessed.quality.isError {
                    themes = mistakeThemes(
                        leftHanging: leftHanging, best: bestLine, refutation: refutation,
                        priorThreatUCI: inputs.priorThreatUCI, features: features, player: player, plyCount: plyCount
                    )
                }
            }
        case .opponentMove, .hint, .question:
            if snapshot.sideToMove == player {
                if let threatAnalysis = inputs.threatAnalysis, let line = threatAnalysis.best,
                   let story = LineStoryteller.story(fen: threatAnalysis.fen, uci: line.moves, score: line.score),
                   Self.isRealThreat(story, line: line, now: inputs.analysisNow) {
                    threat = story
                }
                if let best = inputs.analysisNow?.best,
                   let story = LineStoryteller.story(fen: inputs.fen, uci: best.moves, score: best.score) {
                    bestLine = story
                    if Self.isRealOpportunity(story, line: best, snapshot: snapshot, player: player, lastMoveUCI: inputs.lastMoveUCI, previous: inputs.analysisBefore) {
                        opportunity = story
                    }
                }
            }
        case .gameStart, .gameOver:
            break
        }

        let playerWin = inputs.analysisNow?.winProbabilityForSideToMove.map { snapshot.sideToMove == player ? $0 : 100 - $0 }

        let themeTags = Set(themes.flatMap(Self.principleTags(forTheme:)))
            .union(assessment?.quality == .great ? ["critical_moment"] : [])
        var principles = knowledge.principles(tagged: themeTags, phase: features.phase, limit: 2)
        if principles.count < 2 {
            let extra = knowledge.principles(
                tagged: featureTags(features, player: player, plyCount: plyCount),
                phase: features.phase, limit: 4
            )
            for principle in extra where !principles.contains(principle) && principles.count < 2 {
                principles.append(principle)
            }
        }

        var guides: [MotifGuide] = []
        for story in [bestLine, refutation, threat, opportunity].compactMap({ $0 }) {
            guard let lead = LineStoryteller.leadMotif(story.motifs, for: story.side),
                  lead.motif.kind != .capture, lead.motif.kind != .check,
                  let guide = knowledge.guide(for: lead.motif.kind), !guides.contains(guide)
            else { continue }
            guides.append(guide)
        }
        if !leftHanging.isEmpty, let guide = knowledge.guide(for: .hangingPiece), !guides.contains(guide) {
            guides.insert(guide, at: 0)
        }

        var showable: [ShowableLine] = []
        func add(_ id: String, _ label: String, _ story: LineStory?) {
            guard let story, !story.moves.isEmpty else { return }
            showable.append(ShowableLine(id: id, label: label, san: story.moves, uci: story.uci))
        }
        add("best", "Best move", bestLine)
        add("refutation", "Opponent's answer", refutation)
        add("threat", "Opponent's threat", threat)
        add("opportunity", "Your chance", opportunity)
        if inputs.kind == .playerMove, let uci = inputs.lastMoveUCI, let san = lastMoveSAN {
            showable.append(ShowableLine(id: "played", label: "Your move", san: [san], uci: [uci]))
        }
        if let candidate = inputs.candidates.first {
            showable.append(ShowableLine(
                id: "candidate", label: candidate.san,
                san: [candidate.san] + (candidate.reply?.moves ?? []),
                uci: [candidate.uci] + (candidate.reply?.uci ?? [])
            ))
        }

        var mentionable: [String] = []
        for story in [playedLine, bestLine, refutation, threat, opportunity].compactMap({ $0 }) {
            mentionable += story.moves
        }
        for candidate in inputs.candidates {
            mentionable.append(candidate.san)
            mentionable += candidate.reply?.moves ?? []
            if let best = candidate.assessment?.bestSAN { mentionable.append(best) }
        }
        mentionable += [lastMoveSAN, assessment?.bestSAN, assessment?.playedSAN].compactMap { $0 }
        var seen = Set<String>()
        mentionable = mentionable.filter { seen.insert($0).inserted }

        var moment = CoachMoment(
            kind: inputs.kind,
            playerSide: player,
            sideToMove: snapshot.sideToMove,
            moveNumber: snapshot.fullmoveNumber,
            phase: features.phase,
            fen: inputs.fen,
            fenBefore: inputs.fenBefore,
            lastMoveUCI: inputs.lastMoveUCI,
            opening: opening,
            openingIsNew: openingIsNew,
            openingIdeas: openingIdeas,
            lastMove: lastMoveSAN,
            lastMoveBy: beforeSnapshot?.sideToMove,
            assessment: assessment,
            playedLine: playedLine,
            leftHanging: leftHanging,
            bestLine: bestLine,
            refutation: refutation,
            threat: threat,
            opportunity: opportunity,
            features: features,
            playerWinProbability: playerWin,
            mistakeThemes: themes,
            principles: principles,
            motifGuides: Array(guides.prefix(2)),
            endgameGuide: features.endgameType.flatMap { knowledge.guide(for: $0) },
            recurringThemes: profile.recurringThemes(),
            gamesPlayed: profile.gamesPlayed,
            hintLevel: inputs.hintLevel,
            question: inputs.question,
            candidates: inputs.candidates,
            recentCoachLines: Array(inputs.recentCoachLines.suffix(3)),
            showableLines: showable,
            mentionableMoves: mentionable,
            result: inputs.result,
            lessonNotes: inputs.lessonNotes
        )
        moment.playerScore = inputs.analysisNow?.best.map { snapshot.sideToMove == player ? $0.score : $0.score.negated }
        if let fenBefore = inputs.fenBefore, let uci = inputs.lastMoveUCI {
            moment.isObviousMove = MoveObviousness.isObvious(fenBefore: fenBefore, uci: uci,
                                                             positionBeforeOpponent: inputs.gameFENs.dropLast(2).last)
                || MoveObviousness.takesFreePawn(fenBefore: fenBefore, uci: uci)
            moment.tookFreePiece = !moment.isObviousMove && MoveObviousness.takesFreePiece(fenBefore: fenBefore, uci: uci)
        }
        return moment
    }

    // MARK: Themes and tags

    func mistakeThemes(
        leftHanging: [Motif], best: LineStory?, refutation: LineStory?, priorThreatUCI: String?,
        features: PositionFeatures, player: Side, plyCount: Int
    ) -> [String] {
        var themes: [String] = []
        if !leftHanging.isEmpty { themes.append("hanging_piece") }
        if let best, let lead = LineStoryteller.leadMotif(best.motifs, for: best.side) {
            if lead.motif.kind == .checkmate || lead.motif.kind == .backRankMate || Self.isMateScore(best.score) {
                themes.append("missed_mate")
            } else if Self.tacticalKinds.contains(lead.motif.kind), best.materialSwing >= 2 {
                // Only a tactic that wins something counts; a forcing line that just holds the balance is defence.
                themes.append("missed_tactic")
            }
        }
        if let refutation {
            if let priorThreatUCI, refutation.uci.first == priorThreatUCI {
                themes.append("missed_threat")
            }
            if refutation.deliversMate || Self.isMateScore(refutation.score) {
                themes.append("allowed_mate")
                if refutation.motifs.contains(where: { $0.motif.kind == .backRankMate }) { themes.append("back_rank") }
            } else if let lead = LineStoryteller.leadMotif(refutation.motifs, for: refutation.side),
                      Self.tacticalKinds.contains(lead.motif.kind) {
                themes.append("allowed_tactic")
            }
        }
        let mine = features.features(for: player)
        if features.phase == .opening {
            if plyCount >= 12 && mine.undevelopedMinors.count >= 2 { themes.append("undeveloped_pieces") }
            if plyCount <= 14 && mine.queenHasMoved { themes.append("early_queen") }
        }
        if features.phase == .endgame { themes.append("endgame_technique") }
        var seen = Set<String>()
        return themes.filter { seen.insert($0).inserted }
    }

    static func principleTags(forTheme theme: String) -> [String] {
        switch theme {
        case "hanging_piece": ["hanging_piece", "blunder_check"]
        case "missed_tactic": ["missed_tactic"]
        case "missed_mate": ["missed_tactic", "critical_moment"]
        case "allowed_tactic", "allowed_mate": ["blunder_check"]
        case "missed_threat": ["opponent_threat"]
        case "back_rank": ["back_rank"]
        case "endgame_technique": ["king_activity"]
        default: [theme]
        }
    }

    func featureTags(_ features: PositionFeatures, player: Side, plyCount: Int) -> Set<String> {
        let mine = features.features(for: player)
        let theirs = features.features(for: player.opponent)
        var tags = Set<String>()
        switch features.phase {
        case .opening:
            if plyCount >= 12 && mine.undevelopedMinors.count >= 2 { tags.insert("undeveloped_pieces") }
            if plyCount >= 16 && !mine.hasCastled && mine.canStillCastle { tags.insert("king_not_castled") }
            if plyCount <= 14 && mine.queenHasMoved { tags.insert("early_queen") }
        case .middlegame:
            if mine.hasCastled && mine.kingShelterPawns <= 1 { tags.insert("weak_king_shelter") }
            if !features.openFiles.isEmpty && mine.rooksOnOpenFiles.isEmpty { tags.insert("open_file") }
            if !mine.isolatedPawns.isEmpty { tags.insert("isolated_pawn") }
            if !mine.doubledPawnFiles.isEmpty { tags.insert("doubled_pawns") }
            if mine.hasBishopPair && !theirs.hasBishopPair { tags.insert("bishop_pair") }
        case .endgame:
            tags.insert("king_activity")
        }
        if !mine.passedPawns.isEmpty || !theirs.passedPawns.isEmpty { tags.insert("passed_pawn") }
        let balance = player == .white ? features.materialBalance : -features.materialBalance
        if balance >= 2 { tags.insert("material_ahead") }
        if balance <= -2 { tags.insert("material_behind") }
        return tags
    }

    static let concreteFirstMoveKinds: Set<MotifKind> = [
        .fork, .skewer, .pin, .discoveredAttack, .discoveredCheck, .doubleCheck, .checkmate, .backRankMate, .capture,
    ]

    /// A threat worth mentioning: if the student passed, the opponent's best line mates, or wins material with a
    /// concrete first move and makes a real difference to the game.
    static func isRealThreat(_ story: LineStory, line: EngineLine, now: EngineAnalysis?) -> Bool {
        if story.deliversMate || isMateScore(line.score) { return true }
        let ifPassed = WinProbability.forSideToMove(line.score)
        let current = now?.winProbabilityForSideToMove.map { 100 - $0 } ?? 50
        guard ifPassed - current >= 12, story.materialSwing >= 2 else { return false }
        return story.motifs.contains { $0.ply == 0 && $0.motif.side == story.side && concreteFirstMoveKinds.contains($0.motif.kind) }
    }

    /// An opportunity worth pointing out: the student is not in check, the best line leaves them clearly better, it
    /// is not simply taking back a piece that was just captured, and the opponent's last move is what made it possible.
    /// `previous` is the analysis of the position before the opponent's move.
    static func isRealOpportunity(
        _ story: LineStory, line: EngineLine, snapshot: Snapshot, player: Side, lastMoveUCI: String?, previous: EngineAnalysis?
    ) -> Bool {
        guard !snapshot.isInCheck(player) else { return false }
        let mates = story.deliversMate || isMateScore(line.score)
        let winNow = WinProbability.forSideToMove(line.score)
        if !mates {
            guard winNow >= 65, story.materialSwing >= 2 else { return false }
            if let last = lastMoveUCI, let first = story.uci.first, last.dropFirst(2).prefix(2) == first.dropFirst(2).prefix(2) {
                return false
            }
        }
        if let previous, previous.sideToMove == player.opponent, let opponentWin = previous.winProbabilityForSideToMove {
            return winNow - (100 - opponentWin) >= 12
        }
        return true
    }

    static func isMateScore(_ score: EngineScore?) -> Bool {
        if case .mate(let moves)? = score { return moves > 0 }
        return false
    }
}
