import CoachCore
import SwiftUI

extension MoveQuality {
    /// Green for the best moves through red for blunders.
    var color: Color {
        switch self {
        case .book: .teal
        case .best, .great: .green
        case .excellent: .mint
        case .good: .gray
        case .inaccuracy: .yellow
        case .mistake: .orange
        case .blunder: .red
        }
    }

    var symbol: String {
        switch self {
        case .book: "book.closed.fill"
        case .best, .great: "star.fill"
        case .excellent, .good: "checkmark.circle.fill"
        case .inaccuracy: "exclamationmark.circle.fill"
        case .mistake: "questionmark.circle.fill"
        case .blunder: "xmark.octagon.fill"
        }
    }
}

/// The quality of a move in a colored capsule.
struct QualityBadge: View {
    let quality: MoveQuality

    var body: some View {
        Label(quality.title, systemImage: quality.symbol)
            .font(.callout.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(quality.color.opacity(0.3), in: .capsule)
            .overlay(Capsule().strokeBorder(quality.color.opacity(0.9), lineWidth: 1))
    }
}

/// A move next to Stockfish's top choices in the same position, for the player's move or the coach's. Scores are
/// always from the player's side. Tapping a row shows that move on the board.
struct MoveReviewCard: View {
    @Environment(AppModel.self) private var model
    let review: MoveReview
    var byCoach = false
    /// The rating is hidden until the player replies.
    var held = false
    /// Switches between the player's last move and the coach's, when both exist.
    var showsCoach: Binding<Bool>?
    /// Who chose the coach's move: Claude or Stockfish.
    var chooser: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                if !held { QualityBadge(quality: review.quality) }
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(byCoach ? "Coach" : "You") played \(review.san)")
                        .font(.callout.weight(.semibold))
                    Text(held ? "Rated after your reply" : review.rankDescription)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if let chooser {
                        Text(chooser)
                            .font(.caption2)
                            .foregroundStyle(.tertiary)
                    }
                }
                Spacer()
                if let showsCoach {
                    Picker("Move", selection: showsCoach) {
                        Text("You").tag(false)
                        Text("Coach").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .frame(width: 150)
                } else {
                    Text("Tap a move to see it")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
            }
            VStack(spacing: 2) {
                if !held {
                    ForEach(Array(review.options.enumerated()), id: \.offset) { index, option in
                        row(rank: "\(index + 1)", san: option.san, uci: option.uci, score: playerSide(option.score),
                            highlight: option.isPlayed ? review.quality.color : nil)
                    }
                    if review.rank == nil, let score = review.playedScore {
                        row(rank: byCoach ? "Coach" : "You", san: review.san, uci: review.uci, score: playerSide(score),
                            highlight: review.quality.color)
                    }
                }
                Spacer(minLength: 0)
            }
        }
        .padding(10)
        .background(.black.opacity(0.12), in: .rect(cornerRadius: 14))
    }

    /// Scores come from the side that moved; the coach's are turned around so they read from the player's side.
    private func playerSide(_ score: EngineScore) -> EngineScore {
        byCoach ? score.negated : score
    }

    private func row(rank: String, san: String, uci: String, score: EngineScore, highlight: Color?) -> some View {
        Button {
            Task { await model.showBetterMove(uci, from: review.fen) }
        } label: {
            HStack(spacing: 10) {
                Text(rank)
                    .font(.caption.weight(.bold))
                    .frame(width: 34, height: 22)
                    .background((highlight ?? .white).opacity(highlight == nil ? 0.12 : 0.35), in: .capsule)
                Text(san)
                    .font(.callout.monospaced().weight(.semibold))
                    .frame(width: 64, alignment: .leading)
                Text(SpokenNotation.speak(san: san))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer(minLength: 6)
                WinningChanceBar(chance: WinProbability.forSideToMove(score))
                    .frame(width: 54, height: 6)
                Text(score.studentDescription)
                    .font(.callout.monospacedDigit())
                    .lineLimit(1)
                    .frame(width: 70, alignment: .trailing)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background {
                if let highlight {
                    RoundedRectangle(cornerRadius: 9).strokeBorder(highlight, lineWidth: 1.5)
                }
            }
            .contentShape(.rect(cornerRadius: 9))
        }
        .buttonStyle(.plain)
        .hoverEffect()
        .disabled(!model.canShowMoves)
        .accessibilityLabel("\(SpokenNotation.speak(san: san)), \(score.studentDescription)")
        .accessibilityHint("Shows the move on the board")
    }
}

/// A small bar filled in proportion to the player's winning chances.
struct WinningChanceBar: View {
    let chance: Double

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.black.opacity(0.45))
                Capsule().fill(.white.opacity(0.9))
                    .frame(width: proxy.size.width * min(1, max(0.04, chance / 100)))
            }
        }
        .accessibilityHidden(true)
    }
}
