import Foundation

/// How a highlighted piece or square relates to the student.
public enum HighlightRole: String, Codable, Sendable, CaseIterable {
    /// The student's piece that is at risk.
    case yours
    /// The opponent's piece that threatens something.
    case danger
    /// An opponent's piece the student can win.
    case target
    /// The student's piece or square involved in a good idea.
    case idea
}

/// A piece or square the coach can talk about and point at.
public struct BoardRef: Codable, Sendable, Hashable {
    public var id: String
    public var phrase: String
    public var square: Int
    public var role: HighlightRole
}

/// An arrow between two refs.
public struct ArrowRef: Codable, Sendable, Hashable {
    public var fromID: String
    public var toID: String
    public var role: HighlightRole
}

/// One moment in plain language: what happened, why it matters, and what to point at.
/// This is everything a language model or the built-in coach receives.
public struct CoachBrief: Sendable {
    public var kind: MomentKind
    public var situation: String
    public var facts: [String] = []
    /// The better move, as an instruction such as "move your right knight back".
    public var suggestion: String?
    /// The better move in engine notation, and the position it is played from, so the board can show it.
    public var suggestionUCI: String?
    public var suggestionFEN: String?
    public var habit: String?
    public var question: String?
    public var hintLevel: Int?
    public var refs: [BoardRef] = []
    public var highlights: [String] = []
    public var arrow: ArrowRef?
    /// What the moment is about, for example "hanging_piece", "threat:e4" or "praise:castle".
    /// The part before a colon is the topic family; both are remembered to avoid repeating topics.
    public var topic: String?
    /// Whether there is a concrete reason the student can see on the board.
    public var isConcrete = false
    /// 0 for nothing at stake, 1 for a teaching moment, up to 4 when checkmate is involved.
    public var severity = 0
    public var isReminder = false
    public var quality: MoveQuality?
    public var recentLines: [String] = []
    public var openingName: String?
    /// Whether the student is learning notation, so square names are welcome.
    public var notation = false

    public init(kind: MomentKind, situation: String) {
        self.kind = kind
        self.situation = situation
    }

    public func ref(id: String) -> BoardRef? {
        refs.first { $0.id == id }
    }
}

/// Collects refs and hands out stable ids.
struct RefCollector {
    private(set) var refs: [BoardRef] = []

    /// Registers a square and returns its id. A square registered twice keeps its first phrase and role.
    mutating func add(_ square: Int, phrase: String, role: HighlightRole) -> String {
        if let existing = refs.first(where: { $0.square == square }) { return existing.id }
        let id = "r\(refs.count + 1)"
        refs.append(BoardRef(id: id, phrase: phrase, square: square, role: role))
        return id
    }

    func ref(id: String) -> BoardRef? {
        refs.first { $0.id == id }
    }
}

/// Turns a `CoachMoment` into a `CoachBrief`: engine lines become plain sentences about the pieces involved.
public struct BriefBuilder: Sendable {
    enum Tense {
        case can
        case could
        case threatens
        /// The student's move that was just played, told as something they did.
        case played
    }

    struct Explanation {
        var text: String
        var ids: [String]
        var arrow: ArrowRef?
        var kind: MotifKind?
        /// What the move achieves, as an infinitive without the piece or its route, for example "attack your queen
        /// and your rook at once". Lets a hint name the move first and then say why.
        var reason: String?
        /// What the tactic wins, for example ", winning a piece", or empty.
        var gain = ""

        var isTactical: Bool {
            guard let kind else { return false }
            return MomentBuilder.tacticalKinds.contains(kind) || kind == .checkmate || kind == .backRankMate
        }
    }

    /// Whether square names are added for a student learning notation.
    public let notation: Bool

    static let gainKinds: Set<MotifKind> = [.capture, .fork, .skewer, .pin, .discoveredAttack, .doubleCheck]

    /// The strategy idea the current lesson is about, which comes first when it applies.
    public let focus: String?
    /// Topics not to bring up, such as strategy ideas already explained this game, or "strategy" for all of them.
    public let avoid: Set<String>

    public init(notation: Bool = false, focus: String? = nil, avoid: Set<String> = []) {
        self.notation = notation
        self.focus = focus
        self.avoid = avoid
    }

    public static func build(
        from moment: CoachMoment, recentLines: [String], notation: Bool = false, focus: String? = nil, avoid: Set<String> = []
    ) -> CoachBrief {
        BriefBuilder(notation: notation, focus: focus, avoid: avoid).build(from: moment, recentLines: recentLines)
    }

    /// Why the first move of `line` works, as a statement such as "Your queen on h5 can go to g6 and attack ...".
    public func explanation(of line: LineStory, from fen: String, student: Side) -> String? {
        var refs = RefCollector()
        if line.deliversMate || Self.isMate(line.score) {
            return mateFact(line, startFEN: fen, student: student, tense: .can, refs: &refs)?.text
        }
        return explain(line, startFEN: fen, student: student, tense: .can, refs: &refs)?.text
    }

    /// The opponent's answer to the student's move `played` from `fenBefore`, in words. A capture that is only
    /// taken back on the same square is a trade, not a lost piece, so it gets no explanation unless the whole
    /// exchange still loses material.
    public func explanation(ofReply line: LineStory, to played: String, before fenBefore: String, student: Side) -> String? {
        guard let snapshot = Snapshot(fen: fenBefore), let after = snapshot.applying(uci: played) else { return nil }
        let playedTo = played.dropFirst(2).prefix(2)
        let playedCaptures = Squares.parse(playedTo).flatMap { snapshot[$0] } != nil
        if playedCaptures, !line.deliversMate, !Self.isMate(line.score), line.uci.first?.dropFirst(2).prefix(2) == playedTo,
           let exchange = LineStoryteller.story(fen: fenBefore, uci: [played] + line.uci), exchange.materialSwing > -2 {
            return nil
        }
        return explanation(of: line, from: after.fen, student: student)
    }

    /// Whether the student's best move now wins material or starts a tactic, in which case a quiet plan would be
    /// the wrong advice.
    static func hasTacticalChance(_ moment: CoachMoment) -> Bool {
        guard let line = moment.opportunity ?? moment.bestLine else { return false }
        if line.deliversMate || isMate(line.score) || line.materialSwing >= 2 { return true }
        return line.motifs.contains { $0.ply == 0 && $0.motif.side == line.side && MomentBuilder.tacticalKinds.contains($0.motif.kind) }
    }

    /// The first strategy idea for the student that has not been explained yet.
    func strategyTip(for moment: CoachMoment, snapshot: Snapshot) -> StrategyTip? {
        guard !avoid.contains("strategy") else { return nil }
        let advisor = StrategyAdvisor(snapshot: snapshot, features: moment.features, student: moment.playerSide, notation: notation)
        return advisor.tips(focus: focus).first { !avoid.contains("strategy:\($0.id)") }
    }

    func apply(_ tip: StrategyTip, to brief: inout CoachBrief, refs: inout RefCollector) {
        brief.facts.append(tip.text)
        let ids = tip.marks.map { refs.add($0.square, phrase: $0.phrase, role: $0.role) }
        brief.highlights = ids
        if let first = ids.first, let target = tip.arrowTo, let mark = tip.marks.first, mark.square != target {
            let toID = refs.add(target, phrase: notation ? Squares.name(target) : "that square", role: mark.role)
            brief.arrow = ArrowRef(fromID: first, toID: toID, role: mark.role)
        }
        brief.topic = "strategy:\(tip.id)"
        brief.isConcrete = true
    }

    public func build(from moment: CoachMoment, recentLines: [String]) -> CoachBrief {
        var brief = CoachBrief(kind: moment.kind, situation: "")
        brief.recentLines = Array(recentLines.suffix(3))
        brief.quality = moment.assessment?.quality
        brief.notation = notation
        var refs = RefCollector()
        switch moment.kind {
        case .gameStart:
            brief.situation = "The game is about to start."
            brief.isConcrete = true
            brief.facts.append(moment.playerSide == .white
                ? "You have the white pieces, so you move first."
                : "You have the black pieces, so your opponent moves first.")
            if !moment.lessonNotes.isEmpty {
                brief.facts += moment.lessonNotes
            } else if notation, moment.gamesPlayed == 0 {
                brief.facts.append(Self.notationIntro)
            } else {
                brief.facts.append(Self.openingTip(recurring: moment.recurringThemes))
            }
        case .gameOver:
            brief.situation = moment.result ?? "The game is over"
            brief.facts += moment.lessonNotes
            brief.isConcrete = true
        case .playerMove:
            describePlayerMove(moment, into: &brief, refs: &refs)
        case .opponentMove:
            describeOpponentMove(moment, into: &brief, refs: &refs)
        case .hint:
            describeHint(moment, into: &brief, refs: &refs)
        case .question:
            describeQuestion(moment, into: &brief, refs: &refs)
        }
        brief.refs = refs.refs
        if moment.openingIsNew { brief.openingName = moment.opening?.family }
        return brief
    }

    func describer(_ snapshot: Snapshot, _ student: Side) -> PlainDescriber {
        PlainDescriber(snapshot: snapshot, student: student, notation: notation)
    }

    // MARK: The student's move

    func describePlayerMove(_ moment: CoachMoment, into brief: inout CoachBrief, refs: inout RefCollector) {
        guard let assessment = moment.assessment, let after = Snapshot(fen: moment.fen) else { return }
        let student = moment.playerSide
        switch assessment.quality {
        case .blunder, .mistake, .inaccuracy:
            let article = assessment.quality == .inaccuracy ? "an" : "a"
            brief.situation = "The student's last move was \(article) \(assessment.quality.rawValue)."
            brief.severity = assessment.quality.severity - 1

            let capturedByMove: PieceKind? = {
                guard let fenBefore = moment.fenBefore, let uci = moment.lastMoveUCI, let before = Snapshot(fen: fenBefore),
                      let to = Squares.parse(uci.dropFirst(2).prefix(2)) else { return nil }
                return before[to]?.kind
            }()
            let movedTo = moment.lastMoveUCI.flatMap { Squares.parse($0.dropFirst(2).prefix(2)) }
            if let hanging = moment.leftHanging.first, let explained = hangingFact(hanging, in: after, student: student, refs: &refs,
                                                                                 tradeFor: hanging.squares.first.flatMap(Squares.parse) == movedTo ? capturedByMove : nil) {
                apply(explained, to: &brief)
                brief.topic = "hanging_piece"
            } else if let refutation = moment.refutation, !(refutation.deliversMate || Self.isMate(refutation.score)),
                      let trapped = trappedFact(refutation, after: after, student: student, refs: &refs) {
                apply(trapped, to: &brief)
                brief.topic = "allowed_trap"
            } else if let refutation = moment.refutation {
                if refutation.deliversMate || Self.isMate(refutation.score) {
                    if var explained = mateFact(refutation, startFEN: moment.fen, student: student, tense: .can, refs: &refs) {
                        if brief.recentLines.contains(where: { $0.contains("threatening checkmate") }) {
                            explained.text = "That's the checkmate threat I warned you about."
                        }
                        apply(explained, to: &brief)
                        brief.topic = "allowed_mate"
                        brief.severity = 4
                    }
                } else if let explained = explain(refutation, startFEN: moment.fen, student: student, tense: .can, refs: &refs),
                          explained.isTactical || refutation.materialSwing >= 2,
                          !(explained.kind == .capture && capturedByMove != nil
                            && refutation.uci.first.flatMap { Squares.parse($0.dropFirst(2).prefix(2)) } == movedTo) {
                    var adjusted = explained
                    adjusted.text = Self.repeats(explained.text, in: brief.recentLines)
                        ? "That's the threat I pointed out, and it still works."
                        : "Now " + PlainDescriber.clause(explained.text)
                    apply(adjusted, to: &brief)
                    brief.topic = explained.isTactical ? "allowed_\(explained.kind?.rawValue ?? "tactic")" : "allowed_material"
                }
            }

            if brief.topic == nil, let best = moment.bestLine, let fenBefore = moment.fenBefore {
                if best.deliversMate || Self.isMate(best.score) {
                    if let explained = mateFact(best, startFEN: fenBefore, student: student, tense: .could, refs: &refs) {
                        apply(explained, to: &brief)
                        brief.topic = "missed_mate"
                        brief.severity = max(brief.severity, 3)
                    }
                } else if let explained = explain(best, startFEN: fenBefore, student: student, tense: .could, refs: &refs),
                          explained.isTactical || best.materialSwing >= 2 {
                    var adjusted = explained
                    adjusted.text = Self.repeats(explained.text, in: brief.recentLines)
                        ? "You had the chance I hinted at."
                        : "You had a chance: " + PlainDescriber.clause(explained.text)
                    apply(adjusted, to: &brief)
                    brief.topic = "missed_tactic"
                }
            }

            if brief.topic == nil, assessment.quality == .mistake || assessment.quality == .blunder {
                let drop = Int((assessment.loss).rounded())
                let worse = drop >= 25 ? "That move made your position a lot worse" : "That move made your position worse"
                // No single trick, but the opponent's best reply still says what the move allowed.
                if let refutation = moment.refutation,
                   let explained = explain(refutation, startFEN: moment.fen, student: student, tense: .can, refs: &refs) {
                    brief.facts.append(worse + ": now " + PlainDescriber.clause(explained.text))
                    brief.highlights = explained.ids
                    brief.arrow = explained.arrow
                    brief.isConcrete = true
                } else if let reply = moment.refutation?.uci.first, let replied = after.applying(uci: reply),
                          let from = Squares.parse(reply.prefix(2)), let to = Squares.parse(reply.dropFirst(2).prefix(2)) {
                    // The reply as a plain move, with the student's pieces it goes after.
                    let now = describer(after, student)
                    let mover = now.piece(at: from)
                    let destination = notation ? Squares.name(to) : now.place(to)
                    let targets = replied.squares(of: student).filter { square in
                        guard let piece = replied[square], piece.kind != .pawn, piece.kind != .king else { return false }
                        return replied.attackers(of: square, by: student.opponent).contains(to)
                    }
                    let fromID = refs.add(from, phrase: mover, role: .danger)
                    let toID = refs.add(to, phrase: destination, role: .danger)
                    var text = worse + ": now \(mover) can go to \(destination)"
                    if let target = targets.first {
                        let phrase = describer(replied, student).piece(at: target)
                        brief.highlights = [fromID, refs.add(target, phrase: phrase, role: .yours)]
                        text += ", aiming at \(phrase)"
                    } else {
                        brief.highlights = [fromID]
                    }
                    brief.facts.append(text + ".")
                    brief.arrow = ArrowRef(fromID: fromID, toID: toID, role: .danger)
                    brief.isConcrete = true
                } else {
                    brief.facts.append(worse + ", though not because of one quick trick.")
                }
                brief.topic = "position_worse"
            }

            if let topic = brief.topic, let first = moment.bestLine?.uci.first, let fenBefore = moment.fenBefore,
               let before = Snapshot(fen: fenBefore) {
                if !topic.hasPrefix("missed") {
                    brief.suggestion = describer(before, student).move(first)
                }
                brief.suggestionUCI = first
                brief.suggestionFEN = fenBefore
            }
            brief.habit = brief.topic.map(Self.habit(for:))
        case _ where GameStanding.studentIsLost(moment.playerScore):
            // In a lost position the best try is still lost: no praise for it. (Errors are handled above.)
            brief.situation = "The student made the most stubborn defence in a lost position."
        case .great where moment.isObviousMove:
            // The only good move, but an obvious one, such as a recapture: nothing to praise.
            brief.situation = "The student made a natural move."
        case .great where moment.tookFreePiece:
            brief.situation = "The student took a piece that was free."
            brief.topic = "praise:free_piece"
            if let fenBefore = moment.fenBefore, let uci = moment.lastMoveUCI, let before = Snapshot(fen: fenBefore),
               let to = Squares.parse(uci.dropFirst(2).prefix(2)), let victim = before[to] {
                brief.isConcrete = true
                brief.facts.append("\(victim.side.rawValue)'s \(victim.kind.rawValue) on \(Squares.name(to)) was loose, so taking it was right.")
            }
        case .great:
            brief.situation = "The student found the only good move."
            brief.topic = "praise:only_move"
            brief.isConcrete = true
            if let best = moment.bestLine, let fenBefore = moment.fenBefore,
               let explained = explain(best, startFEN: fenBefore, student: student, tense: .can, refs: &refs), explained.isTactical {
                brief.facts.append(explained.text)
                brief.highlights = explained.ids
            }
        case .book, .best, .excellent, .good:
            brief.situation = "The student played a good move."
            if !moment.isObviousMove { describePraise(moment, into: &brief, refs: &refs) }
        }
    }

    /// A concrete reason the student's good move was good, so praise teaches something.
    func describePraise(_ moment: CoachMoment, into brief: inout CoachBrief, refs: inout RefCollector) {
        guard let fenBefore = moment.fenBefore,
              let before = Snapshot(fen: fenBefore),
              let after = Snapshot(fen: moment.fen),
              let uci = moment.lastMoveUCI,
              let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = before[from]
        else { return }
        let student = moment.playerSide
        let afterDescriber = describer(after, student)
        let beforeDescriber = describer(before, student)

        if let played = moment.playedLine,
           let lead = LineStoryteller.leadMotif(played.motifs, for: played.side),
           MomentBuilder.tacticalKinds.contains(lead.motif.kind),
           let explained = explain(played, startFEN: fenBefore, student: student, tense: .played, refs: &refs) {
            let openers = ["Good move.", "Well played.", "Good idea.", "Sharp."]
            brief.facts.append(openers[(moment.moveNumber + moment.fen.count) % openers.count] + " " + explained.text)
            brief.highlights = explained.ids
            brief.topic = "praise:tactic"
        } else if mover.kind == .king, abs(Squares.file(to) - Squares.file(from)) == 2 {
            brief.facts.append("Good. Castling tucks your king away and brings your rook into the game.")
            brief.highlights = [refs.add(to, phrase: afterDescriber.piece(at: to), role: .idea)]
            brief.topic = "praise:castle"
        } else if let victim = before[to], victim.kind.value >= 3, moment.tookFreePiece,
                  moment.assessment?.quality == .best || moment.assessment?.quality == .excellent {
            // Only a piece that was loose is won; taking a defended one is a trade.
            brief.facts.append("Good capture. Taking \(beforeDescriber.piece(at: to)) wins material.")
            brief.highlights = [refs.add(to, phrase: afterDescriber.piece(at: to), role: .idea)]
            brief.topic = "praise:capture"
        } else if let taker = after.attackers(of: to, by: student.opponent).first {
            // A piece that can be taken where it landed isn't praised for its square: a capture there is a trade,
            // and anything else would only invite trouble.
            guard before[to] != nil else { return }
            brief.facts.append("Good. That's a fair trade: \(afterDescriber.piece(at: taker)) can take back, and the trade suits you.")
            brief.highlights = [refs.add(to, phrase: afterDescriber.piece(at: to), role: .idea)]
            brief.topic = "praise:trade"
        } else if moment.phase == .opening, mover.kind.isMinor, beforeDescriber.ownDepth(from, for: mover.side) == 0 {
            brief.facts.append("Good development. \(PlainDescriber.sentence(afterDescriber.piece(at: to))) is out and working toward the center.")
            brief.highlights = [refs.add(to, phrase: afterDescriber.piece(at: to), role: .idea)]
            brief.topic = "praise:develop"
        } else if moment.phase == .opening, mover.kind == .pawn,
                  [3, 4].contains(Squares.file(to)), [3, 4].contains(Squares.rank(to)) {
            let pawn = notation ? PlainDescriber.sentence(afterDescriber.piece(at: to)) : "That pawn"
            let lines = ["Good. \(pawn) takes space in the center.",
                         "\(pawn) claims the center and opens lines for your pieces.",
                         "A pawn in the middle: it gives your knights and bishops room to come out."]
            brief.facts.append(lines[(moment.moveNumber + moment.fen.count) % lines.count])
            brief.highlights = [refs.add(to, phrase: afterDescriber.piece(at: to), role: .idea)]
            brief.topic = "praise:center"
        } else if case .mate(let moves)? = moment.playerScore, moves > 0, moves <= 3, !after.isInCheck(student.opponent) {
            // A quiet move that sets up a forced mate: that is the reason, not general activity.
            brief.facts.append("Good. That closes the net: checkmate is coming in \(moves == 1 ? "one more move" : "\(moves) moves").")
            if let king = after.kingSquare(of: student.opponent) {
                brief.highlights = [refs.add(king, phrase: afterDescriber.piece(at: king), role: .target)]
            }
            brief.topic = "praise:mating_net"
        } else if moment.assessment?.quality == .best {
            // A strong move with no single headline reason still deserves to be noticed.
            let lines = ["Good move. That's exactly what I'd have played.", 
                         "Exactly right.", "Spot on.", "That's the move."]
            brief.facts.append(lines[(moment.moveNumber + Int(moment.fen.count)) % lines.count])
            brief.highlights = [refs.add(to, phrase: afterDescriber.piece(at: to), role: .idea)]
            brief.topic = "praise:best"
        } else {
            return
        }
        brief.isConcrete = true
    }

    // MARK: The opponent's move

    func describeOpponentMove(_ moment: CoachMoment, into brief: inout CoachBrief, refs: inout RefCollector) {
        let student = moment.playerSide
        brief.situation = "The opponent just moved and it is the student's turn."
        guard let snapshot = Snapshot(fen: moment.fen) else { return }
        let current = describer(snapshot, student)

        if let threat = moment.threat, let passed = snapshot.passingTurn()?.fen {
            let mate = threat.deliversMate || Self.isMate(threat.score)
            let explained = mate
                ? mateFact(threat, startFEN: passed, student: student, tense: .threatens, refs: &refs)
                : explain(threat, startFEN: passed, student: student, tense: .threatens, refs: &refs)
            if let explained {
                apply(explained, to: &brief)
                let target = explained.ids.compactMap { refs.ref(id: $0) }.first { $0.role == .yours }
                brief.topic = mate ? "threat_mate" : "threat:\(target.map { Squares.name($0.square) } ?? threat.uci.first ?? "")"
                brief.severity = mate ? 4 : (threat.materialSwing >= 3 ? 3 : 2)
                brief.habit = Self.habit(for: "threat")
                return
            }
        }

        if let opportunity = moment.opportunity {
            let mate = opportunity.deliversMate || Self.isMate(opportunity.score)
            if mate, let king = snapshot.kingSquare(of: student.opponent) {
                let id = refs.add(king, phrase: current.piece(at: king), role: .target)
                brief.facts.append("There's a way to checkmate from here. Take a good look at \(student.opponent.rawValue)'s king.")
                brief.highlights = [id]
            } else if let target = Self.opportunityTarget(opportunity, in: snapshot, student: student) {
                let phrase = current.piece(at: target)
                brief.facts.append("There's something to win here. Take a good look at \(phrase).")
                brief.highlights = [refs.add(target, phrase: phrase, role: .target)]
            }
            if !brief.facts.isEmpty {
                brief.topic = "opportunity"
                brief.isConcrete = true
                brief.severity = mate || opportunity.materialSwing >= 5 ? 3 : 2
                return
            }
        }

        describeQuietMoment(moment, snapshot: snapshot, into: &brief, refs: &refs)
    }

    /// Nothing urgent: a principle the position calls for, or what the opponent's last move was about.
    func describeQuietMoment(_ moment: CoachMoment, snapshot: Snapshot, into brief: inout CoachBrief, refs: inout RefCollector) {
        let student = moment.playerSide
        let current = describer(snapshot, student)
        let mine = moment.features.features(for: student)
        // Once the game is decided, general advice about castling, development or strategy is beside the point.
        let decided = moment.playerScore.map { abs(GameStanding.centipawns($0)) >= 300 } ?? false

        if !decided, moment.phase != .endgame, !mine.hasCastled, mine.canStillCastle, snapshot.plyCount >= 14,
           let king = snapshot.kingSquare(of: student) {
            brief.facts.append("Your king is still in the middle of the board. Castling soon would keep it safe.")
            brief.highlights = [refs.add(king, phrase: current.piece(at: king), role: .yours)]
            brief.topic = "principle:castle"
        } else if !decided, moment.phase == .opening, snapshot.plyCount >= 12, mine.undevelopedMinors.count >= 2,
                  let name = mine.undevelopedMinors.first, let home = Squares.parse(name) {
            let phrase = current.piece(at: home)
            brief.facts.append("You still have pieces at home, like \(phrase). Getting them into the game comes first.")
            brief.highlights = [refs.add(home, phrase: phrase, role: .yours)]
            brief.topic = "principle:develop"
        } else if !decided, !Self.hasTacticalChance(moment), let tip = strategyTip(for: moment, snapshot: snapshot) {
            apply(tip, to: &brief, refs: &refs)
            brief.severity = 1
            return
        } else if let uci = moment.lastMoveUCI, let fenBefore = moment.fenBefore, let before = Snapshot(fen: fenBefore),
                  let from = Squares.parse(uci.prefix(2)), let to = Squares.parse(uci.dropFirst(2).prefix(2)),
                  let mover = before[from], mover.kind != .pawn || before[to] != nil,
                  !(mover.kind == .king && abs(Squares.file(to) - Squares.file(from)) == 2) {
            let statement = describer(before, student).move(uci)
            let forcing = before[to] != nil || snapshot.isInCheck(student)
            // A quiet move is worth a word only for what it does: a piece of the student's it now attacks, or a
            // piece of the coach's under attack that it now guards. Otherwise there is nothing to read in it.
            guard let purpose = Self.purpose(of: to, from: from, before: before, after: snapshot, student: student, describer: current) ?? (forcing ? "" : nil) else {
                return
            }
            brief.facts.append(PlainDescriber.sentence(statement) + "." + (purpose.isEmpty ? "" : " " + purpose))
            brief.highlights = [refs.add(to, phrase: current.piece(at: to), role: .danger)]
            let canRecapture = before[to] != nil && !snapshot.attackers(of: to, by: student).isEmpty
            brief.topic = canRecapture ? "opponent_idea:recapture" : (mover.kind == .king ? "opponent_idea:king" : "opponent_idea")
        } else {
            return
        }
        brief.severity = 1
        brief.isConcrete = true
    }

    /// What a move to `to` newly does, in one sentence: the student's most valuable piece it now attacks, or else a
    /// piece of the mover's under attack that it now guards. Nil when it does neither.
    static func purpose(of to: Int, from: Int, before: Snapshot, after: Snapshot, student: Side, describer: PlainDescriber) -> String? {
        let coach = student.opponent
        func newlyCovers(_ square: Int) -> Bool {
            after.attackers(of: square, by: coach).contains(to) && !before.attackers(of: square, by: coach).contains(from)
        }
        let rank: [PieceKind: Int] = [.queen: 5, .rook: 4, .bishop: 3, .knight: 3, .pawn: 1]
        let targets = (0..<64).filter { square in
            guard let piece = after[square], piece.side == student, piece.kind != .king else { return false }
            return newlyCovers(square)
        }
        if let target = targets.max(by: { (rank[after[$0]!.kind] ?? 0) < (rank[after[$1]!.kind] ?? 0) }) {
            return "It now attacks \(describer.piece(at: target))."
        }
        let guarded = (0..<64).filter { square in
            guard square != to, let piece = after[square], piece.side == coach, piece.kind != .king else { return false }
            return !after.attackers(of: square, by: student).isEmpty && newlyCovers(square)
        }
        if let square = guarded.first {
            let attackers = after.attackers(of: square, by: student).map { describer.piece(at: $0) }
            let who = attackers.count == 1 ? attackers[0] + " attacks" : attackers.joined(separator: " and ") + " attack"
            return "It guards \(describer.piece(at: square)), which \(who)."
        }
        return nil
    }

    // MARK: Requests

    func describeHint(_ moment: CoachMoment, into brief: inout CoachBrief, refs: inout RefCollector) {
        let student = moment.playerSide
        let level = moment.hintLevel ?? 1
        brief.hintLevel = level
        brief.situation = "The student asked for a hint, level \(level) of 3."
        brief.isConcrete = true
        brief.topic = "hint"
        guard let snapshot = Snapshot(fen: moment.fen) else { return }
        let current = describer(snapshot, student)

        if level == 1, let threat = moment.threat, let passed = snapshot.passingTurn()?.fen {
            let mate = threat.deliversMate || Self.isMate(threat.score)
            let explained = mate
                ? mateFact(threat, startFEN: passed, student: student, tense: .threatens, refs: &refs)
                : explain(threat, startFEN: passed, student: student, tense: .threatens, refs: &refs)
            if var explained {
                let alreadySaid = brief.recentLines.contains {
                    $0.contains(explained.text) || ReplyVerifier.similarity($0, explained.text) >= 0.6
                }
                if alreadySaid {
                    explained.text = mate
                        ? "First stop the checkmate threat I mentioned. Which of your pieces can defend your king?"
                        : "First deal with the threat I pointed out. What can you do about it?"
                } else {
                    explained.text = "First deal with the threat. " + explained.text
                }
                apply(explained, to: &brief)
                return
            }
        }

        guard let line = moment.opportunity ?? moment.bestLine,
              let first = line.uci.first,
              let from = Squares.parse(first.prefix(2)),
              let to = Squares.parse(first.dropFirst(2).prefix(2))
        else {
            brief.facts.append("Nothing urgent is happening. Find your least active piece and give it a better square.")
            return
        }
        let lead = LineStoryteller.leadMotif(line.motifs, for: line.side)
        switch level {
        case 1:
            let idea = Self.idea(for: lead, line: line, in: snapshot)
            if idea == Self.quietIdea, let tip = strategyTip(for: moment, snapshot: snapshot) {
                apply(tip, to: &brief, refs: &refs)
                brief.topic = "hint"
            } else {
                brief.facts.append(idea)
            }
        case 2:
            let phrase = current.piece(at: from)
            brief.highlights = [refs.add(from, phrase: phrase, role: .idea)]
            brief.facts.append(PlainDescriber.sentence("\(phrase) has a strong move."))
        default:
            let instruction = PlainDescriber.sentence(current.move(first))
            let action = instruction + "."
            if lead?.ply == 0, let explained = explain(line, startFEN: moment.fen, student: student, tense: .can, refs: &refs) {
                var adjusted = explained
                if explained.kind == .capture || explained.kind == .promotion {
                    adjusted.text = instruction + explained.gain + "."
                } else if let reason = explained.reason {
                    adjusted.text = "\(instruction), to \(reason)."
                } else {
                    adjusted.text = "\(action) \(explained.text)"
                }
                apply(adjusted, to: &brief)
            } else {
                let fromID = refs.add(from, phrase: current.piece(at: from), role: .idea)
                let toID = refs.add(to, phrase: snapshot[to] != nil ? current.piece(at: to) : current.place(to), role: .idea)
                brief.facts.append(action)
                brief.highlights = [fromID]
                brief.arrow = ArrowRef(fromID: fromID, toID: toID, role: .idea)
            }
        }
    }

    func describeQuestion(_ moment: CoachMoment, into brief: inout CoachBrief, refs: inout RefCollector) {
        let student = moment.playerSide
        brief.question = moment.question
        brief.situation = "The student asked a question."
        brief.isConcrete = true
        brief.topic = "question"
        guard let snapshot = Snapshot(fen: moment.fen) else { return }
        let current = describer(snapshot, student)

        guard let candidate = moment.candidates.first, let assessment = candidate.assessment,
              let from = Squares.parse(candidate.uci.prefix(2)),
              let to = Squares.parse(candidate.uci.dropFirst(2).prefix(2))
        else {
            if let threat = moment.threat, let passed = snapshot.passingTurn()?.fen,
               let explained = explain(threat, startFEN: passed, student: student, tense: .threatens, refs: &refs) {
                apply(explained, to: &brief)
            }
            return
        }

        let action = current.move(candidate.uci)
        let fromID = refs.add(from, phrase: current.piece(at: from), role: .idea)
        let toID = refs.add(to, phrase: snapshot[to] != nil ? current.piece(at: to) : current.place(to), role: .idea)
        brief.highlights = [fromID]
        brief.arrow = ArrowRef(fromID: fromID, toID: toID, role: assessment.quality.isError ? .danger : .idea)
        switch assessment.quality {
        case .book, .best, .great, .excellent, .good:
            brief.facts.append("If you \(action), that's a good move.")
        case .inaccuracy:
            brief.facts.append("If you \(action), that's playable, but there's something better.")
        case .mistake, .blunder:
            var text = "If you \(action), that's a mistake."
            if let reply = candidate.reply, let afterFEN = snapshot.applying(uci: candidate.uci)?.fen,
               let explained = explain(reply, startFEN: afterFEN, student: student, tense: .can, refs: &refs) {
                text += " \(explained.text)"
                brief.highlights += explained.ids
            }
            brief.facts.append(text)
        }
        if assessment.quality.isError, let best = assessment.bestUCI {
            brief.suggestion = current.move(best)
            brief.suggestionUCI = best
            brief.suggestionFEN = moment.fen
        }
    }

    // MARK: Explanations

    /// Explains the most instructive motif of a line in plain words.
    func explain(_ story: LineStory, startFEN: String, student: Side, tense: Tense, refs: inout RefCollector) -> Explanation? {
        guard var snapshot = Snapshot(fen: startFEN) else { return nil }
        // Only the very next move is described: a tactic further down the engine's line depends on moves the
        // student hasn't seen, and the board around it may have changed by then.
        let immediate = story.motifs.filter { $0.ply == 0 }
        let lead = LineStoryteller.leadMotif(immediate, for: story.side)
            ?? immediate.first { $0.motif.side == story.side && $0.motif.kind == .capture }
        guard let lead, lead.ply < story.uci.count else { return nil }
        for uci in story.uci.prefix(lead.ply) {
            guard let next = snapshot.applying(uci: uci) else { return nil }
            snapshot = next
        }
        let uci = story.uci[lead.ply]
        guard let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = snapshot[from],
              let afterSnapshot = snapshot.applying(uci: uci)
        else { return nil }

        let before = describer(snapshot, student)
        let after = describer(afterSnapshot, student)
        let moverRole: HighlightRole = mover.side == student ? .idea : .danger
        let subject = before.piece(at: from)
        var ids = [refs.add(from, phrase: subject, role: moverRole)]

        func target(_ name: String, in describer: PlainDescriber) -> String? {
            guard let square = Squares.parse(name), let piece = describer.snapshot[square] else { return nil }
            let phrase = describer.piece(at: square)
            ids.append(refs.add(square, phrase: phrase, role: piece.side == student ? .yours : .target))
            return phrase
        }

        func ally(_ name: String) -> String? {
            guard let square = Squares.parse(name), afterSnapshot[square] != nil else { return nil }
            let phrase = after.piece(at: square)
            ids.append(refs.add(square, phrase: phrase, role: moverRole))
            return phrase
        }

        let squares = lead.motif.squares
        let capturedKind = snapshot[to]?.kind
        var approach = ""
        if lead.motif.kind != .capture, snapshot[to] != nil, let victim = target(Squares.name(to), in: before) {
            approach = "take \(victim) and "
        } else if before.notation, lead.motif.kind != .capture {
            approach = "go to \(Squares.name(to)) and "
        }
        let lineMotifs: Set<MotifKind> = [.fork, .pin, .skewer]
        let helper = lineMotifs.contains(lead.motif.kind) && squares.first != Squares.name(to) ? squares.first.flatMap(ally) : nil
        let base: String
        switch lead.motif.kind {
        case .fork:
            let names = squares.dropFirst().compactMap { target($0, in: after) }
            guard names.count >= 2 else { return nil }
            base = helper.map { "let \($0) attack \(PlainDescriber.list(names)) at once" } ?? "attack \(PlainDescriber.list(names)) at once"
        case .pin:
            guard squares.count == 3, let front = target(squares[1], in: after), let back = target(squares[2], in: after) else { return nil }
            base = (helper.map { "let \($0) pin " } ?? "pin ") + "\(front), so it can't move without exposing \(back)"
        case .skewer:
            guard squares.count == 3, let front = target(squares[1], in: after), let back = target(squares[2], in: after) else { return nil }
            base = (helper.map { "let \($0) attack " } ?? "attack ") + "\(front), and when it moves, \(back) behind it can be taken"
        case .discoveredAttack:
            guard squares.count == 2, let slider = ally(squares[0]), let victim = target(squares[1], in: after) else { return nil }
            base = (approach.isEmpty ? "move out of the way and " : "") + "uncover an attack from \(slider) on \(victim)"
        case .discoveredCheck:
            guard let slider = squares.first.flatMap(ally) else { return nil }
            base = (approach.isEmpty ? "move out of the way and " : "") + "uncover a check from \(slider)"
        case .doubleCheck:
            base = "give a double check, so the king has to move"
        case .checkmate:
            base = "give checkmate"
        case .backRankMate:
            base = "give checkmate on the back row, because the king is boxed in by its own pawns"
        case .promotion:
            base = approach.isEmpty ? "reach the last row and become a queen" : "become a queen"
        case .capture:
            guard let victim = target(Squares.name(to), in: before) else { return nil }
            base = "take \(victim)"
        case .threat:
            guard let victim = squares.first.flatMap({ target($0, in: after) }) else { return nil }
            base = "attack \(victim)"
        case .check:
            base = "give check"
        case .hangingPiece:
            return nil
        }

        let destinationID = refs.add(to, phrase: afterSnapshot[to] != nil ? after.piece(at: to) : after.place(to), role: moverRole)
        let verb: String = switch tense {
        case .can: "can"
        case .could: "could"
        case .threatens: "is threatening to"
        case .played: ""
        }
        var gain = ""
        if story.materialSwing >= 2, Self.gainKinds.contains(lead.motif.kind), story.side == mover.side {
            gain = Self.gainSuffix(swing: story.materialSwing, captured: capturedKind)
        }
        return Explanation(
            text: tense == .played ? "You used \(subject) to \(approach)\(base)\(gain)."
                : PlainDescriber.sentence("\(subject) \(verb) \(approach)\(base)\(gain)") + ".",
            ids: ids,
            arrow: ArrowRef(fromID: ids[0], toID: destinationID, role: moverRole),
            kind: lead.motif.kind,
            reason: base + gain,
            gain: gain
        )
    }

    /// A forced mate, described by who mates and which piece starts it.
    func mateFact(_ story: LineStory, startFEN: String, student: Side, tense: Tense, refs: inout RefCollector) -> Explanation? {
        guard let snapshot = Snapshot(fen: startFEN),
              let uci = story.uci.first,
              let from = Squares.parse(uci.prefix(2)),
              let to = Squares.parse(uci.dropFirst(2).prefix(2)),
              let mover = snapshot[from]
        else { return nil }
        let current = describer(snapshot, student)
        let moverIsStudent = mover.side == student
        let role: HighlightRole = moverIsStudent ? .idea : .danger
        let subject = current.piece(at: from)
        let subjectID = refs.add(from, phrase: subject, role: role)
        let toID = refs.add(to, phrase: snapshot[to] != nil ? current.piece(at: to) : current.place(to), role: role)
        var ids = [subjectID]
        if let king = snapshot.kingSquare(of: mover.side.opponent) {
            ids.append(refs.add(king, phrase: current.piece(at: king), role: moverIsStudent ? .target : .yours))
        }
        let opponent = PlainDescriber.sentence(mover.side.rawValue)
        let theirs = current.piece(at: from, ownerWord: "their")
        let text: String = switch tense {
        case .can: moverIsStudent ? "You can force checkmate, starting with \(subject)." : "\(opponent) can now force checkmate, starting with \(theirs)."
        case .could: "You had a way to force checkmate, starting with \(subject)."
        case .threatens: "\(opponent) is threatening checkmate with \(theirs)."
        case .played: "That move starts a forced checkmate."
        }
        return Explanation(text: text, ids: ids, arrow: ArrowRef(fromID: subjectID, toID: toID, role: role), kind: .checkmate)
    }

    /// A piece left loose by the student's move, and the opponent piece that can take it.
    func hangingFact(_ motif: Motif, in snapshot: Snapshot, student: Side, refs: inout RefCollector, tradeFor captured: PieceKind? = nil) -> Explanation? {
        guard let name = motif.squares.first, let square = Squares.parse(name), let piece = snapshot[square] else { return nil }
        let attackers = snapshot.legalAttackers(of: square, by: piece.side.opponent)
        guard let attacker = attackers.min(by: { (snapshot[$0]?.kind.tradeValue ?? 0) < (snapshot[$1]?.kind.tradeValue ?? 0) }) else {
            return nil
        }
        let current = describer(snapshot, student)
        let piecePhrase = current.piece(at: square)
        let attackerPhrase = current.piece(at: attacker)
        let pieceID = refs.add(square, phrase: piecePhrase, role: .yours)
        let attackerID = refs.add(attacker, phrase: attackerPhrase, role: .danger)
        let defended = !snapshot.attackers(of: square, by: piece.side).isEmpty
        let attackerKind = snapshot[attacker]?.kind ?? .pawn
        let text: String
        if let captured {
            text = PlainDescriber.sentence("you took a \(captured.rawValue), but \(attackerPhrase) can take \(piecePhrase) back, so the trade costs you material.")
        } else if !defended {
            text = PlainDescriber.sentence("\(piecePhrase) has no protection, and \(attackerPhrase) can take it.")
        } else if piece.kind.value - attackerKind.value >= 2 {
            text = PlainDescriber.sentence("\(attackerPhrase) can take \(piecePhrase), and you'd only get a \(attackerKind.rawValue) back.")
        } else {
            text = PlainDescriber.sentence("\(attackerPhrase) can take \(piecePhrase), and you lose material in that trade.")
        }
        return Explanation(text: text, ids: [pieceID, attackerID], arrow: ArrowRef(fromID: attackerID, toID: pieceID, role: .danger), kind: .hangingPiece)
    }

    /// The opponent piece the student can win in an opportunity line.
    static func opportunityTarget(_ story: LineStory, in snapshot: Snapshot, student: Side) -> Int? {
        if let first = story.uci.first,
           let to = Squares.parse(first.dropFirst(2).prefix(2)),
           let piece = snapshot[to], piece.side == student.opponent {
            return to
        }
        if let lead = LineStoryteller.leadMotif(story.motifs, for: story.side) {
            for name in lead.motif.squares {
                if let square = Squares.parse(name), let piece = snapshot[square],
                   piece.side == student.opponent, piece.kind != .king {
                    return square
                }
            }
        }
        return nil
    }

    /// A first hint that points at the kind of move to look for, without giving it away. It follows the first move
    /// of the line, so a quiet move is never hinted as a capture.
    static func idea(for lead: PlyMotif?, line: LineStory, in snapshot: Snapshot) -> String {
        if line.deliversMate || isMate(line.score) {
            return "The enemy king is short of squares. Look at every check."
        }
        if let lead, lead.ply == 0 {
            switch lead.motif.kind {
            case .fork: return "Look for a move that attacks two things at once."
            case .pin: return "Look for a way to pin one of your opponent's pieces."
            case .skewer: return "Look for a line that runs through two of your opponent's pieces."
            case .discoveredAttack, .discoveredCheck: return "One of your pieces is blocking another. What happens if it moves?"
            case .doubleCheck: return "Look for a check from two pieces at once."
            case .promotion: return "One of your pawns is close to becoming a queen."
            default: break
            }
        }
        guard let first = line.uci.first, let to = Squares.parse(first.dropFirst(2).prefix(2)) else {
            return "Look at checks, captures and attacks first."
        }
        if snapshot[to] != nil {
            switch line.materialSwing {
            case 3...: return "One of your opponent's pieces can be won. Look at your captures."
            case 1...: return "There's material to win. Look at your captures."
            default: return "Look at your captures first."
            }
        }
        if snapshot.applying(uci: first)?.isInCheck(line.side.opponent) == true {
            return "Look at your checks."
        }
        if let lead, lead.ply == 0, lead.motif.kind == .threat {
            return "Look for a move that attacks one of your opponent's pieces."
        }
        if line.materialSwing >= 2 {
            return "There's a way to win material, and it starts with a quiet move. Which piece can join in?"
        }
        return quietIdea
    }

    static let quietIdea = "There's a move that makes one of your pieces much better. Which one is doing the least?"

    /// One thing to keep in mind this game: half the time the student's own most common mistake, otherwise a
    /// general habit, so the start of each game sounds different.
    static func openingTip(recurring: [String]) -> String {
        if let theme = recurring.first, Bool.random() {
            return "From your recent games: " + PlainDescriber.clause(habit(for: theme == "hanging_piece" ? theme : (theme.hasPrefix("missed") ? "missed_tactic" : "allowed_tactic")))
        }
        let tips = [
            "There's no clock here, so take your time, especially when pieces can be captured.",
            "In the opening, bring out your knights and bishops and castle early.",
            "Before you let go of a piece, check that it's protected.",
            "After every move your opponent makes, ask what it attacks.",
            "On every move, look at checks, captures and attacks first, for both sides.",
            "When nothing urgent is happening, improve your least active piece.",
            "Try to control the middle of the board with your pawns and pieces.",
            "Watch for pieces left without protection, yours and theirs.",
        ]
        return tips.randomElement() ?? tips[0]
    }

    /// How squares are named, said at the start of a student's first games with square names on.
    public static let notationIntro = "Every square has a name, like e4: a letter for the column and a number for the row. You'll see them when you pick up a piece."

    /// Whether one of the coach's recent lines already said the same thing.
    static func repeats(_ text: String, in recent: [String]) -> Bool {
        recent.contains { $0.contains(text) || ReplyVerifier.similarity($0, text) >= 0.6 }
    }

    /// What a tactic wins, in words that match what the student sees taken. Taking a queen or rook needs no suffix.
    static func gainSuffix(swing: Int, captured: PieceKind?) -> String {
        let gain = PlainDescriber.material(swing)
        guard let captured, PlainDescriber.material(captured.value) != gain else { return ", winning \(gain)" }
        return captured == .queen || captured == .rook ? "" : ", winning material"
    }

    static func habit(for topic: String) -> String {
        if topic == "hanging_piece" { return "Before you let go of a piece, check that it's protected." }
        if topic == "allowed_mate" { return "Before each move, make sure your king has a safe square." }
        if topic.hasPrefix("allowed") { return "Before each move, look at what your opponent's pieces can reach next." }
        if topic == "missed_mate" { return "When the enemy king is short of squares, look at every check." }
        if topic.hasPrefix("missed") { return "Look at captures and attacks first; that's where chances hide." }
        if topic.hasPrefix("threat") { return "After every move your opponent makes, ask what it's attacking." }
        return "Take a moment before each move to look at what changed."
    }

    func apply(_ explanation: Explanation, to brief: inout CoachBrief) {
        brief.facts.append(explanation.text)
        brief.highlights = explanation.ids
        brief.arrow = explanation.arrow
        brief.isConcrete = true
    }

    /// The reply attacks a piece that has nowhere safe to go, such as a queen with every square covered.
    func trappedFact(_ refutation: LineStory, after: Snapshot, student: Side, refs: inout RefCollector) -> Explanation? {
        guard let reply = refutation.uci.first, let replied = after.applying(uci: reply),
              let trapped = TacticsDetector.trappedPieces(of: student, in: replied).first, let kind = replied[trapped]?.kind,
              let from = Squares.parse(reply.prefix(2)), let to = Squares.parse(reply.dropFirst(2).prefix(2)) else { return nil }
        let now = describer(after, student)
        let attacker = now.piece(at: from)
        let victim = describer(replied, student).piece(at: trapped)
        let destination = notation ? Squares.name(to) : now.place(to)
        let fromID = refs.add(from, phrase: attacker, role: .danger)
        let toID = refs.add(to, phrase: destination, role: .danger)
        let victimID = refs.add(trapped, phrase: victim, role: .yours)
        return Explanation(text: "Now \(attacker) can go to \(destination) and attack \(victim), and the \(kind.rawValue) has no safe square left.",
                           ids: [fromID, victimID], arrow: ArrowRef(fromID: fromID, toID: toID, role: .danger), kind: nil)
    }

    /// A forced mate close enough to talk about as one: a mate in eleven is a winning position, not a mate threat.
    static func isMate(_ score: EngineScore?) -> Bool {
        if case .mate(let moves)? = score { return (1...3).contains(moves) }
        return false
    }
}
