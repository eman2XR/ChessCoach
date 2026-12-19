import CoachCore
import SwiftUI

/// The coach's home: a word from the coach, the player's level, and what to do next.
struct TodayTab: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void
    let toggleBoard: () -> Void

    /// On iPhone the board is always on screen behind this view.
    #if os(visionOS)
    private static let boardAlwaysOpen = false
    #else
    private static let boardAlwaysOpen = true
    #endif

    private var boardButtonTitle: String {
        if Self.boardAlwaysOpen { return "Back to the board" }
        return model.boardOpen ? "Put the board away" : "Sit down at the board"
    }

    var body: some View {
        NavigationStack {
            StudyForm {
                Section {
                    HStack(alignment: .top, spacing: 16) {
                        CoachAvatarView(mood: .idle)
                            .frame(width: 96, height: 115)
                            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.brass, lineWidth: 2))
                        VStack(alignment: .leading, spacing: 12) {
                            Text(model.homeMessage)
                                .font(Theme.serif(.title3))
                                .fixedSize(horizontal: false, vertical: true)
                            Button(action: toggleBoard) {
                                Label(boardButtonTitle, systemImage: model.boardOpen && !Self.boardAlwaysOpen ? "xmark.circle" : "play.fill")
                                    .font(.title3.weight(.semibold))
                                    .frame(maxWidth: .infinity, minHeight: 44)
                            }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.roundedRectangle(radius: 16))
                        }
                    }
                    .padding(.vertical, 6)
                }
                if model.settings.onboarded {
                    NewsSection()
                    LevelSection()
                    UpNextSection(openBoard: openBoard)
                    TournamentSection(openBoard: openBoard)
                    WeekSection(openBoard: openBoard)
                    ProgressSection()
                    StudySection()
                    if model.settings.developerTools {
                        DailyLessonSection(openBoard: openBoard)
                    }
                }
            }
            .navigationTitle("Today")
        }
        .onAppear {
            model.refreshChessComGamesOnLaunch()
            model.refreshTournament()
        }
    }
}

/// The level the coach plays at and where it came from, with a way to connect chess.com.
struct LevelSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.levelTitle)
                    .font(Theme.serif(.title3, weight: .semibold))
                    .foregroundStyle(Theme.brass)
                Text(model.levelExplanation)
                    .foregroundStyle(Theme.cream.opacity(0.8))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 4)
            if model.settings.chessComUsername.isEmpty {
                NavigationLink {
                    LevelPage()
                } label: {
                    Label("Connect chess.com", systemImage: "link")
                }
            } else {
                ImportStatusRow()
            }
        } header: {
            Text("Your level")
        }
    }
}

/// Lessons, the training plan, the player's reviewed games and the current game, in one place.
struct LearnTab: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        NavigationStack {
            StudyForm {
                Section {
                    NavigationLink {
                        PatternBookPage(openBoard: openBoard)
                    } label: {
                        let found = Set(model.patternFinds.map(\.kind)).count
                        Label("Your pattern book: \(found) of \(PatternKind.allCases.count) found", systemImage: "book.closed")
                    }
                    NavigationLink {
                        ThisGamePage()
                    } label: {
                        Label("This game: your moves, the coach's and what was said", systemImage: "list.number")
                    }
                }
                SavedPositionsSection(openBoard: openBoard)
                trainingPlan
                LessonsSection(openBoard: openBoard)
                if !model.settings.chessComUsername.isEmpty || !model.recentChessComGames.isEmpty {
                    Section {
                        if model.recentChessComGames.isEmpty, !model.library.isImporting {
                            Text("Your reviewed chess.com games will appear here.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(model.recentChessComGames) { record in
                            NavigationLink {
                                GameReviewView(record: record, openBoard: openBoard)
                            } label: {
                                GameRow(record: record)
                            }
                        }
                    } header: {
                        Text(model.settings.chessComUsername.isEmpty ? "Your games" : "Latest games of \(model.settings.chessComUsername)")
                    } footer: {
                        Text("New games are downloaded from chess.com each time the app opens, and every move you made is rated on this device.")
                    }
                }
            }
            .navigationTitle("Learn")
        }
    }

    /// The things most worth practicing, each a lesson built from the player's own mistakes and matching puzzles.
    @ViewBuilder
    private var trainingPlan: some View {
        let areas = model.focusAreas
        if !areas.isEmpty || model.library.isImporting {
            Section {
                if areas.isEmpty {
                    Text("Reviewing your games. Your plan appears when the review finishes.")
                        .foregroundStyle(.secondary)
                }
                ForEach(Array(areas.enumerated()), id: \.element.id) { index, area in
                    FocusCard(area: area, rank: index + 1) {
                        openBoard()
                        Task { await model.startLesson(area.lesson) }
                    }
                }
            } header: {
                Text("Your training plan")
            } footer: {
                Text("Built from the mistakes found in your games, grouped by game length. Each lesson starts with positions from your own games, then puzzles from the Lichess puzzle database on the same idea.")
            }
        }
    }
}

/// Where the chess.com download and review stands, with a way to check again.
struct ImportStatusRow: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        switch model.library.importState {
        case .idle:
            Button("Check chess.com for new games", systemImage: "arrow.clockwise") { model.importChessComGames(count: 10) }
                .disabled(model.settings.chessComUsername.isEmpty)
        case .downloading:
            HStack {
                ProgressView()
                Text("Checking chess.com for new games")
            }
        case .reviewing(let game, let total, let fraction):
            VStack(alignment: .leading) {
                Text("Studying your game \(game) of \(total)")
                ProgressView(value: (Double(game - 1) + fraction) / Double(max(1, total)))
            }
        case .failed(let message):
            VStack(alignment: .leading) {
                Text(message).foregroundStyle(.orange)
                Button("Try again") { model.importChessComGames(count: 10) }
            }
        }
    }
}

/// The lesson written today from the player's recent games, earlier ones, and the token that lets the app read them.
private struct DailyLessonSection: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void
    @State private var tokenDraft = ""
    @State private var hasToken = false

    var body: some View {
        let store = model.dailyLessons
        Section {
            if !hasToken {
                Text("Each morning your latest chess.com games are studied and a lesson is written for you. To read the lessons, the app needs a GitHub token that can read the ChessCoach repository.")
                SecureField("GitHub token", text: $tokenDraft)
                    .textContentType(.password)
                Button("Save token") {
                    hasToken = store.saveToken(tokenDraft)
                    tokenDraft = ""
                    Task { await store.refresh() }
                }
                .disabled(tokenDraft.isEmpty)
            } else if let today = store.available.first {
                lessonRow(today.entry, today.lesson, prominent: true)
                let earlier = store.available.dropFirst()
                if !earlier.isEmpty {
                    DisclosureGroup("Earlier lessons (\(earlier.count))") {
                        ForEach(Array(earlier), id: \.entry.id) { item in
                            lessonRow(item.entry, item.lesson, prominent: false)
                        }
                    }
                }
            }
            switch store.state {
            case .loading:
                HStack { ProgressView(); Text("Checking for new lessons") }
            case .failed(let message):
                Text(message).foregroundStyle(.orange)
            case .idle where hasToken && store.available.isEmpty:
                Text("No lessons published yet. The first one arrives after the next morning run.")
                    .foregroundStyle(.secondary)
            default:
                EmptyView()
            }
            if hasToken {
                HStack {
                    Button("Check now", systemImage: "arrow.clockwise") { Task { await store.refresh() } }
                    Spacer()
                    Button("Remove token", role: .destructive) {
                        store.removeToken()
                        hasToken = false
                    }
                    .font(.caption)
                }
            }
        } header: {
            Text("Today's lesson")
        } footer: {
            if !hasToken {
                Text("On github.com: Settings, Developer settings, Fine-grained tokens, Generate new token. Choose only the ChessCoach repository and give it read-only access to Contents. The token is kept in this device's keychain.")
            }
        }
        .onAppear { hasToken = store.hasToken }
    }

    private func lessonRow(_ entry: DailyLessonStore.Entry, _ lesson: Lesson, prominent: Bool) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text(lesson.title).font(prominent ? .title3.weight(.semibold) : .body.weight(.semibold))
                Spacer()
                Text(entry.date).font(.caption).foregroundStyle(.secondary)
            }
            Text(entry.summary).font(prominent ? .body : .callout).foregroundStyle(prominent ? .primary : .secondary)
            HStack {
                Text("\(lesson.exampleCount) position\(lesson.exampleCount == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if model.library.completedLessonIDs.contains(lesson.id) {
                    Label("Done", systemImage: "checkmark.circle.fill").font(.caption).foregroundStyle(.green)
                }
                Spacer()
                Button("Watch", systemImage: "play.rectangle") {
                    openBoard()
                    Task { await model.watchLesson(lesson) }
                }
                .buttonStyle(.bordered)
                .disabled(model.isBusy || model.isPreviewing || model.isReplaying)
                Button("Practice", systemImage: "hand.tap") {
                    openBoard()
                    Task { await model.startLesson(lesson) }
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 4)
    }
}

/// One thing to work on: what it is, why, the habit for that game length, and the lesson.
private struct FocusCard: View {
    let area: FocusArea
    let rank: Int
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text("\(rank)")
                    .font(.headline)
                    .frame(width: 30, height: 30)
                    .background(.blue.opacity(0.3), in: .circle)
                Text(area.title).font(.title3.weight(.semibold))
                Spacer()
                Text(area.timeClass.title.capitalized)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.white.opacity(0.12), in: .capsule)
            }
            Text(area.reason)
            Label(area.tip, systemImage: "lightbulb")
                .font(.callout)
                .foregroundStyle(.secondary)
            HStack {
                Text(parts)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Start", systemImage: "play.fill", action: start)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(.vertical, 6)
    }

    private var parts: String {
        [area.ownPositions > 0 ? "\(area.ownPositions) position\(area.ownPositions == 1 ? "" : "s") from your games" : nil,
         area.puzzles > 0 ? "\(area.puzzles) puzzle\(area.puzzles == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: " and ")
    }
}

/// One game in the list: result, opponent, date, accuracy and how many big mistakes.
private struct GameRow: View {
    let record: GameRecord

    var body: some View {
        HStack(spacing: 14) {
            ResultBadge(result: record.result)
            VStack(alignment: .leading, spacing: 2) {
                Text("vs \(record.opponentName)" + (record.opponentRating.map { " (\($0))" } ?? ""))
                    .font(.body.weight(.semibold))
                Text([record.date.formatted(.dateTime.month(.abbreviated).day().hour().minute()), record.timeControl.map(Self.timeControl), record.openingName]
                    .compactMap { $0 }.joined(separator: " · "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                if let accuracy = record.accuracy {
                    Text("\(Int(accuracy.rounded()))%").font(.headline.monospacedDigit())
                }
                Text(Self.mistakeSummary(record))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    static func mistakeSummary(_ record: GameRecord) -> String {
        let blunders = record.playerMoves.filter { $0.quality == .blunder }.count
        let mistakes = record.playerMoves.filter { $0.quality == .mistake }.count
        if blunders + mistakes == 0 { return "No big mistakes" }
        return [blunders > 0 ? "\(blunders) blunder\(blunders == 1 ? "" : "s")" : nil,
                mistakes > 0 ? "\(mistakes) mistake\(mistakes == 1 ? "" : "s")" : nil].compactMap { $0 }.joined(separator: ", ")
    }

    /// chess.com time controls such as "180+2" or "600" as "3+2" or "10 min".
    static func timeControl(_ text: String) -> String {
        let parts = text.split(separator: "+")
        guard let base = parts.first.flatMap({ Int($0) }) else { return text }
        let minutes = base % 60 == 0 ? "\(base / 60)" : String(format: "%.1f", Double(base) / 60)
        return parts.count > 1 ? "\(minutes)+\(parts[1])" : "\(minutes) min"
    }
}

private struct ResultBadge: View {
    let result: GameRecord.Result

    var body: some View {
        let (letter, color): (String, Color) = switch result {
        case .win: ("W", .green)
        case .loss: ("L", .red)
        case .draw: ("D", .gray)
        case .unfinished: ("–", .gray)
        }
        Text(letter)
            .font(.headline)
            .frame(width: 34, height: 34)
            .background(color.opacity(0.35), in: .circle)
            .overlay(Circle().strokeBorder(color, lineWidth: 1.5))
    }
}

/// One game: a summary, then each mistake with the better move, shown on the board or practiced as a drill.
private struct GameReviewView: View {
    @Environment(AppModel.self) private var model
    let record: GameRecord
    let openBoard: () -> Void

    private var keyMoments: [MoveRecord] {
        record.playerMoves.filter { ($0.quality?.severity ?? 0) >= MoveQuality.mistake.severity }
    }

    var body: some View {
        StudyForm {
            Section {
                LabeledContent("Result", value: record.result.rawValue.capitalized)
                LabeledContent("You played", value: record.playerSide.rawValue.capitalized)
                if let accuracy = record.accuracy {
                    LabeledContent("Accuracy", value: "\(Int(accuracy.rounded()))%")
                }
                if let opening = record.openingName {
                    LabeledContent("Opening", value: opening)
                }
                let quick = keyMoments.filter { ($0.thinkSeconds ?? 99) < 6 }.count
                if !keyMoments.isEmpty {
                    LabeledContent("Played in under 6 seconds", value: "\(quick) of \(keyMoments.count) big mistakes")
                }
            }
            Section {
                if keyMoments.isEmpty {
                    Text("No mistakes or blunders in this game.").foregroundStyle(.secondary)
                }
                ForEach(keyMoments, id: \.ply) { move in
                    moment(move)
                }
            } header: {
                Text("Moments to learn from")
            } footer: {
                Text("Show on board plays your move and then the better one on the board. Practice sets up the position so you can find the move yourself.")
            }
        }
        .navigationTitle("vs \(record.opponentName)")
    }

    private func moment(_ move: MoveRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text("\(move.ply / 2 + 1).\(move.side == .white ? "" : "..")")
                    .font(.body.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text(move.san).font(.body.monospaced().weight(.semibold))
                if let quality = move.quality { QualityBadge(quality: quality) }
                Spacer()
                if let seconds = move.thinkSeconds {
                    Label("\(Int(seconds.rounded())) s", systemImage: "timer")
                        .font(.caption)
                        .foregroundStyle(seconds < 6 ? .orange : .secondary)
                }
            }
            if let best = move.bestSAN, best != move.san {
                Text("Better was \(best), \(SpokenNotation.speak(san: best)).")
                    .font(.callout)
            }
            if let theme = move.themes.first {
                Text(LessonBuilder.themeTitle(theme))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            HStack {
                Button("Show on board", systemImage: "eye") {
                    openBoard()
                    Task {
                        try? await Task.sleep(for: .seconds(model.boardOpen ? 0 : 1.5))
                        await model.showGameMoment(move)
                    }
                }
                if let lesson = model.lesson(for: move, in: record) {
                    Button("Practice", systemImage: "graduationcap") {
                        openBoard()
                        Task { await model.startLesson(lesson) }
                    }
                }
            }
            .buttonStyle(.bordered)
        }
        .padding(.vertical, 4)
    }
}

/// The things most worth doing now, from the coach's plan: the first one is what the board opens on.
private struct UpNextSection: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        let activities = Array(model.activities.prefix(5))
        Section {
            if activities.isEmpty {
                Text("Play a game or import your chess.com games, and your coach will plan what to work on.")
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(activities.enumerated()), id: \.element.id) { index, activity in
                HStack(alignment: .top, spacing: 12) {
                    Image(systemName: activity.kind == .game ? "checkerboard.rectangle" : "graduationcap")
                        .font(index == 0 ? .title2 : .body)
                        .frame(width: 30)
                        .foregroundStyle(index == 0 ? .primary : .secondary)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(activity.title).font(index == 0 ? .headline : .body)
                        Text(activity.reason).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(activity.kind == .game ? "Play" : "Start", systemImage: "play.fill") {
                        openBoard()
                        Task { await model.startActivity(activity, greeting: nil) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(.vertical, 3)
            }
        } header: {
            Text("Up next")
        } footer: {
            Text("Planned from your latest games, your lessons and what your coach remembers about you.")
        }
    }
}
