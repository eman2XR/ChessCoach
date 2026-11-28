import SwiftUI

/// Everything the player can change, grouped in four pages.
struct SettingsTab: View {
    var body: some View {
        NavigationStack {
            StudyForm {
                Section {
                    NavigationLink {
                        LevelPage()
                    } label: {
                        Label("Your level and chess.com", systemImage: "chart.line.uptrend.xyaxis")
                    }
                    NavigationLink {
                        CoachTab()
                    } label: {
                        Label("Coach and voice", systemImage: "person.wave.2")
                    }
                    NavigationLink {
                        BoardTab()
                    } label: {
                        Label("Board and sound", systemImage: "checkerboard.rectangle")
                    }
                    NavigationLink {
                        AboutPage()
                    } label: {
                        Label("About", systemImage: "info.circle")
                    }
                }
            }
            .navigationTitle("Settings")
        }
    }
}

/// The level the coach plays at, the chess.com account it comes from, and the side the player takes.
struct LevelPage: View {
    @Environment(AppModel.self) private var model
    @State private var problem: String?
    @State private var checking = false

    var body: some View {
        @Bindable var settings = model.settings
        @Bindable var model = model
        StudyForm {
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
            }

            Section {
                if settings.chessComUsername.isEmpty {
                    TextField("chess.com username", text: $model.usernameDraft)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .onSubmit { connect() }
                    Button(checking ? "Looking you up" : "Connect", systemImage: "link") { connect() }
                        .disabled(model.usernameDraft.trimmingCharacters(in: .whitespaces).isEmpty || checking)
                    if let problem {
                        Text(problem).foregroundStyle(.orange)
                    }
                } else {
                    LabeledContent("Username", value: settings.chessComUsername)
                    if let rating = model.library.latestChessComRating {
                        LabeledContent("Latest rating", value: "\(rating)")
                    }
                    ImportStatusRow()
                    Button("Disconnect", role: .destructive) { model.unlinkChessCom() }
                }
            } header: {
                Text("chess.com")
            } footer: {
                Text("Only your public games are read, from chess.com's public archive. Nothing is posted and no password is needed. Your coach builds lessons and practice games from the mistakes in them.")
            }

            Section {
                if let goal = model.study.state.goal {
                    Stepper("Goal: \(String(goal.rating)) in \(goal.timeClass.title)",
                            value: Binding(get: { goal.rating }, set: { model.setGoal(rating: $0, date: goal.date) }), in: 400...3000, step: 50)
                    DatePicker("By", selection: Binding(get: { goal.date }, set: { model.setGoal(rating: goal.rating, date: $0) }),
                               in: Date.now..., displayedComponents: .date)
                    if let progress = model.goalProgressText { Text(progress) }
                    Button("Remove the goal", role: .destructive) { model.clearGoal() }
                } else {
                    Button("Set a season goal", systemImage: "flag.checkered") {
                        let current = model.ratingHistory.last?.rating ?? model.playerRating
                        var target = (current / 100 + 1) * 100
                        if target - current < 50 { target += 100 }
                        model.setGoal(rating: target, date: Date.now.addingTimeInterval(60 * 86_400))
                    }
                }
            } header: {
                Text("Season goal")
            } footer: {
                Text("A target for your chess.com rating. The Today tab shows how you're doing, and your coach mentions it in your weekly recap.")
            }

            Section {
                Picker("You play", selection: $settings.sidePreference) {
                    ForEach(SidePreference.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Full strength", isOn: $settings.opponentFullStrength)
                if !settings.opponentFullStrength {
                    Toggle("Adjust to my level", isOn: $settings.adaptiveOpponent)
                    if settings.adaptiveOpponent {
                        LabeledContent("The coach plays at", value: "about \(AppModel.shownRating(settings.adaptiveRating)) Elo")
                        if settings.adaptiveRating != CoachSettings.beginnerRating {
                            Button("Start again at beginner level") { settings.adaptiveRating = CoachSettings.beginnerRating }
                        }
                    } else {
                        VStack(alignment: .leading) {
                            Text("Rating \(settings.opponentElo) Elo")
                            Slider(
                                value: Binding(get: { Double(settings.opponentElo) }, set: { settings.opponentElo = Int($0.rounded()) }),
                                in: Double(CoachSettings.eloRange.lowerBound)...Double(CoachSettings.eloRange.upperBound),
                                step: 10
                            )
                        }
                    }
                }
            } header: {
                Text("Games against the coach")
            } footer: {
                Text("When it adjusts to your level, the coach gets a little stronger after you win and gentler after you lose, so games stay close.")
            }
        }
        .navigationTitle("Your level")
    }

    private func connect() {
        let name = model.usernameDraft
        checking = true
        problem = nil
        Task {
            problem = await model.connectFromSettings(name)
            checking = false
            if problem == nil { model.usernameDraft = "" }
        }
    }
}

/// The version, the acknowledgements, starting over, and the developer's tools.
struct AboutPage: View {
    @Environment(AppModel.self) private var model
    @State private var confirmingStartOver = false

    private var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(short) (\(build))"
    }

    var body: some View {
        @Bindable var settings = model.settings
        StudyForm {
            Section {
                LabeledContent("Version", value: version)
                NavigationLink("Acknowledgements") { AcknowledgementsPage() }
            } footer: {
                Text("Every move is played and checked by Stockfish, running on this device.")
            }

            Section {
                Button("Start over", role: .destructive) { confirmingStartOver = true }
            } footer: {
                Text("Forgets your games, lessons, progress and chess.com account, and the coach welcomes you again. Use it to hand the app to someone new. Keys and display settings stay.")
            }

            Section {
                Toggle("Developer tools", isOn: $settings.developerTools)
            } footer: {
                Text("Shows the Report button on the board, model and endpoint settings, and daily lessons read from GitHub.")
            }
        }
        .navigationTitle("About")
        .confirmationDialog("Start over?", isPresented: $confirmingStartOver, titleVisibility: .visible) {
            Button("Start over", role: .destructive) { Task { await model.startOver() } }
        } message: {
            Text("Your games, lessons and progress will be forgotten.")
        }
    }
}

/// Where the engine, the chess sets, the puzzles and the opening names come from, and their licenses.
struct AcknowledgementsPage: View {
    private struct Credit: Identifiable {
        let name: String
        let detail: String
        var id: String { name }
    }

    private let credits = [
        Credit(name: "Stockfish 17", detail: "The chess engine, by the Stockfish developers. GPL-3.0. Its neural networks are distributed with it."),
        Credit(name: "ChessKit and ChessKitEngine", detail: "Chess rules and the engine bridge, by chesskit-app. MIT License."),
        Credit(name: "Marble chess set", detail: "By Riley Queen, from Poly Haven. CC0."),
        Credit(name: "Classic wooden chess set", detail: "By Numbian, from Sketchfab. CC BY 4.0; adapted for this app."),
        Credit(name: "Puzzles", detail: "From the Lichess puzzle database. CC0."),
        Credit(name: "Opening names", detail: "From lichess-org/chess-openings. CC0."),
    ]

    var body: some View {
        StudyForm {
            Section {
                ForEach(credits) { credit in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(credit.name).font(.headline)
                        Text(credit.detail).font(.callout).foregroundStyle(Theme.cream.opacity(0.75))
                    }
                    .padding(.vertical, 2)
                }
            } footer: {
                Text("Stockfish is free software under the GNU General Public License, version 3. Its source is at github.com/official-stockfish/Stockfish.")
            }
        }
        .navigationTitle("Acknowledgements")
    }
}
