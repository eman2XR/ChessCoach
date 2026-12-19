import CoachCore
import SwiftUI

/// The coach's panel behind the board.
struct CoachPanelView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var reportPressed = false
    /// The coach's expression after the student's last move.
    @State private var reaction: CoachAvatarView.Reaction?
    @AppStorage("showsCoachMoveRating") private var showsCoachMove = false
    @State private var confirmingNew = false

    /// The panel keeps one size: every part has a fixed slot, and long replies shrink to fit their bubble.
    static let panelSize = CGSize(width: 540, height: 660)

    /// Which part of the panel to show. The headset shows the whole panel; a phone shows its parts as small overlays
    /// around the board.
    enum Part {
        case full
        /// The coach's portrait and latest line.
        case caption
        /// The welcome, the lesson, the move rating or what the student just said, whichever applies.
        case context
        /// The row of buttons, or a column of them.
        case controls(vertical: Bool)
    }

    var part: Part = .full

    var body: some View {
        switch part {
        case .full: fullPanel
        case .caption: compactCaption
        case .context: compactContext
        case .controls(let vertical): compactControls(vertical: vertical)
        }
    }

    private var isCompactPart: Bool {
        if case .full = part { return false }
        return true
    }

    /// Whether the context part has anything to show.
    var hasContext: Bool {
        model.welcomeStep != nil || studentWords != nil || model.activeLesson != nil || showsMoveRating
    }

    private var showsMoveRating: Bool {
        model.settings.rateMoves && (model.reviews.last != nil || (model.settings.developerTools && model.coachReviews.last != nil))
    }

    private var fullPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let loading = model.lessonLoading {
                LessonLoadingCard(loading: loading)
                    .frame(maxWidth: .infinity)
            }
            coachRow
                .frame(height: 190, alignment: .top)
            if let step = model.welcomeStep {
                // The welcome takes the space of the status line, the card and the move list.
                welcomeCard(step)
                    .frame(maxWidth: .infinity, minHeight: 298, maxHeight: 298, alignment: .top)
            } else {
                // Each slot is a container with a fixed height, so it holds its space even when empty.
                VStack(alignment: .leading, spacing: 0) {
                    if let heard = studentWords {
                        studentBubble(heard)
                    } else if let status = model.statusMessage {
                        Label(status, systemImage: "flag.checkered")
                            .font(Theme.serif(.callout, weight: .semibold))
                            .foregroundStyle(Theme.brass)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 40, maxHeight: 40, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) {
                    if let lesson = model.activeLesson, lesson.kind != .themedGame {
                        lessonCard(lesson)
                    } else if model.settings.rateMoves, model.reviews.last != nil || (model.settings.developerTools && model.coachReviews.last != nil) {
                        moveRating
                    } else if let lesson = model.activeLesson {
                        lessonCard(lesson)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 206, maxHeight: 206, alignment: .top)
                VStack(alignment: .leading, spacing: 0) {
                    if model.settings.teachNotation {
                        moves
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 44, maxHeight: 44, alignment: .topLeading)
            }
            Spacer(minLength: 0)
            controls
        }
        .padding(22)
        .frame(width: Self.panelSize.width, height: Self.panelSize.height, alignment: .top)
        .foregroundStyle(Theme.cream)
        .woodPanel()
    }

    /// The coach's portrait with his latest lines beside it.
    private var coachRow: some View {
        HStack(alignment: .top, spacing: 14) {
            CoachAvatarView(mood: avatarMood, reaction: reaction)
                .frame(width: 112, height: 134)
                .onChange(of: model.reviews.last?.ply) {
                    guard let review = model.reviews.last, let kind = Self.reaction(to: review.quality) else { return }
                    reaction = CoachAvatarView.Reaction(kind: kind, start: .now)
                }
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(hearing ? .green : Theme.brass, lineWidth: hearing ? 3 : 2))
                .shadow(color: hearing ? .green.opacity(0.9) : .black.opacity(0.4), radius: hearing ? 12 : 4, y: hearing ? 0 : 2)
                .animation(.easeOut(duration: 0.2), value: hearing)
                // Level with the message box rather than the "Coach" title above it.
                .padding(.top, 38)
            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Coach")
                        .font(Theme.serif(.title3, weight: .bold))
                        .foregroundStyle(Theme.brass)
                    // Which coach is speaking, so a Claude game is easy to tell from a live-voice one, and the opening.
                    Text(headerCaption)
                        .font(Theme.serif(.caption).italic())
                        .foregroundStyle(Theme.cream.opacity(0.7))
                        .lineLimit(1)
                    Spacer(minLength: 6)
                    statusPill
                }
                .frame(height: 30)
                let recent = Array(model.coach.lines.filter { $0.source != "You" }.suffix(2))
                if recent.count == 2 {
                    speechBubble(recent[0].text, latest: false)
                }
                speechBubble(recent.last?.text ?? (model.boardShown ? "Pick up one of your pieces to begin." : "One moment, I'm getting the board ready."), latest: true)
            }
        }
    }

    /// Which coach is speaking when it isn't the built-in one, the level it plays at, and the opening.
    private var headerCaption: String {
        let mode = model.settings.coachMode == .builtIn ? nil : model.settings.coachMode.title
        // In a tournament game, who the opponent is; otherwise the coach's level.
        let level: String? = if let rival = model.currentRival {
            "vs \(rival.fullName), \(model.rivalRating(rival)) Elo"
        } else {
            model.welcomeStep == nil ? model.levelTitle : nil
        }
        return [mode, level, model.currentOpening?.name].compactMap { $0 }.joined(separator: " · ")
    }

    /// The coach's welcome, a step at a time: chess.com or not, the study of the player's games, what it found,
    /// and what they want to work on.
    @ViewBuilder
    private func welcomeCard(_ step: AppModel.WelcomeStep) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            switch step {
            case .asking, .checking, .failed:
                accountStep(step)
            case .studying:
                studyingStep
            case .overview(let findings):
                overviewStep(findings)
            case .goals:
                goalsStep
            }
        }
        .padding(16)
        .frame(maxHeight: .infinity, alignment: .top)
        .paperCard(cornerRadius: 14)
    }

    private func cardTitle(_ text: String, _ symbol: String) -> some View {
        Label(text, systemImage: symbol)
            .font(Theme.serif(.title3, weight: .semibold))
            .foregroundStyle(Theme.ink)
    }

    private func cardText(_ text: String) -> some View {
        Text(text)
            .font(Theme.serif(.callout))
            .foregroundStyle(Theme.inkSoft)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// A text field that reads on the cream card.
    private func paperField(_ prompt: String, text: Binding<String>) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .autocorrectionDisabled()
            .foregroundStyle(Theme.ink)
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(Color.white.opacity(0.8), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.brassDeep.opacity(0.6), lineWidth: 1))
    }

    @ViewBuilder
    private func accountStep(_ step: AppModel.WelcomeStep) -> some View {
        @Bindable var model = model
        cardTitle("Do you play on chess.com?", "person.crop.circle.badge.questionmark")
        cardText("Tell me your username and I'll read your recent public games to see how you play. Nothing is posted, and no password is needed.")
        HStack(spacing: 8) {
            paperField("chess.com username", text: $model.usernameDraft)
                .textInputAutocapitalization(.never)
                .onSubmit { connect() }
            Button("Study my games") { connect() }
                .buttonStyle(.borderedProminent)
                .tint(Theme.felt)
                .foregroundStyle(Theme.cream)
                .disabled(model.usernameDraft.trimmingCharacters(in: .whitespaces).isEmpty || step == .checking)
        }
        switch step {
        case .checking:
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text("Looking you up on chess.com").font(.callout).foregroundStyle(Theme.inkSoft)
            }
        case .failed(let problem):
            Text(problem).font(.callout).foregroundStyle(Color(red: 0.62, green: 0.18, blue: 0.12))
        default:
            EmptyView()
        }
        Spacer(minLength: 0)
        Button("I don't play on chess.com") {
            Task { await model.welcomeAsBeginner() }
        }
        .buttonStyle(.borderedProminent)
        .tint(Theme.walnut)
        .foregroundStyle(Theme.cream)
        .disabled(step == .checking)
    }

    @ViewBuilder
    private var studyingStep: some View {
        cardTitle("Studying your games", "magnifyingglass")
        switch model.library.importState {
        case .reviewing(let game, let total, let fraction):
            cardText("Going through game \(game) of \(total), move by move.")
            ProgressView(value: (Double(game - 1) + fraction) / Double(max(1, total)))
                .tint(Theme.felt)
        default:
            cardText("Downloading your latest games from chess.com.")
            ProgressView().tint(Theme.felt)
        }
        // Each game as it's finished, so the study visibly moves along.
        let done = model.library.records.filter { $0.source == .chessCom && $0.isReviewed }.suffix(3)
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(done.reversed()), id: \.id) { record in
                let result = switch record.result {
                case .win: "won"
                case .loss: "lost"
                case .draw: "drew"
                case .unfinished: "played"
                }
                let accuracy = record.accuracy.map { ", \(Int($0.rounded()))% accuracy" } ?? ""
                Label("You \(result) against \(record.opponentName)\(accuracy)", systemImage: "checkmark.circle.fill")
                    .font(.callout)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
            }
        }
        Spacer(minLength: 0)
        Button("Skip for now") { Task { await model.skipStudying() } }
            .buttonStyle(.borderedProminent)
            .tint(Theme.walnut)
            .foregroundStyle(Theme.cream)
    }

    @ViewBuilder
    private func overviewStep(_ findings: [String]) -> some View {
        cardTitle("What I found", "chart.bar.doc.horizontal")
        VStack(alignment: .leading, spacing: 6) {
            ForEach(findings, id: \.self) { line in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: "circle.fill").font(.system(size: 6)).foregroundStyle(Theme.brassDeep)
                    Text(line).font(Theme.serif(.callout)).foregroundStyle(Theme.ink)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        Spacer(minLength: 0)
        Button("Continue") { Task { await model.askGoals() } }
            .buttonStyle(.borderedProminent)
            .tint(Theme.felt)
            .foregroundStyle(Theme.cream)
    }

    @ViewBuilder
    private var goalsStep: some View {
        @Bindable var model = model
        cardTitle("What would you like to work on?", "target")
        if model.settings.chessComUsername.isEmpty {
            cardText("You're starting at beginner level. Pick anything you'd like to get better at.")
        }
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 6), GridItem(.flexible(), spacing: 6)], spacing: 6) {
            ForEach(AppModel.welcomeGoals) { goal in
                let chosen = model.chosenGoals.contains(goal.id)
                Button {
                    if chosen { model.chosenGoals.remove(goal.id) } else { model.chosenGoals.insert(goal.id) }
                } label: {
                    Label(goal.title, systemImage: chosen ? "checkmark.circle.fill" : "circle")
                        .font(.callout)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .buttonStyle(.borderedProminent)
                .tint(chosen ? Theme.felt : Theme.paperShade)
                .foregroundStyle(chosen ? Theme.cream : Theme.ink)
            }
        }
        paperField("Or tell me in your own words", text: $model.goalText)
        Button("Let's start") { Task { await model.finishGoals() } }
            .buttonStyle(.borderedProminent)
            .tint(Theme.walnut)
            .foregroundStyle(Theme.cream)
    }

    private func connect() {
        let name = model.usernameDraft
        Task { await model.welcomeWithChessCom(name) }
    }

    /// One of the coach's lines in a cream card, the latest one full strength.
    private func speechBubble(_ text: String, latest: Bool) -> some View {
        Group {
            if latest {
                // Short lines fit as they are; a long one scrolls along as the voice reads it.
                ViewThatFits(in: .vertical) {
                    bubbleText(text, latest: true)
                    SpokenText(text: text) { model.coach.spokenFraction }
                }
            } else {
                bubbleText(text, latest: false)
                    .lineLimit(1)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
            .paperCard(cornerRadius: 10)
            .overlay(alignment: .topLeading) {
                // A small tail toward the coach's portrait.
                if latest {
                    Rectangle()
                        .fill(Theme.paper)
                        .frame(width: 12, height: 12)
                        .rotationEffect(.degrees(45))
                        .offset(x: -6, y: 18)
                }
            }
            .opacity(latest ? 1 : 0.8)
    }

    /// The coach's words, always in the same type.
    private func bubbleText(_ text: String, latest: Bool) -> some View {
        Text(text)
            .font(Self.bubbleFont)
            .foregroundStyle(Theme.ink.opacity(latest ? 1 : 0.7))
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    static let bubbleFont = Theme.serif(.title3)

    private var avatarMood: CoachAvatarView.Mood {
        if model.coach.conversationOn {
            switch model.coach.conversation.state {
            case .thinking, .checking, .connecting: return .thinking
            case .speaking: return .speaking
            case .listening: return hearing ? .listening : .idle
            case .off: return .idle
            }
        }
        if model.coach.isThinking { return .thinking }
        if model.coach.isSpeaking { return .speaking }
        if model.coach.listener.isListening { return .listening }
        // The coach is also the opponent, so he thinks while his move is being chosen.
        if model.isBusy { return .thinking }
        return .idle
    }

    /// How the coach's face answers the quality of the student's move.
    private static func reaction(to quality: MoveQuality) -> CoachAvatarView.Reaction.Kind? {
        switch quality {
        case .great: .impressed
        case .best: .approving
        case .inaccuracy: .doubtful
        case .mistake: .concerned
        case .blunder: .wince
        case .book, .excellent, .good: nil
        }
    }

    /// Whether the microphone is hearing the student right now.
    private var hearing: Bool {
        (model.coach.conversationOn && model.coach.conversation.hearingStudent) || model.coach.listener.isListening
            || model.coach.liveAsk.isListening
    }

    private var studentWords: String? {
        if model.coach.liveAsk.isListening {
            return model.coach.liveAsk.transcript.isEmpty ? "Listening..." : model.coach.liveAsk.transcript
        }
        if model.coach.listener.isListening {
            return model.coach.listener.transcript.isEmpty ? "Listening..." : model.coach.listener.transcript
        }
        if model.coach.conversationOn, !model.coach.conversation.studentText.isEmpty {
            return model.coach.conversation.studentText
        }
        return nil
    }

    /// Stockfish's rating of the player's last move, and with the developer's tools also of the coach's, with a
    /// switch between them.
    @ViewBuilder private var moveRating: some View {
        let mine = model.reviews.last
        let coach = model.settings.developerTools ? model.coachReviews.last : nil
        let switchable = mine != nil && coach != nil
        Group {
        if let coach, showsCoachMove || mine == nil {
            MoveReviewCard(review: coach, byCoach: true, held: model.isRatingHeld(coach),
                           showsCoach: switchable ? $showsCoachMove : nil, chooser: model.coachMoveChoosers[coach.ply])
        } else if let mine {
            MoveReviewCard(review: mine, showsCoach: switchable ? $showsCoachMove : nil)
        }
        }
        // The card is as tall as its rows, inside the slot that keeps the panel steady.
        .fixedSize(horizontal: false, vertical: true)
    }

    /// What the coach and the game are doing right now.
    @ViewBuilder
    private var statusPill: some View {
        let status: (String, String?)? = if hearing {
            ("Hearing you", "ear")
        } else if model.watching {
            ("Watching", "play.rectangle")
        } else if model.coach.conversationOn {
            (conversationLabel, conversationSymbol)
        } else if model.coach.isThinking {
            ("Thinking", nil)
        } else if model.coach.isSpeaking {
            ("Speaking", "waveform")
        } else if model.isPreviewing {
            ("Showing a move", "arrow.right")
        } else if model.isReplaying {
            ("Replaying", "gobackward")
        } else if model.isBusy {
            ("Opponent thinking", nil)
        } else {
            nil
        }
        if let status {
            BrassTag(highlighted: hearing ? .green : nil) {
            HStack(spacing: 6) {
                if hearing {
                    MicrophoneLevelBars(level: model.coach.conversation.microphoneLevel, active: true)
                        .frame(width: 22, height: 14)
                } else if let symbol = status.1 {
                    Image(systemName: symbol).symbolEffect(.variableColor.iterative, isActive: symbol == "waveform")
                } else {
                    ProgressView().controlSize(.mini)
                }
                Text(status.0)
            }
            }
            .tint(Theme.walnutDeep)
        }
    }

    private func studentBubble(_ text: String) -> some View {
        HStack {
            Spacer(minLength: 60)
            Text(text)
                .font(.callout)
                .lineLimit(2)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.blue.opacity(0.35), in: UnevenRoundedRectangle(topLeadingRadius: 16, bottomLeadingRadius: 16, bottomTrailingRadius: 4, topTrailingRadius: 16))
        }
    }

    private var conversationLabel: String {
        switch model.coach.conversation.state {
        case .off: "Voice off"
        case .connecting: "Connecting"
        case .listening: model.coach.conversation.microphoneOn ? "Listening" : "Mic off"
        case .thinking: "Thinking"
        case .checking: "Checking with Stockfish"
        case .speaking: "Speaking"
        }
    }

    private var conversationSymbol: String? {
        switch model.coach.conversation.state {
        case .thinking, .checking, .connecting: nil
        case .speaking: "waveform"
        case .listening: model.coach.conversation.microphoneOn ? "ear" : "mic.slash"
        case .off: "speaker.slash"
        }
    }

    /// The last move in words and notation, and the score sheet so far.
    @ViewBuilder
    private var moves: some View {
        if let last = model.lastMoveDescription {
            VStack(alignment: .leading, spacing: 4) {
                Text(last)
                    .font(Theme.serif(.callout))
                if let sheet = model.recentMovesText {
                    Text(sheet)
                        .font(.callout.monospaced())
                        .foregroundStyle(Theme.cream.opacity(0.6))
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        }
    }

    /// The lesson's title, what to do, and the buttons that move through it.
    private func lessonCard(_ lesson: Lesson) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(lesson.title, systemImage: "graduationcap")
                    .font(Theme.serif(.headline, weight: .semibold))
                    .foregroundStyle(Theme.ink)
                Spacer()
                if let duration = model.lessonDuration {
                    lessonTime(duration, color: Theme.inkSoft)
                } else if lesson.exampleCount > 1 {
                    Text("\(lesson.exampleIndex + 1) of \(lesson.exampleCount)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(Theme.inkSoft)
                }
                Text(lessonPhaseLabel)
                    .font(.caption.weight(.semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .foregroundStyle(.white)
                    .background(lessonPhaseColor.opacity(0.85), in: .capsule)
            }
            // On a phone the caption already carries the coach's words, so the card keeps to its title and buttons.
            if !isCompactPart {
                Text(model.watching ? model.watchCaption : lesson.intro)
                    .font(Theme.serif(.callout))
                    .foregroundStyle(Theme.inkSoft)
                    .lineLimit(3)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 0)
            }
            lessonButtons(lesson, compact: isCompactPart)
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .paperCard(cornerRadius: 14)
    }

    /// The buttons that move through a lesson. On a phone they are short pills on one line.
    private func lessonButtons(_ lesson: Lesson, compact: Bool) -> some View {
        HStack(spacing: compact ? 6 : 8) {
            if model.watching {
                Button(model.watchPaused ? "Resume" : "Pause", systemImage: model.watchPaused ? "play.fill" : "pause.fill") {
                    model.watchPaused.toggle()
                }
                .labelStyle(.iconOnly)
                Button("Replay position", systemImage: "arrow.counterclockwise") {
                    Task { await model.watchLesson(lesson) }
                }
                .labelStyle(.iconOnly)
                Button("Practice", systemImage: "hand.tap") {
                    Task { await model.startLesson(lesson) }
                }
            } else if model.isExploring {
                // Exploring: both sides move freely; these take moves back or return to the lesson.
                Button("Undo", systemImage: "arrow.uturn.backward") { model.undoExplore() }
                    .disabled(!model.canUndoExplore)
                Button("Reset", systemImage: "arrow.counterclockwise") { model.resetExplore() }
                    .labelStyle(.iconOnly)
                Button("Done", systemImage: "checkmark") { model.finishExploring() }
            } else {
                if lesson.category == "daily", !lesson.examples.isEmpty {
                    Button("Watch", systemImage: "play.rectangle") {
                        Task { await model.watchLesson(lesson) }
                    }
                    .labelStyle(.iconOnly)
                    .disabled(model.isBusy || model.isPreviewing || model.isReplaying)
                }
                switch model.lessonPhase {
                case .solving:
                    Button(compact ? "Answer" : "Show answer", systemImage: "eye") { Task { await model.revealLessonAnswer() } }
                case .solved, .revealed:
                    Button(compact ? "Next" : model.lessonHasNextPosition ? "Next example" : "Next lesson", systemImage: "forward") { Task { await model.nextLesson() } }
                    Button("Explore", systemImage: "magnifyingglass") { Task { await model.startExploring() } }
                        .disabled(!model.canExplore)
                        .accessibilityHint("Move both sides from this position to see what would happen")
                    Button("Play on", systemImage: "play") { Task { await model.playOnFromLesson() } }
                        .iconOnly(compact)
                case .following, .none:
                    EmptyView()
            }
            Button(compact ? "End" : "End lesson", systemImage: "xmark") { Task { await model.endLesson() } }
            }
        }
        .font(compact ? .subheadline.weight(.semibold) : nil)
        .lineLimit(compact ? 1 : nil)
        .controlSize(compact ? .small : .regular)
        .buttonBorderShape(compact ? .capsule : .automatic)
        .buttonStyle(.borderedProminent)
        .tint(Theme.walnut)
        .foregroundStyle(Theme.cream)
        .disabled(model.isBusy && model.lessonPhase == .solving)
    }

    /// One line under the coach's words on a phone: the lesson, how far through it is, and its buttons, so nothing
    /// has to sit over the board.
    private func lessonStrip(_ lesson: Lesson) -> some View {
        HStack(spacing: 8) {
            Label(lesson.title, systemImage: "graduationcap")
                .font(Theme.serif(.footnote, weight: .semibold))
                .foregroundStyle(Theme.brass)
                .lineLimit(1)
                .truncationMode(.tail)
                .layoutPriority(-1)
            if let duration = model.lessonDuration {
                lessonTime(duration, color: Theme.cream.opacity(0.85))
            } else if lesson.exampleCount > 1 {
                Text("\(lesson.exampleIndex + 1) of \(lesson.exampleCount)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(Theme.cream.opacity(0.7))
            }
            Text(lessonPhaseLabel)
                .font(.caption2.weight(.semibold))
                .padding(.horizontal, 7)
                .padding(.vertical, 2)
                .foregroundStyle(.white)
                .background(lessonPhaseColor.opacity(0.85), in: .capsule)
                .fixedSize()
            Spacer(minLength: 4)
            lessonButtons(lesson, compact: true)
                .fixedSize()
        }
    }

    /// How long the finished lesson took, as minutes and seconds.
    private func lessonTime(_ duration: TimeInterval, color: Color) -> some View {
        let seconds = Int(duration.rounded())
        return Label("Done in \(seconds / 60):\(String(format: "%02d", seconds % 60))", systemImage: "stopwatch")
            .font(.caption.monospacedDigit().weight(.semibold))
            .foregroundStyle(color)
            .fixedSize()
            .accessibilityLabel("Lesson done in \(seconds / 60) minutes and \(seconds % 60) seconds")
    }

    private var lessonPhaseLabel: String {
        if model.watching { return model.watchPaused ? "Paused" : model.watchLabel }
        return switch model.lessonPhase {
        case .following: "Your game"
        case .solving: "Your turn"
        case .solved: model.isExploring ? "Exploring" : "Solved"
        case .revealed: model.isExploring ? "Exploring" : "Answer shown"
        case .none: "Practice game"
        }
    }

    private var lessonPhaseColor: Color {
        switch model.lessonPhase {
        case .solved: Theme.felt
        case .revealed: Theme.brassDeep
        default: Theme.walnutLight
        }
    }

    // MARK: Phone parts

    /// The portrait with the latest line beside it, small enough to sit over the board like a subtitle.
    private var compactCaption: some View {
        HStack(alignment: .center, spacing: 12) {
            CoachAvatarView(mood: avatarMood, reaction: reaction)
                .frame(width: 50, height: 60)
                .clipShape(.rect(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(hearing ? .green : Theme.brass, lineWidth: hearing ? 2.5 : 1.5))
                .shadow(color: hearing ? .green.opacity(0.9) : .clear, radius: 8)
                .onChange(of: model.reviews.last?.ply) {
                    guard let review = model.reviews.last, let kind = Self.reaction(to: review.quality) else { return }
                    reaction = CoachAvatarView.Reaction(kind: kind, start: .now)
                }
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("Coach")
                        .font(Theme.serif(.subheadline, weight: .bold))
                        .foregroundStyle(Theme.brass)
                    Text(headerCaption)
                        .font(Theme.serif(.caption2).italic())
                        .foregroundStyle(Theme.cream.opacity(0.7))
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    statusPill
                        .scaleEffect(0.85, anchor: .trailing)
                }
                if let heard = studentWords {
                    studentBubble(heard)
                } else {
                    let latest = model.watching ? model.watchCaption : model.coach.lines.last(where: { $0.source != "You" })?.text ?? (model.boardShown ? "Pick up one of your pieces to begin." : "One moment, I'm getting the board ready.")
                    ViewThatFits(in: .vertical) {
                        Text(latest)
                            .font(Self.compactBubbleFont)
                            .foregroundStyle(Theme.ink)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                        SpokenText(text: latest, font: Self.compactBubbleFont) { model.coach.spokenFraction }
                    }
                    .frame(maxHeight: 76)
                    .fixedSize(horizontal: false, vertical: true)
                    .paperCard(cornerRadius: 10)
                }
                // During a lesson its controls ride along under the coach's words.
                if model.welcomeStep == nil, let lesson = model.activeLesson {
                    lessonStrip(lesson)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .foregroundStyle(Theme.cream)
        .woodPanel(cornerRadius: 18)
    }

    static let compactBubbleFont = Theme.serif(.callout)

    /// The welcome, lesson or rating card on its own, as tall as its content.
    @ViewBuilder
    private var compactContext: some View {
        Group {
            // Lessons show in the caption on a phone, so this part is the welcome or the move rating.
            if let step = model.welcomeStep {
                welcomeCard(step)
            } else if showsMoveRating {
                moveRating
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The buttons as a row along the bottom of a tall screen or a column down the side of a wide one.
    private func compactControls(vertical: Bool) -> some View {
        let layout = vertical ? AnyLayout(VStackLayout(spacing: 6)) : AnyLayout(HStackLayout(spacing: 6))
        return layout {
            controlButtons
        }
        .frame(width: vertical ? 64 : nil)
        .padding(6)
        .woodPanel(cornerRadius: 20)
    }

    /// One row of compact buttons, icon above a short label.
    private var controls: some View {
        HStack(spacing: 6) {
            controlButtons
        }
    }

    @ViewBuilder
    private var controlButtons: some View {
        controlButton("Hint", "lightbulb", disabled: !model.canPlayerMove) { await model.requestHint() }
        // Questions are asked by talking to the live voice; without it there's nothing to ask.
        if model.coach.conversationOn {
            microphoneButton
        } else if model.settings.coachMode == .claude || KeychainStore.hasGeminiKey {
            // With Claude as the coach, or a Gemini key to answer, tap to ask and tap Stop to finish early.
            controlButton(model.isAskingCoach ? "Stop" : "Ask", model.isAskingCoach ? "stop.circle" : "mic") {
                if model.isAskingCoach { await model.finishQuestion() } else { await model.startQuestion() }
            }
        }
        // After Play on, a way back into the lesson.
        if model.pausedLesson != nil, model.activeLesson == nil {
            controlButton(model.lessonHasNextPosition ? "Next" : "Next lesson", "forward") { await model.resumeLesson() }
        }
        // While exploring, Undo takes back an explored move; otherwise it takes back the last move of the game.
        controlButton("Undo", "arrow.uturn.backward", disabled: model.isExploring ? !model.canUndoExplore : !model.canTakeBack) {
            if model.isExploring { model.undoExplore() } else { await model.takeBack() }
        }
        // A game under way asks once more before it is abandoned.
        controlButton(confirmingNew ? "Sure?" : "New", "arrow.counterclockwise", tint: confirmingNew ? .orange : nil,
                      disabled: model.isReplaying || model.welcomeStep != nil) {
            if model.gameInProgress, !confirmingNew {
                confirmingNew = true
                try? await Task.sleep(for: .seconds(4))
                confirmingNew = false
                return
            }
            confirmingNew = false
            await model.startNewGame()
        }
        // Saving a report is for the developer's own testing.
        if model.settings.developerTools { reportButton }
        moreMenu
    }

    /// The less frequent actions and the coach settings that are worth changing mid-game.
    private var moreMenu: some View {
        @Bindable var settings = model.settings
        return Menu {
            Button("Replay the last move", systemImage: "gobackward") { Task { await model.replayLastMove() } }
                .disabled(!model.canReplay)
            Button(model.currentPositionSaved ? "Position saved" : "Save this position",
                   systemImage: model.currentPositionSaved ? "bookmark.fill" : "bookmark") { model.saveCurrentPosition() }
                .disabled(model.currentPositionSaved)
            if model.canResign {
                Button("Resign this game", systemImage: "flag.fill", role: .destructive) { Task { await model.resign() } }
            }
            Picker("Coach", systemImage: "person.wave.2", selection: model.coachModeBinding) {
                ForEach(CoachMode.allCases.filter { $0 != .claude || ClaudeClient.isConfigured || settings.coachMode == .claude }) {
                    Text($0.title).tag($0)
                }
            }
            .pickerStyle(.menu)
            Picker("How often the coach speaks", systemImage: "text.bubble", selection: $settings.verbosity) {
                Text("Only serious mistakes").tag(Verbosity.quiet)
                Text("Important moments").tag(Verbosity.normal)
                Text("More often").tag(Verbosity.chatty)
            }
            .pickerStyle(.menu)
            // Brings back the main window with lessons, review and settings if it was closed.
            Button("Today, lessons and settings", systemImage: "square.grid.2x2") {
                #if os(visionOS)
                openWindow(id: AppModel.mainWindowID)
                #else
                model.menuRequested += 1
                #endif
            }
            Divider()
        } label: {
            WoodKey {
                VStack(spacing: 4) {
                    Image(systemName: "ellipsis.circle").font(.title3)
                    Text("Menu").font(Theme.serif(.caption)).lineLimit(1)
                }
            }
        }
        .buttonStyle(.plain)
    }

    /// Turns the live microphone on and off, with a meter that moves when it picks up sound.
    private var microphoneButton: some View {
        let on = model.coach.conversation.microphoneOn
        return Button {
            model.coach.conversation.setMicrophone(!on)
        } label: {
            VStack(spacing: 4) {
                if on {
                    MicrophoneLevelBars(level: model.coach.conversation.microphoneLevel, active: model.coach.conversation.hearingStudent)
                        .frame(width: 26, height: 18)
                } else {
                    Image(systemName: "mic.slash").font(.title3)
                }
                Text(on ? "Mic on" : "Mic off").font(.caption2).lineLimit(1).minimumScaleFactor(0.7)
            }
        }
        .buttonStyle(WoodKeyStyle(tint: on ? .green : nil))
        .accessibilityLabel(on ? "Microphone on" : "Microphone off")
    }

    private func controlButton(_ title: String, _ symbol: String, tint: Color? = nil, disabled: Bool = false,
                               action: @escaping @MainActor () async -> Void) -> some View {
        Button {
            Task { await action() }
        } label: {
            VStack(spacing: 4) {
                Image(systemName: symbol).font(.title3)
                Text(title).font(Theme.serif(.caption)).lineLimit(1).minimumScaleFactor(0.55)
            }
        }
        .buttonStyle(WoodKeyStyle(tint: tint))
        .disabled(disabled)
    }

    /// Tap to flag what just happened; hold to say what was wrong.
    private var reportButton: some View {
        WoodKey(pressed: reportPressed, tint: model.isRecordingReport ? .orange : nil) {
            VStack(spacing: 4) {
                Image(systemName: "flag").font(.title3)
                Text(model.isRecordingReport ? "Listening" : "Report").font(Theme.serif(.caption)).lineLimit(1)
            }
        }
            .onLongPressGesture(minimumDuration: 0.05, maximumDistance: 80) {
            } onPressingChanged: { pressing in
                reportPressed = pressing
                if pressing {
                    Task {
                        try? await Task.sleep(for: .milliseconds(400))
                        if reportPressed { await model.startReportNote() }
                    }
                } else {
                    Task {
                        if model.isRecordingReport {
                            await model.finishReportNote()
                        } else {
                            await model.report()
                        }
                    }
                }
            }
            .accessibilityLabel("Report a problem")
            .accessibilityHint("Tap to save this moment, or hold and describe the problem")
    }
}

/// Four bars that rise with the microphone level, bright green while speech is being heard.
struct MicrophoneLevelBars: View {
    let level: Float
    let active: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                let weights: [Float] = [0.55, 1.0, 0.8, 0.45]
                let height = max(0.18, min(1, level * weights[index] * 1.6))
                Capsule()
                    .fill(active ? Color.green : Color.white.opacity(0.7))
                    .frame(width: 3)
                    .frame(maxHeight: .infinity)
                    .scaleEffect(x: 1, y: CGFloat(height), anchor: .center)
            }
        }
        .animation(.easeOut(duration: 0.08), value: level)
        .accessibilityHidden(true)
    }
}

/// A long line of the coach's in a scroll view that follows the voice: it starts at the top and moves down as the
/// words are read, so the part being spoken stays in view.
private struct SpokenText: View {
    let text: String
    var font: Font = CoachPanelView.bubbleFont
    /// How far through the line the voice is, from 0 to 1, or nil when it isn't being read.
    let progress: () -> Double?
    @State private var position = ScrollPosition(edge: .top)
    @State private var overflow: CGFloat = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
            ScrollView {
                Text(text)
                    .font(font)
                    .foregroundStyle(Theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .scrollPosition($position)
            .scrollIndicators(.hidden)
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                max(0, geometry.contentSize.height - geometry.containerSize.height)
            } action: { _, newValue in
                overflow = newValue
            }
            .onChange(of: timeline.date) {
                guard overflow > 0, let fraction = progress() else { return }
                // The first lines are already in view, so scrolling starts a little way in and ends just before the
                // last words.
                let y = overflow * min(1, max(0, (fraction - 0.2) / 0.7))
                withAnimation(.linear(duration: 0.2)) { position.scrollTo(y: y) }
            }
            .onChange(of: text) { position.scrollTo(edge: .top) }
        }
    }
}

private extension View {
    /// Shows only the button's icon when `on`, where a row has no room for its title.
    @ViewBuilder func iconOnly(_ on: Bool) -> some View {
        if on { labelStyle(.iconOnly) } else { self }
    }
}
