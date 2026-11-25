import CoachCore
import SwiftUI

/// Lessons built from the player's own games: importing from chess.com, what the games show, and the lessons.
struct LessonsSection: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        curriculumSections
        if !model.library.openLessons.isEmpty || model.library.insights.gamesReviewed > 0 {
        Section {
            insights
            ForEach(model.library.openLessons) { lesson in
                HStack {
                    Image(systemName: icon(for: lesson.kind))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(lesson.title)
                        Text(lesson.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Start") {
                        openBoard()
                        Task { await model.startLesson(lesson) }
                    }
                    .buttonStyle(.bordered)
                }
            }
        } header: {
            Text("Lessons from your games")
        } footer: {
            Text("Built from the games you play here and, if you connected it, your chess.com games: every move is rated on this device, including how long you took.")
        }
        }
    }

    @ViewBuilder
    private var insights: some View {
        let insights = model.library.insights
        if insights.gamesReviewed > 0 {
            VStack(alignment: .leading, spacing: 6) {
                Text("From your last \(insights.gamesReviewed) games")
                    .font(.headline)
                if let accuracy = insights.averageAccuracy {
                    Text("Average accuracy \(Int(accuracy.rounded()))%")
                }
                if !insights.topThemes.isEmpty {
                    Text("Most common mistakes: " + insights.topThemes.map { "\($0.title.lowercased()) (\($0.count))" }.joined(separator: ", "))
                }
                if let share = insights.quickMistakeShare {
                    Text("\(Int((share * 100).rounded()))% of your big mistakes came on moves played in under 6 seconds.")
                }
                if let phase = insights.weakestPhase {
                    Text("Most mistakes happen in the \(phase.rawValue).")
                }
                progress
            }
            .font(.callout)
            .foregroundStyle(.secondary)
        }
    }

    /// Mistakes per game in the last ten reviewed games against the ten before.
    @ViewBuilder
    private var progress: some View {
        let reviewed = model.library.records.filter(\.isReviewed)
        let perGame = { (games: ArraySlice<GameRecord>) -> Double? in
            games.isEmpty ? nil : Double(games.map { $0.playerMoves.filter { ($0.quality?.severity ?? 0) >= 3 }.count }.reduce(0, +)) / Double(games.count)
        }
        if reviewed.count >= 12, let recent = perGame(reviewed.suffix(10)), let earlier = perGame(reviewed.dropLast(10).suffix(10)) {
            let better = recent < earlier
            Label(String(format: "Mistakes per game: %.1f in your last 10 games, %.1f before", recent, earlier),
                  systemImage: better ? "arrow.down.right" : "arrow.up.right")
                .foregroundStyle(better ? .green : .orange)
        }
    }

    /// The built-in lessons by category, those that suit the player's level first.
    @ViewBuilder
    private var curriculumSections: some View {
        let lessons = model.curriculumForPlayer
        let order = lessons.compactMap(\.category).reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }
        ForEach(order, id: \.self) { category in
            let items = lessons.filter { $0.category == category }
            if !items.isEmpty {
                Section {
                    ForEach(items) { lesson in
                        let done = model.library.completedLessonIDs.contains(lesson.id)
                        HStack {
                            Image(systemName: done ? "checkmark.circle.fill" : categoryIcon(category))
                                .foregroundStyle(done ? .green : .secondary)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(lesson.title)
                                Text(model.settings.developerTools ? "\(lesson.summary) · \(lesson.minRating ?? 0)–\(lesson.maxRating ?? 3000)" : lesson.summary)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(done ? "Again" : "Start") {
                                openBoard()
                                Task { await model.startLesson(lesson) }
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } header: {
                    Text(Curriculum.title(of: category))
                }
            }
        }
    }

    private func categoryIcon(_ category: String) -> String {
        switch category {
        case "checkmate": "crown"
        case "tactics": "bolt"
        case "endgame": "flag.checkered"
        default: "map"
        }
    }

    private func icon(for kind: Lesson.Kind) -> String {
        switch kind {
        case .drill: "scope"
        case .openingRepair: "book.closed"
        case .themedGame: "figure.mind.and.body"
        }
    }
}
