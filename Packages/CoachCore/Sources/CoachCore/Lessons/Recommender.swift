import Foundation

/// One thing to do now: a lesson or a practice game, why it's the right thing, and how much it matters.
public struct Activity: Sendable, Identifiable {
    public enum Kind: String, Sendable {
        case lesson
        case game
    }

    public var id: String { lesson.id }
    public var kind: Kind
    public var title: String
    /// Said when the activity starts, in the coach's words.
    public var reason: String
    public var lesson: Lesson
    public var priority: Double
}

/// Decides what the student should do next, from their games, their lessons and the coach's notebook. A new game
/// gets reviewed first; then today's lesson, positions that are due again, the biggest weakness, and a game that
/// puts what was just practiced to use.
public enum Recommender {
    public struct Inputs: Sendable {
        public var records: [GameRecord]
        public var notebook: CoachNotebook
        public var focus: [FocusArea]
        /// Lessons published for the student, newest first, with the day they were written.
        public var daily: [(lesson: Lesson, date: Date)]
        public var curriculum: [Lesson]
        public var completed: Set<String>
        public var rating: Int
        public var preferredSide: Side?
        public var now: Date

        public init(records: [GameRecord], notebook: CoachNotebook, focus: [FocusArea], daily: [(lesson: Lesson, date: Date)],
                    curriculum: [Lesson], completed: Set<String>, rating: Int, preferredSide: Side? = nil, now: Date = .now) {
            self.records = records
            self.notebook = notebook
            self.focus = focus
            self.daily = daily
            self.curriculum = curriculum
            self.completed = completed
            self.rating = rating
            self.preferredSide = preferredSide
            self.now = now
        }
    }

    public static func activities(_ inputs: Inputs) -> [Activity] {
        var list: [Activity] = []
        let now = inputs.now
        let doneToday = inputs.notebook.lessonsDone(on: now)
        // Anything done or started in the last three days isn't offered again yet, and a replay or review never is.
        let doneRecently = inputs.notebook.lessonsDone(withinDays: 3, before: now)
        let everDone = Set(inputs.notebook.attempts.map(\.lessonID))
        let reviewed = inputs.records.filter(\.isReviewed)
        let side = inputs.preferredSide ?? (Bool.random() ? .white : .black)

        // A game played since the last review comes first, while it's fresh.
        // Reviewed means finished, started, or done as a published review of the same game.
        func alreadyReviewed(_ record: GameRecord) -> Bool {
            inputs.notebook.reviewedGameIDs.contains(record.id)
                || inputs.notebook.attempts.contains { $0.lessonID == "review-\(record.id)" }
                || inputs.daily.contains { inputs.completed.contains($0.lesson.id) && $0.lesson.title.contains(record.opponentName) }
        }
        if let latest = reviewed.last(where: { $0.source == .chessCom }), now.timeIntervalSince(latest.date) < 4 * 86_400,
           !alreadyReviewed(latest), let review = GameReview.lesson(for: latest) {
            let blunders = latest.playerMoves.filter { $0.quality == .blunder }.count
            // The review's own introduction names the opponent, so the reason doesn't.
            let outcome = latest.result == .loss ? "Your last loss" : "Your last game"
            list.append(Activity(kind: .lesson, title: review.title,
                                 reason: "\(outcome) is still fresh, so we'll start there.",
                                 lesson: review, priority: latest.result == .loss || blunders > 0 ? 100 : 75))
        }

        if let daily = inputs.daily.first(where: { !inputs.completed.contains($0.lesson.id) }) {
            let fresh = now.timeIntervalSince(daily.date) < 2 * 86_400
            list.append(Activity(kind: .lesson, title: daily.lesson.title,
                                 reason: fresh ? "Today's lesson is ready, built from your latest games." : "There's a lesson from your games you haven't done yet.",
                                 lesson: daily.lesson, priority: fresh ? 90 : 50))
        }

        let due = inputs.notebook.due(at: now)
        if let revisit = inputs.notebook.revisitLesson(at: now) {
            list.append(Activity(kind: .lesson, title: revisit.title,
                                 reason: "\(due.count) position\(due.count == 1 ? " you missed before is" : "s you missed before are") due again.",
                                 lesson: revisit, priority: due.count >= 2 ? 85 : 60))
        }

        for (index, area) in inputs.focus.enumerated() where !doneRecently.contains(area.lesson.id) {
            list.append(Activity(kind: .lesson, title: area.title, reason: area.reason, lesson: area.lesson,
                                 priority: 70 - Double(index) * 8))
        }

        if let top = inputs.focus.first {
            // Once a lesson is done today, a game that uses the idea is the best next step.
            let practicedToday = !doneToday.isEmpty
            // Endgames are practiced from a real endgame position rather than from the start.
            let game = top.theme == "endgame_technique"
                ? PracticeGame.endgame(from: reviewed, rating: inputs.rating) ?? PracticeGame.trainer(theme: top.theme, side: side, rating: inputs.rating, timeClass: top.timeClass)
                : PracticeGame.trainer(theme: top.theme, side: side, rating: inputs.rating, timeClass: top.timeClass)
            if !doneRecently.contains(game.id) { list.append(Activity(kind: .game, title: game.title,
                                 reason: practicedToday ? "You've practiced it; now let's use it in a real game." : "Let's train \(LessonBuilder.themeTitle(top.theme).lowercased()) in a real game.",
                                 lesson: game, priority: practicedToday ? 88 : 55)) }
        }

        if let loss = reviewed.last(where: { $0.result == .loss && $0.source == .chessCom }),
           now.timeIntervalSince(loss.date) < 5 * 86_400, alreadyReviewed(loss),
           let replay = PracticeGame.replay(loss, rating: inputs.rating), !everDone.contains(replay.id) {
            // Straight after its review, playing the turning point again is the natural next step.
            let justReviewed = doneToday.contains("review-\(loss.id)")
            list.append(Activity(kind: .game, title: replay.title, reason: "You've seen what went wrong; now play it better from the turning point.",
                                 lesson: replay, priority: justReviewed ? 92 : 72))
        }

        if inputs.focus.contains(where: { $0.theme == "endgame_technique" }), let endgame = PracticeGame.endgame(from: reviewed, rating: inputs.rating),
           !doneRecently.contains(endgame.id) {
            list.append(Activity(kind: .game, title: endgame.title, reason: "Endgames have been costing you, so let's play one out from your own game.",
                                 lesson: endgame, priority: 58))
        }

        let repertoire = Repertoire.from(reviewed)
        if let opening = PracticeGame.opening(repertoire, records: reviewed, rating: inputs.rating), !doneRecently.contains(opening.id) {
            list.append(Activity(kind: .game, title: opening.title, reason: "This opening keeps going wrong early, so let's play through it.",
                                 lesson: opening, priority: 52))
        }

        // A course lesson started in the last three days waits, like the others, so an unfinished one doesn't
        // come back every time the app opens.
        if let next = inputs.curriculum.first(where: { !inputs.completed.contains($0.id) && !doneRecently.contains($0.id) }) {
            list.append(Activity(kind: .lesson, title: next.title, reason: "Here's the next lesson in your course.", lesson: next, priority: 40))
        }

        var seen = Set<String>()
        return list.sorted { $0.priority > $1.priority }.filter { seen.insert($0.id).inserted }
    }
}
