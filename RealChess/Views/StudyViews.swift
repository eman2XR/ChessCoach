import Charts
import CoachCore
import SwiftUI

/// A rival's portrait: their symbol in a coloured medallion, or a brass one for the player.
struct RivalPortrait: View {
    let id: String
    var size: CGFloat = 34

    private var look: (symbol: String, color: Color) {
        guard let rival = Rivals.rival(id: id) else { return ("person.fill", Theme.brass) }
        let color: Color = switch rival.style {
        case .attacker: Color(red: 0.72, green: 0.24, blue: 0.18)
        case .wall: Color(red: 0.24, green: 0.38, blue: 0.62)
        case .grinder: Color(red: 0.30, green: 0.48, blue: 0.30)
        case .hustler: Color(red: 0.50, green: 0.30, blue: 0.58)
        }
        return (rival.symbol, color)
    }

    var body: some View {
        Image(systemName: look.symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(Theme.cream)
            .frame(width: size, height: size)
            .background(look.color, in: .circle)
            .overlay(Circle().strokeBorder(Theme.brass, lineWidth: 1.5))
            .accessibilityHidden(true)
    }
}

/// A small flat board for a position, from the side to move, with the move's squares tinted.
struct MiniBoardView: View {
    let fen: String
    var move: String?
    var size: CGFloat = 150
    /// Files and ranks drawn in the edge squares, for a board that has to be read on its own, such as an export.
    var coordinates = false

    private static let glyphs: [Character: String] = [
        "K": "\u{2654}", "Q": "\u{2655}", "R": "\u{2656}", "B": "\u{2657}", "N": "\u{2658}", "P": "\u{2659}",
        "k": "\u{265A}", "q": "\u{265B}", "r": "\u{265C}", "b": "\u{265D}", "n": "\u{265E}", "p": "\u{265F}",
    ]

    private var squares: [[Character?]] {
        let placement = fen.split(separator: " ").first.map(String.init) ?? ""
        return placement.split(separator: "/").map { row in
            row.flatMap { character -> [Character?] in
                if let empty = character.wholeNumberValue { return Array(repeating: nil, count: empty) }
                return [character]
            }
        }
    }

    var body: some View {
        let whiteBelow = !fen.contains(" b ")
        let rows = squares
        let marked = move.map { [String($0.prefix(2)), String($0.dropFirst(2).prefix(2))] } ?? []
        let cell = size / 8
        VStack(spacing: 0) {
            ForEach(0..<8, id: \.self) { visualRow in
                HStack(spacing: 0) {
                    ForEach(0..<8, id: \.self) { visualColumn in
                        let row = whiteBelow ? visualRow : 7 - visualRow
                        let column = whiteBelow ? visualColumn : 7 - visualColumn
                        let name = "\(Character(UnicodeScalar(97 + column)!))\(8 - row)"
                        let light = (row + column).isMultiple(of: 2)
                        let piece = rows.indices.contains(row) && rows[row].indices.contains(column) ? rows[row][column] : nil
                        ZStack {
                            Rectangle().fill(light ? Color(red: 0.93, green: 0.86, blue: 0.72) : Color(red: 0.62, green: 0.45, blue: 0.30))
                            if marked.contains(name) { Rectangle().fill(Color.yellow.opacity(0.45)) }
                            if coordinates {
                                let ink = light ? Color(red: 0.62, green: 0.45, blue: 0.30) : Color(red: 0.93, green: 0.86, blue: 0.72)
                                if visualRow == 7 {
                                    Text(String(name.prefix(1)))
                                        .font(.system(size: cell * 0.2, weight: .semibold))
                                        .foregroundStyle(ink)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                        .padding(cell * 0.05)
                                }
                                if visualColumn == 0 {
                                    Text(String(name.dropFirst()))
                                        .font(.system(size: cell * 0.2, weight: .semibold))
                                        .foregroundStyle(ink)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                        .padding(cell * 0.05)
                                }
                            }
                            if let piece, let glyph = Self.glyphs[piece] {
                                Text(glyph)
                                    .font(.system(size: cell * 0.82))
                                    .foregroundStyle(piece.isUppercase ? Color.white : Color.black)
                                    .shadow(color: piece.isUppercase ? .black.opacity(0.8) : .white.opacity(0.4), radius: 0.6)
                            }
                        }
                        .frame(width: cell, height: cell)
                    }
                }
            }
        }
        .clipShape(.rect(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.brassDeep, lineWidth: 1.5))
        .accessibilityLabel("A chess position")
    }
}

/// News the coach has for the next game: a milestone, a new pattern, a tournament result.
struct NewsSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        if !model.pendingNews.isEmpty {
            Section("News") {
                ForEach(model.pendingNews, id: \.self) { line in
                    Label(line, systemImage: "sparkles")
                }
            }
        }
    }
}

/// The week's round robin: the table and the player's next game.
struct TournamentSection: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        if let tournament = model.tournament {
            Section {
                ForEach(Array(tournament.standings().enumerated()), id: \.element.entrant.id) { index, row in
                    HStack(spacing: 12) {
                        Text("\(index + 1)")
                            .font(Theme.serif(.headline))
                            .frame(width: 22)
                        RivalPortrait(id: row.entrant.id)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(Rivals.rival(id: row.entrant.id)?.fullName ?? "You")
                                .font(.headline)
                            Text(verbatim: "\(row.entrant.rating) Elo · \(row.played) of 4 played")
                                .font(.caption)
                                .foregroundStyle(Theme.cream.opacity(0.65))
                        }
                        Spacer()
                        Text(AppModel.points(row.points))
                            .font(.callout.monospacedDigit())
                    }
                    .padding(.vertical, 2)
                    .listRowBackground(row.entrant.id == Tournament.playerID ? Theme.brass.opacity(0.22) : Theme.walnutDeep.opacity(0.55))
                }
                if let rival = model.nextRival, let game = tournament.nextGame {
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Round \(game.round): you against \(rival.name)").font(.headline)
                            Text(rival.blurb).font(.caption).foregroundStyle(Theme.cream.opacity(0.7))
                        }
                        Spacer()
                        Button("Play", systemImage: "play.fill") {
                            openBoard()
                            Task { await model.playTournamentRound() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if tournament.isFinished {
                    Text("Finished: you came \(AppModel.ordinal(tournament.playerPlace)). A new tournament starts on Monday.")
                        .foregroundStyle(Theme.cream.opacity(0.8))
                }
            } header: {
                Text("This week's tournament")
            } footer: {
                Text("You and four rivals, one game against each, whenever you like this week. Their games against each other are played as you go. Win it for a trophy.")
            }
        }
    }
}

/// The player's week on chess.com, with their best move to find again.
struct WeekSection: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        if let recap = model.weeklyRecap {
            Section {
                Text(model.recapText(recap))
                    .fixedSize(horizontal: false, vertical: true)
                if let best = recap.bestMove {
                    HStack(alignment: .top, spacing: 14) {
                        MiniBoardView(fen: best.fenBefore, size: 120)
                        VStack(alignment: .leading, spacing: 8) {
                            Text("Your best moment").font(.headline)
                            Text("Against \(best.opponent), \(best.date.formatted(.dateTime.weekday(.wide))).")
                                .font(.callout)
                                .foregroundStyle(Theme.cream.opacity(0.75))
                            Button("Find it again", systemImage: "scope") {
                                guard let lesson = model.findAgainLesson(id: "\(best.gameID)-\(best.uci)", fen: best.fenBefore, uci: best.uci,
                                                                         san: best.san, opponent: best.opponent, pattern: best.pattern) else { return }
                                openBoard()
                                Task { await model.startLesson(lesson) }
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } header: {
                Text("Your week")
            }
        }
    }
}

/// The chess.com rating over time, with the season goal.
struct ProgressSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let history = model.ratingHistory
        if history.count >= 2 {
            Section {
                Chart {
                    ForEach(Array(history.enumerated()), id: \.offset) { _, point in
                        LineMark(x: .value("Date", point.date), y: .value("Rating", point.rating))
                            .foregroundStyle(Theme.brass)
                            .interpolationMethod(.monotone)
                    }
                    if let goal = model.study.state.goal {
                        RuleMark(y: .value("Goal", goal.rating))
                            .foregroundStyle(Theme.cream.opacity(0.7))
                            .lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 4]))
                            .annotation(position: .top, alignment: .leading) {
                                Text("Goal \(goal.rating)").font(.caption).foregroundStyle(Theme.cream.opacity(0.8))
                            }
                    }
                }
                .chartYScale(domain: .automatic(includesZero: false))
                .frame(height: 150)
                .padding(.vertical, 6)
                if let text = model.goalProgressText {
                    Text(text)
                } else {
                    NavigationLink {
                        LevelPage()
                    } label: {
                        Label("Set a season goal", systemImage: "flag.checkered")
                    }
                }
            } header: {
                Text("Your \(model.study.state.goal?.timeClass.title ?? model.mainTimeClass?.title ?? "") rating on chess.com")
            }
        }
    }
}

/// What the player has won: trophies and plaques on the shelf, and the chess sets they unlock.
struct StudySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let trophies = model.study.state.trophies.sorted { $0.date > $1.date }
        Section {
            if trophies.isEmpty {
                Text("Win the weekly tournament or reach a rating milestone on chess.com, and it goes on the shelf beside your board.")
                    .foregroundStyle(Theme.cream.opacity(0.75))
            }
            ForEach(trophies) { trophy in
                HStack(spacing: 12) {
                    Image(systemName: trophy.kind == .milestone ? "rosette" : "trophy.fill")
                        .font(.title3)
                        .foregroundStyle(trophy.kind == .tournamentRunnerUp ? Color(white: 0.85) : Theme.brass)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(trophy.title).font(.headline)
                        Text(trophy.detail).font(.caption).foregroundStyle(Theme.cream.opacity(0.65))
                    }
                }
            }
            ForEach(ChessSetStyle.allCases.filter { $0.requirement != nil }) { style in
                HStack {
                    Image(systemName: model.isUnlocked(style) ? "checkerboard.rectangle" : "lock.fill")
                        .frame(width: 30)
                    Text("\(style.title) chess set")
                    Spacer()
                    Text(model.isUnlocked(style) ? "Unlocked" : (style.requirement ?? ""))
                        .font(.caption)
                        .foregroundStyle(Theme.cream.opacity(0.7))
                }
            }
        } header: {
            Text("Your study")
        }
    }
}

/// Every pattern the player can collect, with their finds and a way to learn the missing ones.
struct PatternBookPage: View {
    @Environment(AppModel.self) private var model
    let openBoard: () -> Void

    var body: some View {
        let finds = model.patternFinds
        StudyForm {
            Section {
                Text("Every tactic you play in a real game goes in here, with the position. The ones you haven't played yet have a lesson to learn them.")
                    .foregroundStyle(Theme.cream.opacity(0.8))
            }
            ForEach(PatternKind.allCases) { kind in
                let mine = finds.filter { $0.kind == kind }
                Section {
                    if let latest = mine.first {
                        HStack(alignment: .top, spacing: 14) {
                            MiniBoardView(fen: latest.fenBefore, move: latest.uci, size: 110)
                            VStack(alignment: .leading, spacing: 6) {
                                Text("Found \(mine.count) time\(mine.count == 1 ? "" : "s")").font(.headline)
                                Text("Latest against \(latest.opponent), \(latest.date.formatted(.dateTime.month(.abbreviated).day())).")
                                    .font(.callout)
                                    .foregroundStyle(Theme.cream.opacity(0.75))
                                Button("Find it again", systemImage: "scope") {
                                    guard let lesson = model.findAgainLesson(id: latest.id, fen: latest.fenBefore, uci: latest.uci, san: latest.san,
                                                                             opponent: latest.opponent, pattern: kind) else { return }
                                    openBoard()
                                    Task { await model.startLesson(lesson) }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    } else {
                        HStack {
                            Text("Not found yet").foregroundStyle(Theme.cream.opacity(0.65))
                            Spacer()
                            if let lesson = model.curriculum.first(where: { $0.id == kind.lessonID }) {
                                Button("Learn it", systemImage: "graduationcap") {
                                    openBoard()
                                    Task { await model.startLesson(lesson) }
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    }
                } header: {
                    Label(kind.title, systemImage: mine.isEmpty ? "circle.dashed" : "checkmark.seal.fill")
                } footer: {
                    Text(kind.blurb)
                }
            }
        }
        .navigationTitle("Your pattern book")
    }
}
