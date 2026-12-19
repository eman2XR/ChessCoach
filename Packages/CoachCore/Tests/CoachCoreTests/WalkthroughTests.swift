import Foundation
import Testing
@testable import CoachCore

struct WalkthroughTests {
    private func decode(_ extra: String = "") throws -> Lesson {
        let json = """
        {"id":"watch","category":"daily","title":"Fork","concept":"Look","goal":"Move",
         "minRating":0,"maxRating":3000,"fen":"1r6/5n2/1Np1pk2/1p3p1p/3P3P/2P2K2/PP6/6R1 w - - 2 37",
         "solution":["b6d7","b6a4"],"explanation":"Check"\(extra),
         "examples":[{"fen":"6k1/p1p3p1/4p2p/2b5/5P2/2B3PP/PP4QK/3q4 w - - 0 33",
         "solution":["g2h1"],"explanation":"Guard","gameLine":["g2d2","d1g1"],"gameNotes":["Move","Mate"]}]}
        """
        let lesson = try Curriculum.dailyLesson(from: Data(json.utf8))
        return try #require(lesson)
    }

    @Test func preservesTracksAndResume() throws {
        let lesson = try decode(#","teach":"Two targets","show":["b6d7","f6e7","d7b8"]"#)
        let first = try #require(lesson.examples.first?.walkthrough)
        #expect(first.teach == "Two targets")
        #expect(first.lines(answer: "b6d7").better == ["b6d7", "f6e7", "d7b8"])
        let resumed = try JSONDecoder().decode(Lesson.self, from: JSONEncoder().encode(lesson.example(1)))
        #expect(resumed.exampleIndex == 1)
        #expect(resumed.examples.last?.walkthrough?.gameNotes == ["Move", "Mate"])
        #expect(resumed.examples.last?.walkthrough?.gameLine == ["g2d2", "d1g1"])
    }

    @Test func avoidsPlayingAlternativesOrPartialLines() throws {
        for extra in ["", #","show":["f6e7","d7b8"]"#] {
            let lesson = try decode(extra)
            let first = try #require(lesson.examples.first?.walkthrough)
            #expect(first.lines(answer: "b6d7").better == ["b6d7"])
            #expect(lesson.solutionUCIs.count == 2)
        }
        let malformed = try decode(#","show":42"#)
        #expect(malformed.examples.first?.walkthrough == nil)
        #expect(malformed.exampleCount == 2)
    }
}
