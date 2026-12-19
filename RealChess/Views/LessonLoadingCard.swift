import SwiftUI

/// Shown while a lesson is being got ready: its title, a spinner, and for a game review how many of its moments
/// have been checked with the engine, so a wait of a few seconds reads as work rather than a stuck screen.
struct LessonLoadingCard: View {
    let loading: AppModel.LessonLoading
    var heading = "Getting your lesson ready"

    var body: some View {
        VStack(spacing: 14) {
            ProgressView()
                .controlSize(.large)
                .tint(Theme.walnut)
            Text(heading)
                .font(Theme.serif(.headline, weight: .semibold))
                .foregroundStyle(Theme.ink)
            Text(loading.title)
                .font(Theme.serif(.title3))
                .foregroundStyle(Theme.ink)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if loading.total > 1 {
                VStack(spacing: 6) {
                    ProgressView(value: Double(loading.checked), total: Double(loading.total))
                        .tint(Theme.walnut)
                    Text("Checking moment \(min(loading.checked + 1, loading.total)) of \(loading.total) with Stockfish")
                        .font(.footnote.monospacedDigit())
                        .foregroundStyle(Theme.inkSoft)
                }
                .animation(.easeOut(duration: 0.3), value: loading.checked)
            }
        }
        .padding(24)
        .frame(maxWidth: 340)
        .paperCard(cornerRadius: 20)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(heading): \(loading.title)")
    }
}
