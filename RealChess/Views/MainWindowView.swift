import AVFoundation
import CoachCore
import SwiftUI

/// Setup and settings in tabs: playing, lessons, the coach, the board, and the game so far.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow

    var body: some View {
        @Bindable var settings = model.settings
        TabView {
            ReviewTab(openBoard: openBoardIfNeeded)
                .tabItem { Label("Review", systemImage: "list.bullet.clipboard") }
            PlayTab(toggleBoard: toggleBoard, openBoard: openBoardIfNeeded)
                .tabItem { Label("Play", systemImage: "checkerboard.rectangle") }
            NavigationStack {
                Form { LessonsSection(openBoard: openBoardIfNeeded) }
                    .navigationTitle("Lessons")
            }
            .tabItem { Label("Lessons", systemImage: "graduationcap") }
            CoachTab()
                .tabItem { Label("Coach", systemImage: "person.wave.2") }
            BoardTab()
                .tabItem { Label("Board", systemImage: "slider.horizontal.3") }
            HistoryTab()
                .tabItem { Label("History", systemImage: "clock.arrow.circlepath") }
        }
        .onChange(of: settings.teachNotation) { model.refreshBoardDecorations() }
        .onChange(of: settings.highlightLastMove) { model.refreshBoardDecorations() }
        .onChange(of: settings.soundEffects) { model.refreshBoardDecorations() }
        .onChange(of: settings.chessSet) { Task { await model.applyChessSet() } }
        .onChange(of: settings.soundVolume) { model.refreshBoardDecorations() }
        .onChange(of: settings.showEvaluation) { model.refreshBoardDecorations() }
        .task {
            // The app always starts at the board: if the system opened this window at launch, swap it for the
            // board. Later, the board's Menu button opens this window and it stays.
            guard !model.launchHandled else { return }
            model.launchHandled = true
            if !model.boardOpen {
                openWindow(id: AppModel.boardWindowID)
                try? await Task.sleep(for: .seconds(1))
                // For screenshots of this window in the simulator, it can be kept open.
                if !UserDefaults.standard.bool(forKey: "RealChessKeepMainWindow") {
                    dismissWindow(id: AppModel.mainWindowID)
                }
            }
        }
    }

    private func openBoardIfNeeded() {
        if !model.boardOpen { openWindow(id: AppModel.boardWindowID) }
    }

    private func toggleBoard() {
        if model.boardOpen {
            dismissWindow(id: AppModel.boardWindowID)
        } else {
            openWindow(id: AppModel.boardWindowID)
        }
    }
}

/// Opening the board, the current game at a glance, the next lesson, and the opponent.
private struct PlayTab: View {
    @Environment(AppModel.self) private var model
    let toggleBoard: () -> Void
    let openBoard: () -> Void

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Sit at a table and play a training game at your level, with a coach beside you who checks everything with Stockfish.")
                            .foregroundStyle(.secondary)
                        Button(action: toggleBoard) {
                            Label(model.boardOpen ? "Put the board away" : "Sit down and play",
                                  systemImage: model.boardOpen ? "xmark.circle" : "play.fill")
                                .font(.title3.weight(.semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.roundedRectangle(radius: 16))
                    }
                    .padding(.vertical, 6)
                    if model.boardOpen {
                        BoardStandControls()
                    }
                }

                Section("This game") {
                    LabeledContent("You play", value: model.game.playerSide == .white ? "White" : "Black")
                    LabeledContent("Opponent", value: settings.opponentFullStrength ? "Full strength" : "Rated \(model.currentOpponentRating)")
                    LabeledContent("Moves played", value: "\((model.game.moves.count + 1) / 2)")
                    if let accuracy = model.gameAccuracy {
                        LabeledContent("Your accuracy", value: "\(Int(accuracy.rounded()))%")
                    }
                    if let opening = model.currentOpening {
                        LabeledContent("Opening", value: opening.name)
                    }
                }

                let fromGames = model.library.openLessons.first
                let fromCurriculum = model.curriculumForPlayer.first { !model.library.completedLessonIDs.contains($0.id) }
                if fromGames != nil || fromCurriculum != nil {
                    Section("Next lessons") {
                        ForEach([fromGames, fromCurriculum].compactMap { $0 }) { next in
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(next.title).font(.headline)
                                    Text(next.category.map { "\(Curriculum.title(of: $0)) · \(next.summary)" } ?? next.summary)
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button("Start") {
                                    openBoard()
                                    Task { await model.startLesson(next) }
                                }
                                .buttonStyle(.borderedProminent)
                            }
                        }
                    }
                }

                Section {
                    Picker("You play", selection: $settings.sidePreference) {
                        ForEach(SidePreference.allCases) { Text($0.title).tag($0) }
                    }
                    Toggle("Full strength", isOn: $settings.opponentFullStrength)
                    if !settings.opponentFullStrength {
                        Toggle("Adjust to my level", isOn: $settings.adaptiveOpponent)
                        if settings.adaptiveOpponent {
                            LabeledContent("Opponent rating now", value: "\(settings.adaptiveRating)")
                        } else {
                            VStack(alignment: .leading) {
                                Text("Rating \(settings.opponentElo)")
                                Slider(
                                    value: Binding(get: { Double(settings.opponentElo) }, set: { settings.opponentElo = Int($0.rounded()) }),
                                    in: Double(CoachSettings.eloRange.lowerBound)...Double(CoachSettings.eloRange.upperBound),
                                    step: 10
                                )
                            }
                        }
                    }
                } header: {
                    Text("Opponent")
                } footer: {
                    Text("When it adjusts to your level, the opponent gets a little stronger after you win and gentler after you lose. Below 1320 it plays like a club player who sometimes slips.")
                }
            }
            .navigationTitle("Real Chess")
        }
    }
}

/// The talking coach, how often it speaks, and the voices.
private struct CoachTab: View {
    @Environment(AppModel.self) private var model
    @State private var apiKeyDraft = ""
    @State private var hasAPIKey = KeychainStore.read(KeychainStore.anthropicAccount) != nil
    @State private var hasGatewayToken = KeychainStore.read(KeychainStore.claudeGatewayAccount) != nil
    @State private var gatewayTokenDraft = ""
    @State private var hasOpenAIKey = RealtimeConversation.hasKey
    @State private var openAIKeyDraft = ""
    @State private var voices: [AVSpeechSynthesisVoice] = SystemCoachVoice.availableVoices()

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                CoachMemorySection()
                Section {
                    Toggle("Talk with the coach", isOn: $settings.useRealtimeVoice)
                    if settings.useRealtimeVoice {
                        Picker("Coaching style", selection: $settings.coachStyle) {
                            ForEach(PromptBuilder.CoachStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .onChange(of: settings.coachStyle) {
                            Task { await model.restartConversation() }
                        }
                        Picker("Thinks out loud before moving", selection: $settings.thinkAloud) {
                            ForEach(ThinkAloud.allCases) { Text($0.title).tag($0) }
                        }
                        Picker("Voice", selection: $settings.realtimeVoiceName) {
                            ForEach(CoachSettings.realtimeVoices, id: \.self) { Text(CoachSettings.voiceDescription($0)).tag($0) }
                        }
                        .onChange(of: settings.realtimeVoiceName) {
                            Task { await model.restartConversation() }
                        }
                        if hasOpenAIKey {
                            LabeledContent("OpenAI API key", value: RealtimeConversation.savedKeyDescription ?? "Saved")
                            Button("Remove OpenAI key", role: .destructive) {
                                KeychainStore.delete(KeychainStore.openAIAccount)
                                hasOpenAIKey = false
                            }
                        } else {
                            SecureField("OpenAI API key", text: $openAIKeyDraft)
                                .textContentType(.password)
                            Button("Save OpenAI key") {
                                hasOpenAIKey = KeychainStore.save(RealtimeConversation.cleanedKey(openAIKeyDraft), for: KeychainStore.openAIAccount)
                                openAIKeyDraft = ""
                            }
                            .disabled(openAIKeyDraft.isEmpty)
                        }
                        Toggle(isOn: Binding(
                            get: { settings.realtimeModel == RealtimeModels.full },
                            set: { settings.realtimeModel = $0 ? RealtimeModels.full : RealtimeModels.mini }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Stronger voice model")
                                Text("Follows the coaching rules more reliably and explains better, at about three times the cost of the standard model.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onChange(of: settings.realtimeModel) {
                            Task { await model.restartConversation() }
                        }
                        DisclosureGroup("Advanced") {
                            TextField("Realtime model", text: $settings.realtimeModel)
                                .autocorrectionDisabled()
                                .textInputAutocapitalization(.never)
                        }
                    }
                } header: {
                    Text("Live conversation")
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Just talk while the board is open: ask why a move is good, what your opponent wants, or what you should have played. The coach checks with Stockfish before answering, shows moves on the board, and can be interrupted. Your microphone is only streamed while you speak. A new voice takes effect right away.")
                        if let problem = model.coach.conversation.lastError {
                            Text("Last problem: \(problem)").foregroundStyle(.orange)
                        }
                    }
                }

                Section("Coaching") {
                    Picker("How often the coach speaks", selection: $settings.verbosity) {
                        Text("Only serious mistakes").tag(Verbosity.quiet)
                        Text("Important moments").tag(Verbosity.normal)
                        Text("More often").tag(Verbosity.chatty)
                    }
                    Toggle("Light up the pieces the coach talks about", isOn: $settings.coachArrows)
                }

                Section {
                    Picker("Explanations by", selection: $settings.brain) {
                        ForEach(BrainChoice.allCases) { Text($0.title).tag($0) }
                    }
                    if hasAPIKey {
                        LabeledContent("Anthropic API key", value: "Saved")
                        Button("Remove key", role: .destructive) {
                            KeychainStore.delete(KeychainStore.anthropicAccount)
                            hasAPIKey = false
                        }
                    } else {
                        SecureField("Anthropic API key", text: $apiKeyDraft)
                            .textContentType(.password)
                        Button("Save key") {
                            hasAPIKey = KeychainStore.save(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.anthropicAccount)
                            apiKeyDraft = ""
                        }
                        .disabled(apiKeyDraft.isEmpty)
                    }
                    TextField("Claude model", text: $settings.claudeModel)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    Picker("System voice", selection: $settings.voiceIdentifier) {
                        Text("Best available").tag(String?.none)
                        ForEach(voices, id: \.identifier) { voice in
                            Text("\(voice.name) (\(SystemCoachVoice.qualityLabel(voice)))").tag(Optional(voice.identifier))
                        }
                    }
                    VStack(alignment: .leading) {
                        Text("Speaking rate")
                        Slider(value: $settings.speechRate, in: 0.35...0.6)
                    }
                    Button("Use my Personal Voice") {
                        Task {
                            _ = await SystemCoachVoice.requestPersonalVoice()
                            voices = SystemCoachVoice.availableVoices()
                        }
                    }
                } header: {
                    Text("When not talking live")
                } footer: {
                    Text("Used when live conversation is off or unavailable. Automatic uses Claude when a key is saved, otherwise the built-in coach; either way the coach only says what the engine has checked.")
                }

                Section {
                    Toggle("Claude is the coach", isOn: $settings.claudeChoosesMoves)
                        .onChange(of: settings.claudeChoosesMoves) {
                            Task { await model.restartConversation() }
                        }
                    Toggle("Read aloud with the OpenAI voice", isOn: $settings.claudeReadsWithOpenAIVoice)
                    TextField("Claude endpoint", text: $settings.claudeEndpoint)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                    HStack {
                        Button("GenAIBridge in this app") { settings.claudeEndpoint = ClaudeClient.genAIBridgeInApp }
                        Button("Use GenAIBridge") { settings.claudeEndpoint = ClaudeClient.genAIBridgeEndpoint }
                        Button("Use Anthropic API") { settings.claudeEndpoint = ClaudeClient.anthropicEndpoint }
                    }
                    if hasGatewayToken {
                        LabeledContent("Gateway token", value: "Saved")
                        Button("Remove token", role: .destructive) {
                            KeychainStore.delete(KeychainStore.claudeGatewayAccount)
                            hasGatewayToken = false
                        }
                    } else {
                        SecureField("Gateway token (instead of an API key)", text: $gatewayTokenDraft)
                            .textContentType(.password)
                        Button("Save token") {
                            hasGatewayToken = KeychainStore.save(gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.claudeGatewayAccount)
                            gatewayTokenDraft = ""
                        }
                        .disabled(gatewayTokenDraft.isEmpty)
                    }
                } header: {
                    Text("Claude as the opponent")
                } footer: {
                    Text("Claude writes everything the coach says and the system voice reads it; the live voice is off. Stockfish proposes its five best moves; Claude picks one that suits you and says why before playing it. It uses the Claude model above. GenAIBridge, Apple's internal gateway to Floodgate, needs no key when it runs on this device; the Anthropic API uses the key above. If Claude is unavailable, the engine chooses as before.")
                }

                Section {
                    Button("Test the voice", systemImage: "speaker.wave.2") {
                        model.coach.voice.voiceIdentifier = settings.voiceIdentifier
                        model.coach.voice.rate = settings.speechRate
                        Task { await model.coach.speakSample("Knight to f3. Before you let go of a piece, check what it leaves undefended.") }
                    }
                }
            }
            .navigationTitle("Coach")
        }
    }
}

/// Learning aids, sounds, and the evaluation bar.
private struct BoardTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        NavigationStack {
            Form {
                Section {
                    Toggle("Show square names", isOn: $settings.teachNotation)
                    Toggle("Highlight the last move", isOn: $settings.highlightLastMove)
                    Toggle("Legal-move dots while holding a piece", isOn: $settings.trainingAids)
                    Toggle("Rate my moves against Stockfish", isOn: $settings.rateMoves)
                    Toggle("Show who is winning", isOn: $settings.showEvaluation)
                } header: {
                    Text("Learning")
                } footer: {
                    Text("Square names puts letters and numbers along the edge of the board and names the square under a piece while you hold it. The coach names squares too, so you learn to read and say moves.")
                }

                Section {
                    Picker("Set", selection: $settings.chessSet) {
                        ForEach(ChessSetStyle.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    BoardStandControls()
                } header: {
                    Text("Chess set")
                } footer: {
                    Text(settings.chessSet == .wood
                         ? "Wooden set: \"Classic wooden chess set\" by Numbian on Sketchfab, CC BY 4.0. Marble set: Poly Haven, CC0. At 100% the board is real tournament size; the tilt lifts the far edge toward you."
                         : "Marble set: Poly Haven, CC0. At 100% the board is real tournament size; the tilt lifts the far edge toward you.")
                }

                Section("Sound") {
                    Toggle("Sound effects", isOn: $settings.soundEffects)
                    if settings.soundEffects {
                        HStack {
                            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                            Slider(value: $settings.soundVolume, in: 0...1)
                            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .navigationTitle("Board")
        }
    }
}

/// The moves of this game rated against Stockfish, what was said, and recurring patterns.
private struct HistoryTab: View {
    @Environment(AppModel.self) private var model

    /// One rated move: its number, the move, Stockfish's verdict, and the best move when it was something else.
    private func reviewRow(_ review: MoveReview) -> some View {
        HStack(spacing: 12) {
            Text("\((review.ply + 1) / 2).")
                .font(.body.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 34, alignment: .trailing)
            Text(review.san)
                .font(.body.monospaced().weight(.semibold))
                .frame(width: 70, alignment: .leading)
            QualityBadge(quality: review.quality)
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(review.rankDescription).font(.callout)
                if review.rank != 1, let best = review.options.first {
                    Text("Best was \(best.san), \(SpokenNotation.speak(san: best.san))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    if model.reviews.isEmpty {
                        Text("Your moves will be rated here as you play.").foregroundStyle(.secondary)
                    } else {
                        if let accuracy = model.gameAccuracy {
                            LabeledContent("Accuracy", value: "\(Int(accuracy.rounded()))%")
                        }
                        ForEach(model.reviews.reversed()) { review in
                            reviewRow(review)
                        }
                    }
                } header: {
                    Text("Your moves this game")
                } footer: {
                    Text("Each move is compared with Stockfish's top three choices in the same position. Scores are in pawns from your side: +1.0 means you are about a pawn ahead.")
                }
                if !model.coachReviews.isEmpty {
                    Section {
                        ForEach(model.coachReviews.reversed()) { review in
                            if model.isRatingHeld(review) {
                                LabeledContent("\((review.ply + 1) / 2). \(review.san)", value: "Rated after your reply")
                            } else {
                                reviewRow(review)
                            }
                        }
                    } header: {
                        Text("The coach's moves this game")
                    } footer: {
                        Text("The coach plays at your level, so many of its moves are deliberately not Stockfish's best.")
                    }
                }

                Section("What was said") {
                    if model.coach.lines.isEmpty {
                        Text("Nothing yet.").foregroundStyle(.secondary)
                    }
                    ForEach(model.coach.lines.reversed()) { line in
                        VStack(alignment: .leading, spacing: 4) {
                            Text(line.text)
                            Text(line.source).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }

                Section("Your patterns") {
                    let themes = model.studentProfile.recurringThemes(minimum: 1, limit: 5)
                    LabeledContent("Games played", value: "\(model.studentProfile.gamesPlayed)")
                    if themes.isEmpty {
                        Text("Recurring mistakes will show up here.").foregroundStyle(.secondary)
                    } else {
                        ForEach(themes, id: \.self) { theme in
                            Text(LessonBuilder.themeTitle(theme))
                        }
                    }
                }
            }
            .navigationTitle("History")
        }
    }
}

/// The board's size and tilt, shown on the Play tab while the board is out and in the Board settings.
struct BoardStandControls: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        LabeledContent("Board size", value: "\(Int((settings.boardScale * 100).rounded()))%")
        Text("Drag a corner of the board's volume to make it bigger or smaller.")
            .font(.caption)
            .foregroundStyle(.secondary)
        LabeledContent("Tilt toward me") {
            HStack {
                Slider(value: $settings.boardTilt, in: 0...35, step: 1)
                Text("\(Int(settings.boardTilt))°")
                    .monospacedDigit()
                    .frame(width: 52, alignment: .trailing)
            }
        }
        if settings.boardTilt != 0 {
            Button("Lay it flat") { settings.boardTilt = 0 }
        }
    }
}

/// What the coach remembers about the player: notes from conversations, positions waiting to come back, and
/// whether the board opens on the plan.
private struct CoachMemorySection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        let notebook = model.notebookStore.notebook
        Section {
            Toggle("Open the board on what to work on next", isOn: $settings.openToPlan)
            if notebook.notes.isEmpty {
                Text("Tell your coach about your goals, what you find hard, or how you like to play, and it will remember.")
                    .foregroundStyle(.secondary)
            }
            ForEach(notebook.notes.reversed()) { note in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Image(systemName: Self.symbol(for: note.kind)).foregroundStyle(.secondary).frame(width: 22)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(note.text)
                        Text(note.date.formatted(.dateTime.month(.abbreviated).day())).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Forget", systemImage: "trash", role: .destructive) {
                        model.notebookStore.update { $0.forget(note.id) }
                    }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                }
            }
            if !notebook.revisits.isEmpty {
                LabeledContent("Positions to revisit", value: "\(notebook.revisits.count), \(notebook.due().count) due now")
            }
        } header: {
            Text("What your coach remembers")
        } footer: {
            Text("Your coach keeps notes from your conversations, how your lessons went and what you usually play, and uses them in every session. Positions you miss come back after a day, then three, seven, fourteen and thirty days.")
        }
    }

    static func symbol(for kind: CoachNotebook.Note.Kind) -> String {
        switch kind {
        case .goal: "flag"
        case .struggle: "exclamationmark.triangle"
        case .preference: "heart"
        case .said: "quote.bubble"
        }
    }
}
