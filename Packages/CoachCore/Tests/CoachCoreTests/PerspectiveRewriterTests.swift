import Testing
@testable import CoachCore

@Suite("Perspective rewriter")
struct PerspectiveRewriterTests {
    @Test func opponentBecomesFirstPerson() {
        #expect(PerspectiveRewriter.firstPerson("After every move your opponent makes, ask what it attacks.", coach: .black)
                == "After every move I make, ask what it attacks.")
        #expect(PerspectiveRewriter.firstPerson("One of your opponent's pieces can be won.", coach: .black)
                == "One of my pieces can be won.")
        #expect(PerspectiveRewriter.firstPerson("Your opponent's knight attacks your queen.", coach: .white)
                == "My knight attacks your queen.")
    }

    @Test func colorsBecomeOwners() {
        #expect(PerspectiveRewriter.firstPerson("The black queen stepped onto h4, where your knight attacks it.", coach: .black)
                == "My queen stepped onto h4, where your knight attacks it.")
        #expect(PerspectiveRewriter.firstPerson("White's pawn on a4 hits the black bishop.", coach: .black)
                == "Your pawn on a4 hits my bishop.")
    }

    @Test func leavesOtherTextAlone() {
        #expect(PerspectiveRewriter.firstPerson("Knight to f3 develops a piece.", coach: .black) == "Knight to f3 develops a piece.")
    }
}
