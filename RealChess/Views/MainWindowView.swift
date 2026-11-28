import AVFoundation
import CoachCore
import SwiftUI

/// Setup and settings in tabs: playing, lessons, the coach, the board, and the game so far.
struct MainWindowView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismissWindow) private var dismissWindow
    @Environment(\.dismiss) private var dismiss
    /// The open tab; a launch option can pick one for screenshots.
    @State private var tab = UserDefaults.standard.string(forKey: "RealChessDemoTab") ?? "Today"

    var body: some View {
        @Bindable var settings = model.settings
        TabView(selection: $tab) {
            TodayTab(openBoard: openBoardIfNeeded, toggleBoard: toggleBoard)
                .background { StudyWood().ignoresSafeArea() }
                .withoutSystemGlass()
                .tabItem { Label("Today", systemImage: "sun.max") }
                .tag("Today")
            LearnTab(openBoard: openBoardIfNeeded)
                .background { StudyWood().ignoresSafeArea() }
                .withoutSystemGlass()
                .tabItem { Label("Learn", systemImage: "graduationcap") }
                .tag("Learn")
            SettingsTab()
                .background { StudyWood().ignoresSafeArea() }
                .withoutSystemGlass()
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag("Settings")
        }
        .background { StudyWood().clipShape(.rect(cornerRadius: 46)) }
        .withoutSystemGlass()
        .clipShape(.rect(cornerRadius: 46))
        .onChange(of: settings.teachNotation) { model.refreshBoardDecorations() }
        .onChange(of: settings.highlightLastMove) { model.refreshBoardDecorations() }
        .onChange(of: settings.soundEffects) { model.refreshBoardDecorations() }
        .onChange(of: settings.chessSet) { Task { await model.applyChessSet() } }
        .onChange(of: settings.soundVolume) { model.refreshBoardDecorations() }
        .onChange(of: settings.showEvaluation) { model.refreshBoardDecorations() }
        .task {
            #if os(visionOS)
            // The app always starts at the board: if the system opened this window at launch, swap it for the
            // board. Later, the board's Menu button opens this window and it stays.
            guard !model.launchHandled else { return }
            model.launchHandled = true
            // For screenshots of this window alone in the simulator, the board can stay closed.
            if !model.boardOpen, !UserDefaults.standard.bool(forKey: "RealChessNoBoard") {
                openWindow(id: AppModel.boardWindowID)
                try? await Task.sleep(for: .seconds(1))
                // For screenshots of this window in the simulator, it can be kept open.
                if !UserDefaults.standard.bool(forKey: "RealChessKeepMainWindow") {
                    dismissWindow(id: AppModel.mainWindowID)
                }
            }
            #endif
        }
    }

    private func openBoardIfNeeded() {
        #if os(visionOS)
        if !model.boardOpen { openWindow(id: AppModel.boardWindowID) }
        #else
        // On iPhone this view is a sheet over the board.
        dismiss()
        #endif
    }

    private func toggleBoard() {
        #if os(visionOS)
        if model.boardOpen {
            dismissWindow(id: AppModel.boardWindowID)
        } else {
            openWindow(id: AppModel.boardWindowID)
        }
        #else
        dismiss()
        #endif
    }
}

/// The talking coach, how often it speaks, and the voices.
struct CoachTab: View {
    @Environment(AppModel.self) private var model
    @State private var apiKeyDraft = ""
    @State private var hasAPIKey = KeychainStore.read(KeychainStore.anthropicAccount) != nil
    @State private var hasGatewayToken = KeychainStore.read(KeychainStore.claudeGatewayAccount) != nil
    @State private var gatewayTokenDraft = ""
    @State private var hasOpenAIKey = RealtimeConversation.hasKey
    @State private var openAIKeyDraft = ""
    @State private var voices: [AVSpeechSynthesisVoice] = SystemCoachVoice.availableVoices()
    @State private var hasGeminiKey = KeychainStore.hasGeminiKey
    @State private var geminiKeyDraft = ""

    var body: some View {
        @Bindable var settings = model.settings
        let mode = settings.coachMode
        let usesOpenAIVoice = mode == .live || (mode == .claude && settings.claudeReadsWithOpenAIVoice && hasOpenAIKey)
        StudyForm {
                Section {
                    Picker("Coach", selection: model.coachModeBinding) {
                        // Claude is offered once it can be reached: built in, or with the player's own key.
                        ForEach(CoachMode.allCases.filter { $0 != .claude || ClaudeClient.isConfigured || mode == .claude }) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(mode.summary)
                        if mode != .builtIn, !hasOpenAIKey {
                            Text(mode == .live ? "Needs an OpenAI key, under Accounts below." : "Without an OpenAI key, the system voice reads it.")
                                .foregroundStyle(.orange)
                        }
                        if mode == .live, let problem = model.coach.conversation.lastError {
                            Text(settings.developerTools ? "Last problem: \(problem)" : "The live voice couldn't connect. Check your OpenAI key and internet connection.")
                                .foregroundStyle(.orange)
                        }
                    }
                }

                Section("How the coach talks") {
                    Picker("How often", selection: $settings.verbosity) {
                        Text("Only serious mistakes").tag(Verbosity.quiet)
                        Text("Important moments").tag(Verbosity.normal)
                        Text("More often").tag(Verbosity.chatty)
                    }
                    Toggle("Light up the pieces the coach talks about", isOn: $settings.coachArrows)
                    if mode == .live {
                        Picker("Coaching style", selection: $settings.coachStyle) {
                            ForEach(PromptBuilder.CoachStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                        }
                        .onChange(of: settings.coachStyle) {
                            Task { await model.restartConversation() }
                        }
                        Picker("Thinks out loud before moving", selection: $settings.thinkAloud) {
                            ForEach(ThinkAloud.allCases) { Text($0.title).tag($0) }
                        }
                        Toggle(isOn: Binding(
                            get: { settings.realtimeModel == RealtimeModels.full },
                            set: { settings.realtimeModel = $0 ? RealtimeModels.full : RealtimeModels.mini }
                        )) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Stronger voice model")
                                Text("Follows the coaching rules more reliably and explains better, at about three times the cost.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .onChange(of: settings.realtimeModel) {
                            Task { await model.restartConversation() }
                        }
                    }
                    if mode == .builtIn, settings.developerTools {
                        Picker("Explanations by", selection: $settings.brain) {
                            ForEach(BrainChoice.allCases) { Text($0.title).tag($0) }
                        }
                    }
                }

                Section {
                    if mode == .claude {
                        Toggle("Read aloud with the OpenAI voice", isOn: $settings.claudeReadsWithOpenAIVoice)
                    }
                    if usesOpenAIVoice {
                        Picker("Voice", selection: $settings.realtimeVoiceName) {
                            ForEach(mode == .claude ? CoachSettings.readingVoices : CoachSettings.realtimeVoices, id: \.self) {
                                Text(CoachSettings.voiceDescription($0)).tag($0)
                            }
                        }
                        .onChange(of: settings.realtimeVoiceName) {
                            Task { await model.restartConversation() }
                        }
                        if mode == .claude {
                            VStack(alignment: .leading, spacing: 6) {
                                Text("How the coach sounds")
                                TextField("A calm, wise old coach", text: $settings.coachVoiceStyle, axis: .vertical)
                                    .lineLimit(2...5)
                                    .font(.callout)
                                Text("Describe the voice in your own words: age, mood, pace, accent. Leave it empty for a calm, wise old coach.")
                                    .font(.caption)
                                    .foregroundStyle(Theme.cream.opacity(0.6))
                            }
                        }
                    } else {
                        if hasGeminiKey {
                        Picker("Voice", selection: $settings.geminiVoiceName) {
                            ForEach(GeminiSpeech.voices, id: \.name) { voice in
                                Text("\(voice.name) (\(voice.description))").tag(voice.name)
                            }
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            Text("How the coach sounds")
                            TextField("A calm, wise old coach", text: $settings.coachVoiceStyle, axis: .vertical)
                                .lineLimit(2...5)
                                .font(.callout)
                            Text("Gemini reads the lines this way. Leave it empty for a calm, wise old coach.")
                                .font(.caption)
                                .foregroundStyle(Theme.cream.opacity(0.6))
                        }
                        }
                        // The system voice also reads whenever Gemini can't, for example once its daily quota is used.
                        Picker(hasGeminiKey ? "When Gemini is unavailable" : "Voice", selection: $settings.voiceIdentifier) {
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
                        if !SystemCoachVoice.hasPremiumVoice {
                            Text("Siri's voices can't be used by apps. For a better system voice, download an Enhanced or Premium English voice in Settings, Accessibility, Read & Speak, Voices.")
                                .font(.caption)
                                .foregroundStyle(Theme.cream.opacity(0.6))
                        }
                    }
                    Button("Test the voice", systemImage: "speaker.wave.2") {
                        model.coach.voice.voiceIdentifier = settings.voiceIdentifier
                        model.coach.voice.rate = settings.speechRate
                        Task { await model.coach.speakSample("Nice try. Before you let go of a piece, look at what it leaves behind. Here, my knight can take your pawn for free.") }
                    }
                } header: {
                    Text("Voice")
                }

                CoachMemorySection()

                Section {
                    DisclosureGroup("Accounts and connection") {
                        if hasGeminiKey {
                            LabeledContent("Gemini key", value: "Saved")
                            Button("Remove Gemini key", role: .destructive) {
                                KeychainStore.delete(KeychainStore.geminiAccount)
                                hasGeminiKey = false
                            }
                        } else {
                            SecureField("Gemini API key", text: $geminiKeyDraft)
                                .textContentType(.password)
                            Button("Save Gemini key") {
                                hasGeminiKey = KeychainStore.save(geminiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.geminiAccount)
                                geminiKeyDraft = ""
                            }
                            .disabled(geminiKeyDraft.isEmpty)
                        }
                        if hasOpenAIKey {
                            LabeledContent("OpenAI key", value: RealtimeConversation.savedKeyDescription ?? "Saved")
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
                        if settings.developerTools {
                        Picker("Claude through", selection: $settings.claudeEndpoint) {
                            Text("GenAIBridge in this app").tag(ClaudeClient.genAIBridgeInApp)
                            Text("GenAIBridge app on this device").tag(ClaudeClient.genAIBridgeEndpoint)
                            Text("Anthropic API").tag(ClaudeClient.anthropicEndpoint)
                            if ![ClaudeClient.genAIBridgeInApp, ClaudeClient.genAIBridgeEndpoint, ClaudeClient.anthropicEndpoint].contains(settings.claudeEndpoint) {
                                Text("Custom").tag(settings.claudeEndpoint)
                            }
                        }
                        }
                        if settings.claudeEndpoint == ClaudeClient.anthropicEndpoint || hasAPIKey {
                            if hasAPIKey {
                                LabeledContent("Anthropic key", value: "Saved")
                                Button("Remove Anthropic key", role: .destructive) {
                                    KeychainStore.delete(KeychainStore.anthropicAccount)
                                    hasAPIKey = false
                                }
                            } else {
                                SecureField("Anthropic API key", text: $apiKeyDraft)
                                    .textContentType(.password)
                                Button("Save Anthropic key") {
                                    hasAPIKey = KeychainStore.save(apiKeyDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.anthropicAccount)
                                    apiKeyDraft = ""
                                }
                                .disabled(apiKeyDraft.isEmpty)
                            }
                        }
                        if settings.claudeEndpoint != ClaudeClient.genAIBridgeInApp, settings.claudeEndpoint != ClaudeClient.anthropicEndpoint {
                            if hasGatewayToken {
                                LabeledContent("Gateway token", value: "Saved")
                                Button("Remove token", role: .destructive) {
                                    KeychainStore.delete(KeychainStore.claudeGatewayAccount)
                                    hasGatewayToken = false
                                }
                            } else {
                                SecureField("Gateway token (optional)", text: $gatewayTokenDraft)
                                    .textContentType(.password)
                                Button("Save token") {
                                    hasGatewayToken = KeychainStore.save(gatewayTokenDraft.trimmingCharacters(in: .whitespacesAndNewlines), for: KeychainStore.claudeGatewayAccount)
                                    gatewayTokenDraft = ""
                                }
                                .disabled(gatewayTokenDraft.isEmpty)
                            }
                        }
                        if settings.developerTools {
                        TextField("Claude endpoint", text: $settings.claudeEndpoint)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Claude model", text: $settings.claudeModel)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        TextField("Live voice model", text: $settings.realtimeModel)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                        }
                    }
                } footer: {
                    Text(settings.developerTools
                         ? "GenAIBridge in this app reaches Claude through Floodgate with your AppleConnect sign-in and needs no key. The OpenAI key is used for the live voice and for reading Claude's words aloud. If Claude is unavailable, the engine chooses the coach's moves and the built-in coach speaks."
                         : "Keys stay on this device. An OpenAI key gives the coach a natural voice and lets you talk with it live; an Anthropic key lets Claude coach you. Without any key, the built-in coach still checks every move with Stockfish.")
                }
            }
            .navigationTitle("Coach and voice")
    }
}

/// Learning aids, sounds, and the evaluation bar.
struct BoardTab: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var settings = model.settings
        StudyForm {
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
                        ForEach(ChessSetStyle.allCases.filter(model.isUnlocked)) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    ForEach(ChessSetStyle.allCases.filter { !model.isUnlocked($0) }) { style in
                        LabeledContent {
                            Text(style.requirement ?? "").font(.caption)
                        } label: {
                            Label("\(style.title) set", systemImage: "lock.fill")
                        }
                    }
                    BoardStandControls()
                } header: {
                    Text("Chess set")
                } footer: {
                    Text(settings.chessSet.model == .wood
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
            .navigationTitle("Board and sound")
    }
}

/// The moves of this game rated against Stockfish, what was said, and recurring patterns.
struct ThisGamePage: View {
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
        StudyForm {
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
                            // Which model said it is for the developer; players see who spoke.
                            Text(model.settings.developerTools ? line.source : (line.source == "You" ? "You" : "Coach"))
                                .font(.caption).foregroundStyle(.secondary)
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
            .navigationTitle("This game")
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
struct CoachMemorySection: View {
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
