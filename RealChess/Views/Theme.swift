import SwiftUI

/// The app's look: a chess club study, with walnut wood, cream paper, brass fittings and serif type, in place of
/// the system's glass.
enum Theme {
    static let walnut = Color(red: 0.23, green: 0.14, blue: 0.09)
    static let walnutDeep = Color(red: 0.14, green: 0.08, blue: 0.05)
    static let walnutLight = Color(red: 0.36, green: 0.22, blue: 0.13)
    static let paper = Color(red: 0.96, green: 0.91, blue: 0.82)
    static let paperShade = Color(red: 0.89, green: 0.82, blue: 0.70)
    static let ink = Color(red: 0.20, green: 0.14, blue: 0.10)
    static let inkSoft = Color(red: 0.42, green: 0.32, blue: 0.24)
    static let brass = Color(red: 0.83, green: 0.66, blue: 0.38)
    static let brassDeep = Color(red: 0.58, green: 0.43, blue: 0.22)
    static let felt = Color(red: 0.13, green: 0.25, blue: 0.19)
    static let cream = Color(red: 0.97, green: 0.93, blue: 0.85)

    /// Serif type for headings and the coach's words.
    static func serif(_ style: Font.TextStyle, weight: Font.Weight = .regular) -> Font {
        .system(style, design: .serif).weight(weight)
    }
}

/// A panel of polished walnut with a thin brass inlay, used instead of glass.
struct WoodPanel: ViewModifier {
    var cornerRadius: CGFloat = 32

    private static let grain: [Gradient.Stop] = (0..<14).map { index in
        let shade: Color = index % 2 == 0 ? .white : .black
        let strength: Double = index % 3 == 0 ? 0.035 : 0.02
        return Gradient.Stop(color: shade.opacity(strength), location: Double(index) / 13)
    }

    func body(content: Content) -> some View {
        content
            .background {
                ZStack {
                    LinearGradient(colors: [Theme.walnutLight, Theme.walnut, Theme.walnutDeep],
                                   startPoint: .topLeading, endPoint: .bottomTrailing)
                    // A faint grain: soft bands of lighter and darker wood.
                    LinearGradient(stops: Self.grain, startPoint: .top, endPoint: .bottom)
                }
                .clipShape(.rect(cornerRadius: cornerRadius))
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius - 7)
                    .strokeBorder(Theme.brass.opacity(0.55), lineWidth: 1.2)
                    .padding(7)
            }
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(.black.opacity(0.5), lineWidth: 1)
            }
    }
}

extension View {
    func woodPanel(cornerRadius: CGFloat = 32) -> some View {
        modifier(WoodPanel(cornerRadius: cornerRadius))
    }

    /// A card of cream paper with an ink-brown edge.
    func paperCard(cornerRadius: CGFloat = 12) -> some View {
        background(
            LinearGradient(colors: [Theme.paper, Theme.paperShade], startPoint: .top, endPoint: .bottom),
            in: .rect(cornerRadius: cornerRadius)
        )
        .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.brassDeep.opacity(0.6), lineWidth: 1))
        .shadow(color: .black.opacity(0.35), radius: 4, y: 2)
    }

    /// A recessed tray of dark felt, for tables of moves.
    func feltTray(cornerRadius: CGFloat = 14) -> some View {
        background(Theme.felt.opacity(0.9), in: .rect(cornerRadius: cornerRadius))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(.black.opacity(0.45), lineWidth: 1))
            .overlay(RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(Theme.brass.opacity(0.18), lineWidth: 1).padding(1))
    }
}

/// A brass-rimmed wooden key with an icon over a short label.
struct WoodKeyStyle: ButtonStyle {
    var tint: Color? = nil
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        WoodKey(pressed: configuration.isPressed, tint: tint, enabled: isEnabled) { configuration.label }
    }
}

/// The look of a wooden key, shared by buttons and controls that handle their own gestures.
struct WoodKey<Label: View>: View {
    var pressed = false
    var tint: Color? = nil
    var enabled = true
    @ViewBuilder var label: Label

    var body: some View {
        label
            .foregroundStyle(enabled ? Theme.cream : Theme.cream.opacity(0.35))
            .frame(maxWidth: .infinity, minHeight: 58)
            .background {
                RoundedRectangle(cornerRadius: 14)
                    .fill(LinearGradient(colors: tint.map { [$0.opacity(0.75), $0.opacity(0.5)] }
                                         ?? [Theme.walnutLight, Theme.walnutDeep],
                                         startPoint: .top, endPoint: .bottom))
            }
            .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Theme.brass.opacity(enabled ? 0.7 : 0.25), lineWidth: 1))
            .scaleEffect(pressed ? 0.96 : 1)
            .brightness(pressed ? 0.08 : 0)
            .contentShape(.rect(cornerRadius: 14))
            .hoverEffect(.lift)
    }
}

/// A small capsule of brass with dark lettering, for the coach's status.
struct BrassTag<Content: View>: View {
    var highlighted: Color? = nil
    @ViewBuilder var content: Content

    var body: some View {
        content
            .font(.caption.weight(.semibold))
            .foregroundStyle(highlighted == nil ? Theme.walnutDeep : .white)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(highlighted.map { AnyShapeStyle($0.opacity(0.8)) } ?? AnyShapeStyle(Theme.brass), in: .capsule)
    }
}

/// A settings form laid on the study's wood: leather rows, cream lettering and brass controls instead of glass.
struct StudyForm<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        Form {
            Group { content }
                .listRowBackground(
                    RoundedRectangle(cornerRadius: 0)
                        .fill(Theme.walnutDeep.opacity(0.55))
                )
        }
        .scrollContentBackground(.hidden)
        .background { StudyWood().ignoresSafeArea() }
        .foregroundStyle(Theme.cream)
        // Darker brass, so cream lettering on filled buttons stays readable.
        .tint(Theme.brassDeep)
    }
}

/// The study's walnut as a plain background, edge to edge.
struct StudyWood: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Theme.walnutLight, Theme.walnut, Theme.walnutDeep], startPoint: .topLeading, endPoint: .bottomTrailing)
            RadialGradient(colors: [Theme.brass.opacity(0.10), .clear], center: .top, startRadius: 20, endRadius: 600)
        }
    }
}

extension View {
    /// Turns off the system glass behind a window on visionOS; other platforms draw no glass.
    @ViewBuilder func withoutSystemGlass() -> some View {
        #if os(visionOS)
        glassBackgroundEffect(displayMode: .never)
        #else
        self
        #endif
    }
}
