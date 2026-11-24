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

    @Test func factsNameOwnersInsteadOfPronouns() {
        #expect(PerspectiveRewriter.labeled("Black's queen on d3 can take your bishop on e3.", coach: .black)
                == "The coach's queen on d3 can take the student's bishop on e3.")
        #expect(PerspectiveRewriter.labeled("Your opponent's knight attacks your queen.", coach: .white)
                == "The coach's knight attacks the student's queen.")
        #expect(PerspectiveRewriter.labeled("White's pawn on a4 hits the black bishop.", coach: .black)
                == "The student's pawn on a4 hits the coach's bishop.")
    }

    @Test func leavesOtherTextAlone() {
        #expect(PerspectiveRewriter.firstPerson("Knight to f3 develops a piece.", coach: .black) == "Knight to f3 develops a piece.")
    }

    @Test func theCoachWinningIsSaidInTheFirstPerson() {
        #expect(PerspectiveRewriter.firstPerson("Checkmate, your opponent won. Good game.", coach: .black) == "Checkmate, I won. Good game.")
    }

    @Test func theSideTheStudentPlaysIsLeftAlone() {
        #expect(PerspectiveRewriter.labeled("You have the white pieces, so you move first.", coach: .black)
            == "You have the white pieces, so you move first.")
        #expect(PerspectiveRewriter.labeled("The bishop on e1 is boxed in by your own pawns.", coach: .black)
            == "The bishop on e1 is boxed in by the student's own pawns.")
    }

    @Test func aSideNamedAsAPlayerGetsAnOwner() {
        #expect(PerspectiveRewriter.labeled("White can now force checkmate, starting with their queen.", coach: .white)
            == "The coach can now force checkmate, starting with their queen.")
    }

    @Test func builtInCoachLinesBecomeFirstPerson() {
        #expect(PerspectiveRewriter.firstPerson("Black's pawn on c5 takes your pawn on d4. Can you take back safely?", coach: .black)
            == "My pawn on c5 takes your pawn on d4. Can you take back safely?")
        #expect(PerspectiveRewriter.firstPerson("Look at this. Black is threatening checkmate with their queen on c5. Can you stop it?", coach: .black)
            == "Look at this. I'm threatening checkmate with my queen on c5. Can you stop it?")
        #expect(PerspectiveRewriter.firstPerson("Good capture. Taking black's bishop on b4 wins material.", coach: .black)
            == "Good capture. Taking my bishop on b4 wins material.")
    }
}
