import SwiftUI
import CoachCore

/// The phone layout, built around the board: the board fills the screen and the coach sits over it in small pieces.
/// The coach's portrait and latest line run across the top like a subtitle, the buttons stand in a column on the
/// right of a wide screen or a row along the bottom of a tall one. A lesson's controls ride along in the caption, and
/// the welcome or the last move's rating shows in the corner, the rating as a one-line chip.
struct PhoneRootView: View {
    @Environment(AppModel.self) private var model
    @State private var showsMenu = false
    /// The move rating starts folded to a chip.
    @State private var ratingOpen = false
    @State private var cameraMoved = false
    @State private var cameraReset = 0

    /// Room kept clear of the board for the caption across the top.
    private static let captionRoom: CGFloat = 132
    /// The button column on a wide screen, with its margin.
    private static let railWidth: CGFloat = 84

    var body: some View {
        GeometryReader { proxy in
            let wide = proxy.size.width > proxy.size.height
            let safe = proxy.safeAreaInsets
            // The sides of a wide screen are used edge to edge: the status bar only takes its top corner, which the
            // overlays leave clear, so the board and the buttons are centered on the whole screen.
            let insets = wide
                ? EdgeInsets(top: safe.top + Self.captionRoom, leading: Self.railWidth, bottom: safe.bottom, trailing: Self.railWidth)
                : EdgeInsets(top: safe.top + Self.captionRoom, leading: safe.leading, bottom: safe.bottom + 92, trailing: safe.trailing)
            ZStack {
                PhoneBoardView(insets: insets, isMoved: $cameraMoved, resetRequest: cameraReset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea()
                if wide {
                    wideOverlay(width: proxy.size.width + safe.leading + safe.trailing - 2 * Self.railWidth)
                        .ignoresSafeArea(edges: .horizontal)
                } else {
                    tallOverlay
                }
            }
        }
        .background { StudyWood().ignoresSafeArea() }
        .onChange(of: model.menuRequested) { showsMenu = true }
        // Each new move starts with its rating folded.
        .onChange(of: model.reviews.last?.ply) { ratingOpen = false }
        .sheet(isPresented: $showsMenu) {
            MainWindowView()
                .environment(model)
                .presentationDragIndicator(.visible)
        }
        .task {
            await model.boardDidAppear()
        }
    }

    /// On a wide screen the caption is centered over the board, the buttons and the camera reset stand in a column
    /// on the right, and the welcome or rating sits in the bottom-left corner.
    private func wideOverlay(width: CGFloat) -> some View {
        HStack(spacing: 0) {
            // A margin as wide as the button column, so the caption lines up with the board's center.
            Color.clear.frame(width: Self.railWidth)
            ZStack {
                CoachPanelView(part: .caption)
                    .frame(maxWidth: min(600, width - 48))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, 12)
                contextCard
                    .frame(maxWidth: 340)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(.leading, 14 - Self.railWidth)
                    .padding(.bottom, 14)
            }
            VStack(spacing: 10) {
                CoachPanelView(part: .controls(vertical: true))
                resetButton
            }
            .frame(width: Self.railWidth - 8)
            .padding(.trailing, 8)
        }
    }

    private var tallOverlay: some View {
        VStack(spacing: 8) {
            CoachPanelView(part: .caption)
            Spacer(minLength: 0)
            HStack(alignment: .bottom) {
                contextCard
                Spacer(minLength: 0)
                resetButton
            }
            CoachPanelView(part: .controls(vertical: false))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// Puts the camera back at its starting view; shown only once it has moved.
    @ViewBuilder
    private var resetButton: some View {
        if cameraMoved {
            Button("Reset view", systemImage: "camera.metering.center.weighted") { cameraReset += 1 }
                .labelStyle(.iconOnly)
                .font(.title3)
                .foregroundStyle(Theme.cream)
                .frame(width: 52, height: 52)
                .woodPanel(cornerRadius: 26)
                .transition(.opacity)
        }
    }

    /// Which card the corner shows, matching the order the coach's panel uses.
    private enum CardKind {
        case welcome
        case rating(MoveReview)
    }

    private var cardKind: CardKind? {
        if model.welcomeStep != nil { return .welcome }
        if model.settings.rateMoves, let review = model.reviews.last { return .rating(review) }
        return nil
    }

    /// The welcome or the rating card. The rating starts as a chip with the move and its grade, so the board stays
    /// clear; the welcome stays open, since the player has to answer it.
    @ViewBuilder
    private var contextCard: some View {
        switch cardKind {
        case .welcome:
            CoachPanelView(part: .context)
        case .rating(let review):
            if ratingOpen {
                PhoneMoveRating(review: review) { withAnimation(.snappy) { ratingOpen = false } }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            } else {
                chip { ratingOpen = true } label: {
                    HStack(spacing: 8) {
                        Text(review.san)
                            .font(Theme.serif(.callout, weight: .semibold))
                        Label(review.quality.title, systemImage: review.quality.symbol)
                            .font(.footnote.weight(.semibold))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(review.quality.color.opacity(0.3), in: .capsule)
                            .overlay(Capsule().strokeBorder(review.quality.color.opacity(0.9), lineWidth: 1))
                    }
                }
            }
        case nil:
            EmptyView()
        }
    }

    /// A folded card: one line on cream paper that opens the card when tapped.
    private func chip(open: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button {
            withAnimation(.snappy) { open() }
        } label: {
            HStack(spacing: 8) {
                label()
                Image(systemName: "chevron.up")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(Theme.inkSoft)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .foregroundStyle(Theme.ink)
            .paperCard(cornerRadius: 18)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
