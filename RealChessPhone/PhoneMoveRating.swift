import CoachCore
import SwiftUI

/// The last move's rating on a phone: a small cream card in the caption's style with the move, its grade and
/// Stockfish's top choices. Tapping the header folds it back into its chip; tapping a row shows that move on the board.
struct PhoneMoveRating: View {
    @Environment(AppModel.self) private var model
    let review: MoveReview
    let fold: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: fold) {
                HStack(spacing: 8) {
                    Text("You played \(review.san)")
                        .font(Theme.serif(.callout, weight: .semibold))
                    Label(review.quality.title, systemImage: review.quality.symbol)
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(review.quality.color.opacity(0.3), in: .capsule)
                        .overlay(Capsule().strokeBorder(review.quality.color.opacity(0.9), lineWidth: 1))
                    Spacer(minLength: 6)
                    Image(systemName: "chevron.down")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Theme.inkSoft)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Folds the card")

            Text("Stockfish's top moves · tap one to see it")
                .font(.caption2)
                .foregroundStyle(Theme.inkSoft)
            VStack(spacing: 4) {
                ForEach(Array(review.options.prefix(3).enumerated()), id: \.offset) { index, option in
                    row(rank: "\(index + 1)", san: option.san, uci: option.uci, score: option.score,
                        played: option.isPlayed)
                }
                if !review.options.prefix(3).contains(where: \.isPlayed), let score = review.playedScore {
                    row(rank: "You", san: review.san, uci: review.uci, score: score, played: true)
                }
            }
        }
        .padding(12)
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: 320, alignment: .leading)
        .paperCard(cornerRadius: 16)
    }

    private func row(rank: String, san: String, uci: String, score: EngineScore, played: Bool) -> some View {
        Button {
            Task { await model.showBetterMove(uci, from: review.fen) }
        } label: {
            HStack(spacing: 10) {
                Text(rank)
                    .font(.caption.weight(.bold))
                    .frame(width: 34, height: 22)
                    .foregroundStyle(played ? .white : Theme.ink)
                    .background(played ? AnyShapeStyle(review.quality.color.opacity(0.9)) : AnyShapeStyle(Theme.brass.opacity(0.25)),
                                in: .capsule)
                Text(san)
                    .font(.callout.monospaced().weight(.semibold))
                Spacer(minLength: 6)
                Text(score.studentDescription)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(Theme.inkSoft)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(played ? review.quality.color.opacity(0.12) : .clear, in: .rect(cornerRadius: 9))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}
