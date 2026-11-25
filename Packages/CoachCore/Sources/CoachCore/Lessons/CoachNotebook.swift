import Foundation

/// The coach's own memory of the student, kept across sessions: what they said about themselves, how each lesson
/// position went, positions to come back to, and which games have been reviewed. Together with the game records it
/// lets the coach greet the student like someone who knows them and pick what to work on next.
public struct CoachNotebook: Codable, Sendable {
    public struct Note: Codable, Sendable, Hashable, Identifiable {
        public enum Kind: String, Codable, Sendable, CaseIterable {
            /// Something the student wants to get better at.
            case goal
            /// Something the student finds hard.
            case struggle
            /// How the student likes to play or be coached.
            case preference
            /// Anything else worth remembering that the student said.
            case said
        }

        public var id: UUID
        public var date: Date
        public var kind: Kind
        public var text: String
    }

    /// One attempt at one lesson position.
    public struct Attempt: Codable, Sendable, Hashable {
        public var date: Date
        public var lessonID: String
        public var theme: String?
        public var fen: String
        public var firstTry: Bool
        public var revealed: Bool
    }

    /// A position the student got wrong, brought back on a widening schedule until they solve it several times.
    public struct Revisit: Codable, Sendable, Hashable, Identifiable {
        public var id: String { example.fen }
        public var example: Lesson.Example
        public var theme: String?
        public var title: String
        public var due: Date
        public var intervalDays: Int
    }

    public var notes: [Note] = []
    public var attempts: [Attempt] = []
    public var revisits: [Revisit] = []
    /// Games already turned into a review lesson and worked through.
    public var reviewedGameIDs: [String] = []
    public var lastOpened: Date?
    /// When each coaching tip was last given, so the coach brings fresh ones instead of repeating yesterday's.
    public var tipsGiven: [String: Date] = [:]

    public init() {}

    enum CodingKeys: String, CodingKey {
        case notes, attempts, revisits, reviewedGameIDs, lastOpened, tipsGiven
    }

    /// Fields added later are optional when reading, so an older notebook keeps everything it had.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        notes = try container.decodeIfPresent([Note].self, forKey: .notes) ?? []
        attempts = try container.decodeIfPresent([Attempt].self, forKey: .attempts) ?? []
        revisits = try container.decodeIfPresent([Revisit].self, forKey: .revisits) ?? []
        reviewedGameIDs = try container.decodeIfPresent([String].self, forKey: .reviewedGameIDs) ?? []
        lastOpened = try container.decodeIfPresent(Date.self, forKey: .lastOpened)
        tipsGiven = try container.decodeIfPresent([String: Date].self, forKey: .tipsGiven) ?? [:]
    }

    public mutating func noteTip(_ topic: String, at date: Date = .now) {
        tipsGiven[topic] = date
    }

    /// Tips given in the last few days, to leave out for now.
    public func recentTips(within days: Double = 3, now: Date = .now) -> Set<String> {
        Set(tipsGiven.filter { now.timeIntervalSince($0.value) < days * 86_400 }.keys)
    }

    static let intervals = [1, 3, 7, 14, 30]

    // MARK: Notes

    /// Remembers something the student said, unless a very similar note is already there.
    public mutating func remember(_ text: String, kind: Note.Kind, at date: Date = .now) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count >= 4 else { return }
        if let index = notes.firstIndex(where: { ReplyVerifier.similarity($0.text, cleaned) >= 0.7 }) {
            notes[index].text = cleaned
            notes[index].date = date
            notes[index].kind = kind
            return
        }
        notes.append(Note(id: UUID(), date: date, kind: kind, text: cleaned))
        if notes.count > 60 { notes.removeFirst(notes.count - 60) }
    }

    public mutating func forget(_ id: UUID) {
        notes.removeAll { $0.id == id }
    }

    // MARK: Lesson results

    /// Records how a lesson position went and schedules it again if it went wrong. A position that comes back and
    /// is solved first time waits longer each time, and leaves the schedule after the longest wait.
    public mutating func record(_ lesson: Lesson, firstTry: Bool, revealed: Bool, at date: Date = .now) {
        guard let fen = lesson.fen else { return }
        attempts.append(Attempt(date: date, lessonID: lesson.id, theme: lesson.theme, fen: fen, firstTry: firstTry, revealed: revealed))
        if attempts.count > 400 { attempts.removeFirst(attempts.count - 400) }

        let example = lesson.examples.indices.contains(lesson.exampleIndex)
            ? lesson.examples[lesson.exampleIndex]
            : Lesson.Example(fen: fen, solutionUCIs: lesson.solutionUCIs, solutionSAN: lesson.solutionSAN,
                             explanation: lesson.explanation ?? "", mateIn: lesson.mateIn, playedSAN: lesson.playedSAN)
        let succeeded = firstTry && !revealed
        if let index = revisits.firstIndex(where: { $0.example.fen == fen }) {
            if succeeded {
                let next = Self.intervals.first { $0 > revisits[index].intervalDays }
                if let next {
                    revisits[index].intervalDays = next
                    revisits[index].due = date.addingTimeInterval(Double(next) * 86_400)
                } else {
                    revisits.remove(at: index)
                }
            } else {
                revisits[index].intervalDays = 1
                revisits[index].due = date.addingTimeInterval(86_400)
            }
        } else if !succeeded {
            revisits.append(Revisit(example: example, theme: lesson.theme, title: lesson.title,
                                    due: date.addingTimeInterval(86_400), intervalDays: 1))
            if revisits.count > 80 { revisits.removeFirst(revisits.count - 80) }
        }
    }

    /// Records a practice game as done today, so the same game isn't suggested again straight away.
    /// Notes that a lesson or practice game was started, so it isn't offered again as if new. Once a day is enough.
    public mutating func noteStarted(_ lesson: Lesson, at date: Date = .now, calendar: Calendar = .current) {
        guard !attempts.contains(where: { $0.lessonID == lesson.id && calendar.isDate($0.date, inSameDayAs: date) }) else { return }
        notePlayed(lesson, at: date)
    }

    /// Lessons and games done or started within the last `days` days.
    public func lessonsDone(withinDays days: Int, before date: Date = .now) -> Set<String> {
        let since = date.addingTimeInterval(-Double(days) * 86_400)
        return Set(attempts.filter { $0.date >= since }.map(\.lessonID))
    }

    public mutating func notePlayed(_ lesson: Lesson, at date: Date = .now) {
        attempts.append(Attempt(date: date, lessonID: lesson.id, theme: lesson.theme, fen: "", firstTry: true, revealed: false))
        if attempts.count > 400 { attempts.removeFirst(attempts.count - 400) }
    }

    public func due(at date: Date = .now) -> [Revisit] {
        revisits.filter { $0.due <= date }.sorted { $0.due < $1.due }
    }

    /// A lesson of the positions due today.
    public func revisitLesson(at date: Date = .now, limit: Int = 6) -> Lesson? {
        let due = Array(due(at: date).prefix(limit))
        guard let first = due.first, let side = Snapshot(fen: first.example.fen)?.sideToMove else { return nil }
        let themes = Set(due.compactMap(\.theme)).map(LessonBuilder.themeTitle).sorted()
        var lesson = Lesson(
            id: "revisit-\(Int(date.timeIntervalSince1970 / 86_400))",
            kind: .drill,
            title: "Positions to revisit",
            summary: "\(due.count) position\(due.count == 1 ? "" : "s") you missed before, back to make the idea stick.",
            intro: "These are positions you missed in earlier lessons\(themes.isEmpty ? "" : ", on " + themes.prefix(2).joined(separator: " and ").lowercased()). Let's see if they've stuck.",
            playerSide: side,
            theme: first.theme,
            category: "revisit"
        )
        lesson.examples = due.map { revisit in
            var example = revisit.example
            if example.intro == nil { example.intro = "From \(revisit.title.lowercased()). Find the best move." }
            return example
        }
        return lesson.example(0)
    }

    /// Lessons worked through on `date`'s day.
    public func lessonsDone(on date: Date = .now, calendar: Calendar = .current) -> Set<String> {
        Set(attempts.filter { calendar.isDate($0.date, inSameDayAs: date) }.map(\.lessonID))
    }

    /// First-try rate on a theme over the last attempts, when there are enough to say.
    public func successRate(theme: String, last: Int = 12) -> Double? {
        let recent = attempts.filter { $0.theme == theme && !$0.fen.isEmpty }.suffix(last)
        guard recent.count >= 4 else { return nil }
        return Double(recent.filter { $0.firstTry && !$0.revealed }.count) / Double(recent.count)
    }

    // MARK: Memory for the coach

    /// Everything the coach knows about the student, in plain sentences, for the live conversation's instructions.
    public func summary(records: [GameRecord], focus: [FocusArea], now: Date = .now) -> String {
        var lines: [String] = []
        let reviewed = records.filter(\.isReviewed)
        let chessCom = reviewed.filter { $0.source == .chessCom }

        if let latest = chessCom.last, let rating = latest.playerRating {
            let timeClass = TimeClass(timeControl: latest.timeControl)
            let earlier = chessCom.filter { TimeClass(timeControl: $0.timeControl) == timeClass }.dropLast(10).last?.playerRating
            var line = "They play mostly \(timeClass.title) on chess.com, rated about \(rating)"
            if let earlier, abs(rating - earlier) >= 15 {
                line += rating > earlier ? ", up from \(earlier) ten games ago" : ", down from \(earlier) ten games ago"
            }
            lines.append(line + ".")
        }
        let accuracies = reviewed.suffix(10).compactMap(\.accuracy)
        let previous = reviewed.dropLast(10).suffix(10).compactMap(\.accuracy)
        if !accuracies.isEmpty {
            let recent = accuracies.reduce(0, +) / Double(accuracies.count)
            var line = String(format: "Their accuracy over the last %d games is about %.0f%%", accuracies.count, recent)
            if previous.count >= 5 {
                let before = previous.reduce(0, +) / Double(previous.count)
                if abs(recent - before) >= 3 { line += String(format: " (%@ from %.0f%%)", recent > before ? "up" : "down", before) }
            }
            lines.append(line + ".")
        }
        lines += Repertoire.from(records).sentences

        if !focus.isEmpty {
            lines.append("What they need most: " + focus.map { "\($0.title.lowercased()) (\($0.reason.lowercased().replacingOccurrences(of: ".", with: "")))" }.joined(separator: "; ") + ".")
        }
        let themes = Set(attempts.suffix(60).filter { !$0.fen.isEmpty }.compactMap(\.theme))
        let progress = themes.compactMap { theme -> String? in
            guard let rate = successRate(theme: theme) else { return nil }
            return "\(LessonBuilder.themeTitle(theme).lowercased()) \(Int((rate * 100).rounded()))% solved first try"
        }.sorted()
        if !progress.isEmpty { lines.append("In lessons lately: " + progress.joined(separator: ", ") + ".") }
        if !revisits.isEmpty { lines.append("\(revisits.count) positions they missed are scheduled to come back.") }

        let recentNotes = notes.suffix(12)
        if !recentNotes.isEmpty {
            let formatter = DateFormatter()
            formatter.dateFormat = "MMM d"
            lines.append("What they've told you: " + recentNotes.map { "\($0.text) (\(formatter.string(from: $0.date)))" }.joined(separator: "; ") + ".")
        }
        if let lastOpened {
            let days = Int(now.timeIntervalSince(lastOpened) / 86_400)
            if days >= 2 { lines.append("You last saw them \(days) days ago.") }
        }
        return lines.joined(separator: "\n")
    }
}
