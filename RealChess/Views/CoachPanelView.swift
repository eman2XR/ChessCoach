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

    /// The panel keeps one size: every part has a fixed slot, and long replies shrink to fit their bubble.
    static let panelSize = CGSize(width: 540, height: 660)

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            coachRow
                .frame(height: 190, alignment: .top)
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
                } else if model.settings.rateMoves, model.reviews.last != nil || model.coachReviews.last != nil {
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
                    Text(([model.settings.coachMode.title] + [model.currentOpening?.name].compactMap { $0 }).joined(separator: " · "))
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
                speechBubble(recent.last?.text ?? "Pick up one of your pieces to begin.", latest: true)
            }
        }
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
    }

    private var studentWords: String? {
        if model.coach.listener.isListening {
            return model.coach.listener.transcript.isEmpty ? "Listening..." : model.coach.listener.transcript
        }
        if model.coach.conversationOn, !model.coach.conversation.studentText.isEmpty {
            return model.coach.conversation.studentText
        }
        return nil
    }

    /// Stockfish's rating of the player's last move, or of the coach's, with a switch between them.
    @ViewBuilder private var moveRating: some View {
        let mine = model.reviews.last
        let coach = model.coachReviews.last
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
                if lesson.exampleCount > 1 {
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
            Text(lesson.intro)
                .font(Theme.serif(.callout))
                .foregroundStyle(Theme.inkSoft)
                .lineLimit(3)
                .minimumScaleFactor(0.8)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                switch model.lessonPhase {
                case .solving:
                    Button("Show answer", systemImage: "eye") { Task { await model.revealLessonAnswer() } }
                case .solved, .revealed:
                    Button(lesson.hasNextExample ? "Next example" : "Next lesson", systemImage: "forward") { Task { await model.nextLesson() } }
                    Button("Play on", systemImage: "play") { Task { await model.playOnFromLesson() } }
                case .following, .none:
                    EmptyView()
                }
                Button("End lesson", systemImage: "xmark") { Task { await model.endLesson() } }
            }
            .buttonStyle(.borderedProminent)
            .tint(Theme.walnut)
            .foregroundStyle(Theme.cream)
            .disabled(model.isBusy && model.lessonPhase == .solving)
        }
        .padding(14)
        .frame(maxHeight: .infinity, alignment: .top)
        .paperCard(cornerRadius: 14)
    }

    private var lessonPhaseLabel: String {
        switch model.lessonPhase {
        case .following: "Your game"
        case .solving: "Your turn"
        case .solved: "Solved"
        case .revealed: "Answer shown"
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

    /// One row of compact buttons, icon above a short label.
    private var controls: some View {
        HStack(spacing: 6) {
            controlButton("Hint", "lightbulb", disabled: !model.canPlayerMove) { await model.requestHint() }
            // Questions are asked by talking to the live voice; without it there's nothing to ask.
            if model.coach.conversationOn {
                microphoneButton
            } else if model.settings.coachMode == .claude {
                // With Claude as the coach, tap to ask, tap again to send.
                controlButton(model.isAskingCoach ? "Send" : "Ask", model.isAskingCoach ? "stop.circle" : "mic") {
                    if model.isAskingCoach { await model.finishQuestion() } else { await model.startQuestion() }
                }
            }
            // After Play on, a way back into the lesson.
            if let paused = model.pausedLesson, model.activeLesson == nil {
                controlButton(paused.hasNextExample ? "Next" : "Next lesson", "forward") { await model.resumeLesson() }
            }
            controlButton("Undo", "arrow.uturn.backward", disabled: !model.canTakeBack) { await model.takeBack() }
            controlButton("New", "arrow.counterclockwise", disabled: model.isReplaying) { await model.startNewGame() }
            reportButton
            moreMenu
        }
    }

    /// The less frequent actions and the coach settings that are worth changing mid-game.
    private var moreMenu: some View {
        @Bindable var settings = model.settings
        return Menu {
            Button("Replay the last move", systemImage: "gobackward") { Task { await model.replayLastMove() } }
                .disabled(!model.canReplay)
            Picker("Coach", systemImage: "person.wave.2", selection: model.coachModeBinding) {
                ForEach(CoachMode.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.menu)
            Picker("How often the coach speaks", systemImage: "text.bubble", selection: $settings.verbosity) {
                Text("Only serious mistakes").tag(Verbosity.quiet)
                Text("Important moments").tag(Verbosity.normal)
                Text("More often").tag(Verbosity.chatty)
            }
            .pickerStyle(.menu)
            // Brings back the main window with lessons, review and settings if it was closed.
            Button("Lessons, review and settings", systemImage: "square.grid.2x2") { openWindow(id: AppModel.mainWindowID) }
        } label: {
            WoodKey {
                VStack(spacing: 4) {
                    Image(systemName: "ellipsis.circle").font(.title3)
                    Text("More").font(Theme.serif(.caption)).lineLimit(1)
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
    /// How far through the line the voice is, from 0 to 1, or nil when it isn't being read.
    let progress: () -> Double?
    @State private var position = ScrollPosition(edge: .top)
    @State private var overflow: CGFloat = 0

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.2)) { timeline in
            ScrollView {
                Text(text)
                    .font(CoachPanelView.bubbleFont)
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
