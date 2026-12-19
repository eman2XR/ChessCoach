import ChessKit
import Foundation
import Testing
@testable import CoachCore

@Suite("Knowledge")
struct KnowledgeTests {
    static let book: OpeningBook? = try? OpeningBook.loadBundled()

    func fen(after sanMoves: [String]) throws -> String {
        var board = Board()
        for san in sanMoves {
            let move = try #require(Move(san: san, position: board.position))
            board.move(pieceAt: move.start, to: move.end)
        }
        return board.position.fen
    }

    @Test func openingBookLoadsAndNamesPositions() throws {
        let book = try #require(Self.book)
        #expect(book.count > 3000)
        let italian = try #require(book.opening(forFEN: try fen(after: ["e4", "e5", "Nf3", "Nc6", "Bc4"])))
        #expect(italian.name.hasPrefix("Italian Game"))
        let sicilian = try #require(book.opening(forFEN: try fen(after: ["e4", "c5"])))
        #expect(sicilian.family == "Sicilian Defense")
    }

    @Test func transpositionsShareAName() throws {
        let book = try #require(Self.book)
        let first = book.opening(forFEN: try fen(after: ["d4", "Nf6", "c4", "e6", "Nc3", "Bb4"]))
        let second = book.opening(forFEN: try fen(after: ["c4", "e6", "Nc3", "Nf6", "d4", "Bb4"]))
        #expect(first != nil)
        #expect(first?.name == second?.name)
        #expect(first?.family == "Nimzo-Indian Defense")
    }

    @Test func knowledgeFilesDecodeAndCoverEveryKind() throws {
        let knowledge = try KnowledgeBase.loadBundled()
        for kind in MotifKind.allCases {
            #expect(knowledge.guide(for: kind) != nil, "missing motif guide for \(kind)")
        }
        for type in EndgameType.allCases {
            #expect(knowledge.guide(for: type) != nil, "missing endgame guide for \(type)")
        }
        #expect(knowledge.principles.count >= 25)
        #expect(knowledge.openings.count >= 30)
    }

    @Test func openingIdeasPreferTheMostSpecificName() throws {
        let knowledge = try KnowledgeBase.loadBundled()
        #expect(knowledge.ideas(forOpeningNamed: "Italian Game: Two Knights Defense, Fried Liver Attack")?.family == "Fried Liver Attack")
        #expect(knowledge.ideas(forOpeningNamed: "Russian Game: Classical Attack")?.family == "Petrov's Defense")
        #expect(knowledge.ideas(forOpeningNamed: "Queen's Gambit Accepted: Old Variation")?.family == "Queen's Gambit Accepted")
        #expect(knowledge.ideas(forOpeningNamed: "Queen's Pawn Game: London System")?.family == "London System")
    }

    @Test func everyBookFamilyWithIdeasIsReachable() throws {
        let book = try #require(Self.book)
        let knowledge = try KnowledgeBase.loadBundled()
        let opening = try #require(book.opening(forFEN: try fen(after: ["e4", "e6", "d4", "d5"])))
        #expect(knowledge.ideas(forOpeningNamed: opening.name)?.family == "French Defense")
    }

    @Test func capturingARookOnItsCornerRemovesThatCastlingRight() throws {
        let position = try fen(after: ["g3", "b6", "Bg2", "Nf6", "Bxa8"])
        #expect(position.split(separator: " ")[2] == "KQk")
    }
}

@Suite("Speech")
struct SpeechTests {
    @Test func spokenNotation() {
        #expect(SpokenNotation.speak(san: "Nxe5+") == "knight takes e5, check")
        #expect(SpokenNotation.speak(san: "O-O") == "castles kingside")
        #expect(SpokenNotation.speak(san: "O-O-O#") == "castles queenside, checkmate")
        #expect(SpokenNotation.speak(san: "exd8=Q#") == "pawn takes d8 promoting to a queen, checkmate")
        #expect(SpokenNotation.speak(san: "Nbd7") == "knight b to d7")
        #expect(SpokenNotation.speak(san: "e4") == "pawn to e4")
        #expect(SpokenNotation.speakable("Play Nf3 now, then O-O.") == "Play knight to f3 now, then castles kingside.")
    }

    @Test func verifierFlagsUnknownMovesButNotSquares() {
        #expect(ReplyVerifier.unknownMoves(in: "Play Nf3, not Bb5+.", allowed: ["Nf3"]) == ["Bb5+"])
        #expect(ReplyVerifier.unknownMoves(in: "The knight on e5 is loose.", allowed: []).isEmpty)
        #expect(ReplyVerifier.unknownMoves(in: "After exd5 you win a pawn.", allowed: ["exd5"]).isEmpty)
    }

    @Test func spokenMovesAreResolvedAgainstTheBoard() {
        let start = Snapshot.startingFEN
        #expect(SpokenMoveParser.candidates(in: "what about knight to f3", fen: start).map(\.san) == ["Nf3"])
        #expect(SpokenMoveParser.candidates(in: "Should I play e4?", fen: start).map(\.san) == ["e4"])
        #expect(SpokenMoveParser.candidates(in: "pawn e four", fen: start).map(\.san) == ["e4"])
        let castling = "r3k2r/pppq1ppp/2npbn2/2b1p3/2B1P3/2NPBN2/PPPQ1PPP/R3K2R w KQkq - 0 8"
        #expect(SpokenMoveParser.candidates(in: "can I castle kingside", fen: castling).map(\.san) == ["O-O"])
    }
}

@Suite("Coach")
struct CoachTests {
    static let builder = MomentBuilder(book: nil, knowledge: (try? KnowledgeBase.loadBundled()) ?? .empty)

    func blunderMoment() throws -> CoachMoment {
        let fenBefore = "4k3/8/3p4/8/8/3N4/8/4K3 w - - 0 1"
        let fenAfter = "4k3/8/3p4/4N3/8/8/8/4K3 b - - 1 1"
        let inputs = MomentInputs(
            kind: .playerMove,
            playerSide: .white,
            fen: fenAfter,
            fenBefore: fenBefore,
            lastMoveUCI: "d3e5",
            analysisBefore: EngineAnalysis(fen: fenBefore, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(320), moves: ["d3f4", "e8e7"]),
                EngineLine(rank: 2, depth: 18, score: .centipawns(300), moves: ["d3b4", "e8e7"]),
            ]),
            analysisNow: EngineAnalysis(fen: fenAfter, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(100), moves: ["d6e5", "e1e2"]),
            ]),
            gameFENs: [fenBefore, fenAfter]
        )
        return try #require(Self.builder.build(inputs, profile: StudentProfile()))
    }

    @Test func blunderMomentCarriesTheFacts() throws {
        let moment = try blunderMoment()
        #expect(moment.assessment?.quality == .blunder)
        #expect(moment.leftHanging.count == 1)
        #expect(moment.mistakeThemes.contains("hanging_piece"))
    }

    @Test func briefSpeaksPlainlyAndPointsAtThePieces() throws {
        let brief = BriefBuilder.build(from: try blunderMoment(), recentLines: [])
        #expect(brief.topic == "hanging_piece")
        #expect(brief.isConcrete)
        #expect(brief.facts.first == "Your knight has no protection, and black's center pawn can take it.")
        #expect(brief.suggestion == "move your knight toward the center")
        #expect(brief.highlights.count == 2)
        #expect(brief.refs.map(\.role).contains(.danger))
        #expect(brief.arrow != nil)
        #expect(!brief.facts.contains { ReplyVerifier.containsNotation($0) })
    }

    @Test func builtInCoachReplyPassesTheChecks() throws {
        let brief = BriefBuilder.build(from: try blunderMoment(), recentLines: [])
        let reply = PlainCoach.reply(for: brief, variant: 0)
        #expect(reply.say.hasPrefix("Careful."))
        #expect(ReplyVerifier.isAcceptable(reply, for: brief))
        #expect(!ReplyVerifier.containsNotation(reply.say))
    }

    @Test func policySpeaksOnceThenReminds() throws {
        let brief = BriefBuilder.build(from: try blunderMoment(), recentLines: [])
        let policy = CoachPolicy(verbosity: .normal)
        var memory = CoachMemory()
        #expect(policy.decide(brief, memory: memory, ply: 10) == .speak)
        memory.record(topic: brief.topic, ply: 10, unprompted: true)
        #expect(policy.decide(brief, memory: memory, ply: 14) == .remind)
        #expect(policy.decide(brief, memory: memory, ply: 30) == .speak)
    }

    @Test func verifierRejectsNotationAndRepeats() throws {
        let brief = BriefBuilder.build(from: try blunderMoment(), recentLines: ["Careful. Your knight has no protection, and black's center pawn can take it."])
        #expect(ReplyVerifier.containsNotation("Play Nf3 now."))
        #expect(ReplyVerifier.containsNotation("The knight on e5 is loose."))
        #expect(!ReplyVerifier.containsNotation("Your right knight is loose."))
        let repeated = CoachReply(say: "Careful. Your knight has no protection, and black's center pawn can take it.")
        #expect(ReplyVerifier.problems(with: repeated, for: brief).contains("repeats a recent line"))
        let unknown = CoachReply(say: "Look at your knight.", highlight: ["r99"])
        #expect(ReplyVerifier.problems(with: unknown, for: brief).contains("unknown highlight"))
    }

    @Test func plainDescriberUsesTheStudentsView() throws {
        let start = try #require(Snapshot(fen: Snapshot.startingFEN))
        let white = PlainDescriber(snapshot: start, student: .white)
        #expect(white.piece(at: try #require(Squares.parse("g1"))) == "your right knight")
        #expect(white.piece(at: try #require(Squares.parse("b8"))) == "black's left knight")
        #expect(white.piece(at: try #require(Squares.parse("e2"))) == "the pawn in front of your king")
        #expect(white.move("g1f3") == "bring your right knight out toward the center")
        #expect(white.move("e2e4") == "push the pawn in front of your king forward two squares")
        let black = PlainDescriber(snapshot: start, student: .black)
        #expect(black.piece(at: try #require(Squares.parse("g8"))) == "your left knight")
    }

    @Test func notationModeNamesBothSquaresOfAMove() throws {
        let start = try #require(Snapshot(fen: Snapshot.startingFEN))
        let white = PlainDescriber(snapshot: start, student: .white, notation: true)
        #expect(white.move("g1f3") == "bring your knight out from g1 to f3")
        #expect(white.move("e2e4") == "push your pawn from e2 to e4")
        #expect(white.piece(at: try #require(Squares.parse("e8")), ownerWord: "their") == "their king on e8")

        let afterE4D5 = try #require(Snapshot(fen: "rnbqkbnr/ppp1pppp/8/3p4/4P3/8/PPPP1PPP/RNBQKBNR w KQkq d6 0 2"))
        let describer = PlainDescriber(snapshot: afterE4D5, student: .white, notation: true)
        #expect(describer.move("e4d5") == "take black's pawn on d5 with your pawn on e4")
    }

    @Test func firstHintMatchesTheKindOfMove() throws {
        let start = try #require(Snapshot(fen: Snapshot.startingFEN))
        var quiet = try #require(LineStoryteller.story(fen: Snapshot.startingFEN, uci: ["g1f3"], score: .centipawns(150)))
        quiet.materialSwing = 2
        let hint = BriefBuilder.idea(for: nil, line: quiet, in: start)
        #expect(!hint.contains("captures"))
        #expect(BriefBuilder.gainSuffix(swing: 6, captured: .queen) == "")
        #expect(BriefBuilder.gainSuffix(swing: 3, captured: .knight) == ", winning a piece")
    }

    @Test func opponentCaptureAsksAboutTakingBack() throws {
        let before = "rnbqkbnr/ppp1pppp/8/3p4/4P3/8/PPPP1PPP/RNBQKBNR w KQkq d6 0 2"
        let afterExd5 = "rnbqkbnr/ppp1pppp/8/3P4/8/8/PPPP1PPP/RNBQKBNR b KQkq - 0 2"
        let inputs = MomentInputs(
            kind: .opponentMove, playerSide: .black, fen: afterExd5, fenBefore: before, lastMoveUCI: "e4d5",
            gameFENs: [Snapshot.startingFEN, before, afterExd5]
        )
        let moment = try #require(Self.builder.build(inputs, profile: StudentProfile()))
        let brief = BriefBuilder.build(from: moment, recentLines: [], notation: true)
        #expect(brief.topic == "opponent_idea:recapture")
        let reply = PlainCoach.reply(for: brief, variant: 0)
        #expect(reply.say.contains("take back"))
    }

    @Test func promptCarriesPhrasesButNoSquares() throws {
        let brief = BriefBuilder.build(from: try blunderMoment(), recentLines: [])
        let json = PromptBuilder.json(for: brief)
        #expect(json.contains("\"refs\""))
        #expect(json.contains("your knight"))
        #expect(!json.contains("\"square\""))
        #expect(!PromptBuilder.compactBrief(for: brief).isEmpty)
        #expect(PromptBuilder.cleaned("Nice capture, well done.,\"}") == "Nice capture, well done.")
    }

    @Test func profileFindsRecurringThemes() {
        var profile = StudentProfile()
        profile.record(themes: ["hanging_piece"], phase: .middlegame)
        profile.record(themes: ["hanging_piece", "missed_tactic"], phase: .middlegame)
        #expect(profile.recurringThemes() == ["hanging_piece"])
    }

    @Test func aTradeIsNotExplainedAsALostPiece() throws {
        let describer = BriefBuilder()
        // Bishop takes bishop on d4 and the pawn takes back: an even trade.
        let before = "r4rk1/ppp3p1/4pn1p/3qp3/1P1bN3/P2P3P/1BP1QPP1/1R3RK1 w - - 0 16"
        let after = try #require(Snapshot(fen: before)?.applying(uci: "b2d4")?.fen)
        let recapture = try #require(LineStoryteller.story(fen: after, uci: ["e5d4", "f1e1"]))
        #expect(describer.explanation(ofReply: recapture, to: "b2d4", before: before, student: .white) == nil)

        // Queen takes a guarded pawn: the recapture wins the queen, so it is still explained.
        let greedy = "4k3/2p5/3p4/8/8/8/3Q4/4K3 w - - 0 1"
        let afterGreedy = try #require(Snapshot(fen: greedy)?.applying(uci: "d2d6")?.fen)
        let punished = try #require(LineStoryteller.story(fen: afterGreedy, uci: ["c7d6"]))
        #expect(describer.explanation(ofReply: punished, to: "d2d6", before: greedy, student: .white) != nil)
    }
}

@Suite("Strategy")
struct StrategyTests {
    func advisor(_ fen: String, _ student: Side, notation: Bool = true) throws -> StrategyAdvisor {
        let snapshot = try #require(Snapshot(fen: fen))
        return StrategyAdvisor(snapshot: snapshot, features: FeatureExtractor.features(of: snapshot), student: student, notation: notation)
    }

    @Test func endgameKingShouldWalkToTheCenter() throws {
        let tips = try advisor("6k1/5ppp/8/8/8/8/5PPP/6K1 w - - 0 40", .white).tips()
        #expect(tips.first?.id == "king_activity")
        #expect(tips.first?.text.contains("your king on g1") == true)
        #expect(tips.first?.arrowTo != nil)
    }

    @Test func rookIsSentToTheOpenFile() throws {
        let fen = "r4rk1/pp3ppp/2n1b3/8/8/2N1B3/PP3PPP/R4RK1 w - - 0 16"
        let tips = try advisor(fen, .white).tips()
        let rook = try #require(tips.first { $0.id == "rooks_open_files" })
        #expect(rook.text.contains("-file is open"))
    }

    @Test func focusComesFirst() throws {
        let fen = "r4rk1/pp3ppp/2n1b3/8/8/2N1B3/PP3PPP/R4RK1 w - - 0 16"
        let tips = try advisor(fen, .white).tips(focus: "connect_rooks")
        if tips.contains(where: { $0.id == "connect_rooks" }) {
            #expect(tips.first?.id == "connect_rooks")
        }
    }

    @Test func memoryBlocksRepeatedIdeas() {
        var memory = CoachMemory()
        memory.record(topic: "strategy:rooks_open_files", ply: 20, unprompted: true)
        let soon = memory.strategyTopicsToAvoid(at: 24, verbosity: .normal)
        #expect(soon.contains("strategy"))
        let later = memory.strategyTopicsToAvoid(at: 30, verbosity: .normal)
        #expect(!later.contains("strategy"))
        #expect(later.contains("strategy:rooks_open_files"))
    }
}

@Suite("Headset reports")
struct HeadsetReportTests {
    static let builder = MomentBuilder(book: nil, knowledge: .empty)

    /// Rf2+ let the king take the loose bishop on h3. The engine line later has Qe8+, but on the board the rook on
    /// c8 covers e8, so the coach must not describe a fork.
    @Test func explainsTheImmediateCaptureNotALaterFork() throws {
        let before = "2r3k1/7p/p5p1/1p2Q1P1/7P/P3p2b/1P2N2K/2B2r2 b - - 5 30"
        let after = "2r3k1/7p/p5p1/1p2Q1P1/7P/P3p2b/1P2Nr1K/2B5 w - - 6 31"
        let inputs = MomentInputs(
            kind: .playerMove, playerSide: .black, fen: after, fenBefore: before, lastMoveUCI: "f1f2",
            analysisBefore: EngineAnalysis(fen: before, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(-380), moves: ["h3g4", "e2f4"]),
                EngineLine(rank: 2, depth: 18, score: .centipawns(-400), moves: ["c8c2", "c1e3"]),
            ]),
            analysisNow: EngineAnalysis(fen: after, lines: [
                EngineLine(rank: 1, depth: 18, score: .centipawns(670), moves: ["h2h3", "f2e2", "e5e8", "g8g7", "e8e3"]),
            ]),
            gameFENs: [before, after]
        )
        let moment = try #require(Self.builder.build(inputs, profile: StudentProfile()))
        let brief = BriefBuilder.build(from: moment, recentLines: [], notation: true)
        let fact = try #require(brief.facts.first)
        #expect(!fact.contains("e8"))
        #expect(brief.suggestion?.contains("g4") == true)
        #expect(brief.suggestionUCI == "h3g4")
    }
}

@Suite("Passed pawns")
struct PassedPawnTests {
    @Test func blockedPassedPawnIsNotToldToPush() throws {
        let fen = "6k1/5ppp/3n4/3P4/8/8/5PPP/6K1 w - - 0 30"
        let snapshot = try #require(Snapshot(fen: fen))
        let advisor = StrategyAdvisor(snapshot: snapshot, features: FeatureExtractor.features(of: snapshot), student: .white, notation: true)
        let tips = advisor.tips()
        #expect(!tips.contains { $0.text.contains("Push it") })
        let blocked = try #require(tips.first { $0.id == "blockaded_passer" })
        #expect(blocked.text.contains("knight on d6"))
    }
}

@Suite("Spoken moves")
struct SpokenMoveTests {
    @Test func findsMovesWithAVerbOnly() throws {
        let mentions = SpokenMoveParser.mentions(in: "Your knight on f3 is fine. I'd play knight to g5, or rook from d1 to g1. Bishop takes e4 is worse.")
        #expect(mentions.count == 3)
        #expect(mentions[0].kind == .knight && mentions[0].to == Squares.parse("g5"))
        #expect(mentions[1].from == Squares.parse("d1") && mentions[1].to == Squares.parse("g1"))
        #expect(mentions[2].isCapture)
    }

    @Test func resolvesAgainstThePosition() throws {
        let fen = "r1bqkb1r/pppp1ppp/2n2n2/4p3/2B1P3/5N2/PPPP1PPP/RNBQK2R w KQkq - 4 4"
        let mention = try #require(SpokenMoveParser.mentions(in: "knight to g5").first)
        #expect(SpokenMoveParser.resolve(mention, in: fen) == "f3g5")
        let pawn = try #require(SpokenMoveParser.mentions(in: "pawn to d4").first)
        #expect(SpokenMoveParser.resolve(pawn, in: fen) == "d2d4")
    }
}

@Suite("Reported advice problems")
struct ReportedAdviceTests {
    static let builder = MomentBuilder(book: nil, knowledge: .empty)

    @Test func aFairTradeIsNotCalledHanging() throws {
        // Nxe5, and the d6 pawn can take back: knight for knight.
        let before = try #require(Snapshot(fen: "r1bqkb1r/ppp2ppp/2np1n2/4n3/4P3/2N2N2/PPPP1PPP/R1BQKB1R w KQkq - 0 5"))
        let motifs = TacticsDetector.motifs(for: "f3e5", in: before)
        #expect(!motifs.contains { $0.kind == .hangingPiece })
    }

    @Test func connectRooksNeedsExactlyOnePieceInTheWay() throws {
        let twoInTheWay = try #require(Snapshot(fen: "r4rk1/pp1bqppp/2n2n2/2pp4/3P4/2NBPN2/PP3PPP/R2QB1RK w - - 0 12"))
        let tips = StrategyAdvisor(snapshot: twoInTheWay, features: FeatureExtractor.features(of: twoInTheWay), student: .white, notation: true).tips()
        #expect(!tips.contains { $0.id == "connect_rooks" })
        let oneInTheWay = try #require(Snapshot(fen: "r4rk1/pp1bqppp/2n2n2/2pp4/3P4/2NBPN2/PP3PPP/R2Q1RK1 w - - 0 12"))
        let tip = StrategyAdvisor(snapshot: oneInTheWay, features: FeatureExtractor.features(of: oneInTheWay), student: .white, notation: true).tips()
            .first { $0.id == "connect_rooks" }
        #expect(tip?.text.contains("off the back row") == true)
        #expect(tip?.text.contains("queen on d1") == true)
    }

    @Test func noQuietTipWhenSomethingCanBeWon() throws {
        // After Black's last move, White can win a knight; the coach must not suggest tidying up instead.
        let fen = "r1bqk2r/pppp1ppp/2n5/2b1p3/2B1n3/2N2N2/PPPP1PPP/R1BQ1RK1 w kq - 0 6"
        let inputs = MomentInputs(
            kind: .opponentMove, playerSide: .white, fen: fen, fenBefore: nil, lastMoveUCI: nil,
            analysisNow: EngineAnalysis(fen: fen, lines: [EngineLine(rank: 1, depth: 18, score: .centipawns(250), moves: ["c3e4", "d7d5", "c4d5"])]),
            gameFENs: [fen]
        )
        let moment = try #require(Self.builder.build(inputs, profile: StudentProfile()))
        #expect(BriefBuilder.hasTacticalChance(moment))
        let brief = BriefBuilder.build(from: moment, recentLines: [], notation: true)
        #expect(brief.topic?.hasPrefix("strategy") != true)
    }
}

@Suite("Exchanges")
struct ExchangeTests {
    @Test func theBestDealWhenTheQueenIsLostAnyway() throws {
        // A knight on c6 attacks the queen and the bishop; bishop takes h4 gets two pieces for the queen.
        let fen = "r1bq1rk1/p2nbpp1/2N1p2p/3p4/7B/2N5/PPP2PPP/R2QR1K1 b - - 3 14"
        let story = try #require(ExchangeStory.story(fen: fen, line: ["e7h4", "c6d8", "h4d8", "a1c1"]))
        #expect(story.moves == ["e7h4", "c6d8", "h4d8"])
        #expect(story.balance == -3)
        #expect(story.text.hasPrefix("Your opponent's knight takes your queen, then your bishop takes it back."))
        #expect(story.text.contains("a bishop and a knight for your queen"))
    }

    @Test func noStoryWhenNothingIsTakenBack() {
        #expect(ExchangeStory.story(fen: Snapshot.startingFEN, line: ["e2e4", "e7e5"]) == nil)
    }
}

@Suite("Position export")
struct PositionExportTests {
    @Test func aSavedPositionBecomesAPGNWithItsAnswer() {
        let fen = "rn1qkbnr/pp2pppp/2p5/8/2B3b1/2N2N2/PPPP1PPP/R1BQK2R w KQkq - 0 6"
        let pgn = PositionExport.pgn(fen: fen, title: "The \"move\" after", date: Date(timeIntervalSince1970: 0),
                                     solutionUCI: "c4f7", note: "Remember {this}", explanation: "Then knight to g5.")
        #expect(pgn.contains("[FEN \"\(fen)\"]"))
        #expect(pgn.contains("[SetUp \"1\"]"))
        #expect(pgn.contains("[Event \"The 'move' after\"]"))
        #expect(pgn.contains("{ Remember (this) } 6. Bxf7+ { Then knight to g5. } *"))
    }

    @Test func blackToMoveUsesThreeDots() {
        let pgn = PositionExport.pgn(fen: "5rk1/p5p1/2n3rp/1p1p4/2pPqBP1/P1P1P3/1P2Q3/2KR2R1 b - - 1 25",
                                     title: "x", date: Date(), solutionUCI: "f8f4")
        #expect(pgn.contains("25... Rxf4 *"))
    }
}

@Suite("Questions")
struct QuestionTests {
    @Test func theOpponentsVerbsChangeWithThePerson() {
        #expect(PerspectiveRewriter.firstPerson("castle before it and your opponent takes on e4.", coach: .black)
                == "castle before it and I take on e4.")
        #expect(PerspectiveRewriter.firstPerson("Then your opponent goes after your king.", coach: .black) == "Then I go after your king.")
        #expect(PerspectiveRewriter.firstPerson("If not, your opponent tries a check.", coach: .black) == "If not, I try a check.")
        #expect(PerspectiveRewriter.firstPerson("In the game your opponent took it.", coach: .white) == "In the game I took it.")
    }

    @Test func boardFactsSeeLooseAndPinnedPieces() throws {
        // After 7.Qf3 Ne5: the bishop on c4 is attacked by the knight and nothing guards it.
        let snapshot = try #require(Snapshot(fen: "r1bqk1nr/1p1p1pbp/p3p1p1/2p1n1N1/2B1P3/2N2Q2/PPPP1PPP/R1B2RK1 w kq - 2 8"))
        let facts = BoardFacts(snapshot: snapshot, student: .white)
        #expect(facts.threatenedPieces.contains { $0.hasPrefix("Your bishop on c4 is attacked by Black's knight on e5") })
        #expect(facts.threatenedPieces.contains { $0.hasPrefix("Your queen on f3 is attacked by Black's knight on e5") })
        // A bishop on g4 pins the knight on f3 to the queen on d1.
        let pinned = try #require(Snapshot(fen: "r2qk2r/ppp2ppp/2np1n2/2b1p3/2B1P1b1/2PP1N2/PP3PPP/RNBQ1RK1 w kq - 2 7"))
        let pins = BoardFacts(snapshot: pinned, student: .white).pins
        #expect(pins.contains("Your knight on f3 is pinned to your queen on d1 by Black's bishop on g4: if it moves, your queen on d1 can be taken."))
        #expect(pins.contains("Your pawn on f2 is pinned to your king by Black's bishop on c5: it can't move at all."))
        #expect(BoardFacts.squares(in: "Is the pawn on e four safe, or d3?") == [Squares.parse("e4")!, Squares.parse("d3")!])
    }

    @Test func aTradeQuestionFindsTheCaptureWithoutASquare() {
        let fen = "r4rk1/ppp3p1/4pn1p/3qp3/1P1bN3/P2P3P/1BP1QPP1/1R3RK1 w - - 1 16"
        #expect(SpokenMoveParser.namedCaptures(in: "why not trade bishops here?", fen: fen).map(\.san) == ["Bxd4"])
        #expect(SpokenMoveParser.namedCaptures(in: "what about the bishop on d4?", fen: fen).isEmpty)
    }

    @Test func factsPlayOutTheMovesAQuestionNames() async throws {
        // A stand-in engine: after queen to e2 the knight takes the bishop on c4; elsewhere a quiet best move.
        let before = "r1bqk1nr/1p1p1pbp/p3p1p1/2p1n1N1/2B1P3/2N2Q2/PPPP1PPP/R1B2RK1 w kq - 2 8"
        let afterQe2 = try #require(Snapshot(fen: before)?.applying(uci: "f3e2")?.fen)
        let facts = await QuestionFacts.lines(
            question: "Wouldn't queen to e2 protect my bishop?",
            positions: [QuestionFacts.Position(fen: before, label: "the position on the board now")],
            student: .white
        ) { fen, _, _ in
            if fen == afterQe2 {
                return EngineAnalysis(fen: fen, lines: [EngineLine(rank: 1, depth: 12, score: .centipawns(350), moves: ["e5c4", "d2d3"])])
            }
            return EngineAnalysis(fen: fen, lines: [EngineLine(rank: 1, depth: 12, score: .centipawns(-300), moves: ["f3g3"])])
        }
        let qe2 = try #require(facts.first { $0.contains("queen to e2 (Qe2") })
        #expect(qe2.contains("Black's knight takes your bishop on c4"))
        #expect(qe2.contains("Stockfish's best move there is queen to g3"))
    }
}
