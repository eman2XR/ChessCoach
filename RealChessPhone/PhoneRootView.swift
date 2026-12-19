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
    /// The view button's two keys, Save and Recenter, are showing.
    @State private var viewMenuOpen = false
    /// Briefly true after a save, so the button confirms it.
    @State private var savedFlash = false
    /// The saved positions are open over the board.
    @State private var showsSavedPositions = false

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
                // While a lesson is got ready, the board dims behind a loading card.
                // At launch, until the start-up activity is chosen, and while a lesson is got ready, the board dims
                // behind a loading card.
                if let loading = model.lessonLoading {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                    LessonLoadingCard(loading: loading)
                        .padding(24)
                        .transition(.opacity.combined(with: .scale(scale: 0.96)))
                } else if !model.boardShown {
                    Color.black.opacity(0.35)
                        .ignoresSafeArea()
                    LessonLoadingCard(loading: AppModel.LessonLoading(title: "Setting up the board and your next activity"),
                                      heading: "Getting things ready")
                        .padding(24)
                        .transition(.opacity)
                }
            }
        }
        .background { StudyWood().ignoresSafeArea() }
        .animation(.easeInOut(duration: 0.25), value: model.lessonLoading == nil)
        .animation(.easeInOut(duration: 0.25), value: model.boardShown)
        .onChange(of: model.menuRequested) { showsMenu = true }
        // Each new move starts with its rating folded.
        .onChange(of: model.reviews.last?.ply) { ratingOpen = false }
        .sheet(isPresented: $showsSavedPositions) {
            // Practicing a position closes the list and goes straight to the board behind it.
            NavigationStack {
                SavedPositionsPage(openBoard: { showsSavedPositions = false })
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done") { showsSavedPositions = false }
                        }
                    }
            }
            .background { StudyWood().ignoresSafeArea() }
            .environment(model)
            .presentationDragIndicator(.visible)
        }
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
                viewButton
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
                viewButton
            }
            CoachPanelView(part: .controls(vertical: false))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
    }

    /// The view button: it opens into two keys, one that puts the camera back at its starting view and one that
    /// saves the position to My positions in Learn.
    private var viewButton: some View {
        VStack(spacing: 8) {
            if viewMenuOpen {
                Button {
                    close(flashSaved: false)
                    showsSavedPositions = true
                } label: {
                    optionLabel(savedCount == 0 ? "Positions" : "Positions \(savedCount)", symbol: "books.vertical")
                }
                .buttonStyle(WoodKeyStyle())
                .fixedSize()
                .accessibilityLabel("My positions, \(savedCount) saved")
                Button {
                    model.saveCurrentPosition()
                    close(flashSaved: true)
                } label: {
                    optionLabel(model.currentPositionSaved ? "Saved" : "Save",
                                symbol: model.currentPositionSaved ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(WoodKeyStyle())
                .fixedSize()
                .disabled(model.currentPositionSaved)
                .accessibilityLabel(model.currentPositionSaved ? "Position saved" : "Save position")
                Button {
                    cameraReset += 1
                    close(flashSaved: false)
                } label: {
                    optionLabel("Recenter", symbol: "camera.metering.center.weighted")
                }
                .buttonStyle(WoodKeyStyle())
                .fixedSize()
                .disabled(!cameraMoved)
            }
            Button {
                withAnimation(.snappy) { viewMenuOpen.toggle() }
            } label: {
                Image(systemName: viewMenuOpen ? "xmark" : (savedFlash ? "bookmark.fill" : "camera.viewfinder"))
                    .font(.title3)
                    .contentTransition(.symbolEffect(.replace))
                    .foregroundStyle(Theme.cream)
                    .frame(width: 52, height: 52)
                    .woodPanel(cornerRadius: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(viewMenuOpen ? "Close" : "View and save")
        }
        .transition(.opacity)
    }

    private var savedCount: Int { model.savedPositions.positions.count }

    private func optionLabel(_ title: String, symbol: String) -> some View {
        VStack(spacing: 4) {
            Image(systemName: symbol).font(.title3)
            Text(title).font(Theme.serif(.caption)).lineLimit(1)
        }
        .frame(width: 68)
    }

    /// Folds the keys away; after a save the button shows a filled bookmark for a moment.
    private func close(flashSaved: Bool) {
        withAnimation(.snappy) { viewMenuOpen = false }
        guard flashSaved else { return }
        savedFlash = true
        Task {
            try? await Task.sleep(for: .seconds(2))
            savedFlash = false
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
