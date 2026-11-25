import SwiftUI

/// The coach's face: an original drawn portrait of a chess coach in his fifties, who blinks and looks up while he
/// thinks.
struct CoachAvatarView: View {
    enum Mood {
        case idle
        case speaking
        case thinking
        case listening
    }

    let mood: Mood

    var body: some View {
        TimelineView(.animation) { timeline in
            let time = timeline.date.timeIntervalSinceReferenceDate
            Canvas { context, size in
                draw(in: &context, size: size, time: time)
            }
        }
        .background(
            LinearGradient(colors: [Color(red: 0.80, green: 0.70, blue: 0.56), Color(red: 0.55, green: 0.43, blue: 0.33)],
                           startPoint: .top, endPoint: .bottom)
        )
        .clipShape(.rect(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(Color(red: 0.55, green: 0.30, blue: 0.22), lineWidth: 2))
        .accessibilityLabel("The coach")
    }

    // MARK: Drawing

    /// Draws in a 100 by 120 space scaled to the view.
    private func draw(in context: inout GraphicsContext, size: CGSize, time: TimeInterval) {
        let scale = min(size.width / 100, size.height / 120)
        context.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 120 * scale) / 2)
        context.scaleBy(x: scale, y: scale)

        let skin = Color(red: 0.90, green: 0.74, blue: 0.62)
        let skinShade = Color(red: 0.80, green: 0.62, blue: 0.52)
        let hair = Color(red: 0.26, green: 0.22, blue: 0.20)
        let grey = Color(red: 0.62, green: 0.60, blue: 0.58)
        let beard = Color(red: 0.40, green: 0.37, blue: 0.35)
        let jacket = Color(red: 0.22, green: 0.26, blue: 0.33)
        let ink = Color(red: 0.16, green: 0.12, blue: 0.10)

        // A slow breath and, while listening, a small tilt.
        let breath = sin(time * 1.6) * 0.6
        let tilt = mood == .listening ? sin(time * 0.8) * 2.5 : 0
        context.translateBy(x: 50, y: 64)
        context.rotate(by: .degrees(tilt))
        context.translateBy(x: -50, y: -64 + breath)

        // Shoulders, shirt and tie.
        context.fill(Path(ellipseIn: CGRect(x: 4, y: 92, width: 92, height: 52)), with: .color(jacket))
        var collar = Path()
        collar.move(to: CGPoint(x: 38, y: 92)); collar.addLine(to: CGPoint(x: 50, y: 110)); collar.addLine(to: CGPoint(x: 62, y: 92))
        collar.closeSubpath()
        context.fill(collar, with: .color(Color(red: 0.86, green: 0.89, blue: 0.93)))
        var tie = Path()
        tie.move(to: CGPoint(x: 47, y: 96)); tie.addLine(to: CGPoint(x: 53, y: 96)); tie.addLine(to: CGPoint(x: 55, y: 118))
        tie.addLine(to: CGPoint(x: 50, y: 122)); tie.addLine(to: CGPoint(x: 45, y: 118)); tie.closeSubpath()
        context.fill(tie, with: .color(Color(red: 0.55, green: 0.17, blue: 0.18)))

        // Neck, ears, head.
        context.fill(Path(roundedRect: CGRect(x: 40, y: 78, width: 20, height: 18), cornerRadius: 6), with: .color(skinShade))
        context.fill(Path(ellipseIn: CGRect(x: 20, y: 46, width: 10, height: 16)), with: .color(skinShade))
        context.fill(Path(ellipseIn: CGRect(x: 70, y: 46, width: 10, height: 16)), with: .color(skinShade))
        context.fill(Path(ellipseIn: CGRect(x: 25, y: 18, width: 50, height: 66)), with: .color(skin))

        // Hair: dark on top, grey at the temples.
        var top = Path()
        top.move(to: CGPoint(x: 25, y: 46))
        top.addCurve(to: CGPoint(x: 75, y: 44), control1: CGPoint(x: 22, y: 8), control2: CGPoint(x: 80, y: 6))
        top.addCurve(to: CGPoint(x: 66, y: 28), control1: CGPoint(x: 74, y: 36), control2: CGPoint(x: 72, y: 30))
        top.addCurve(to: CGPoint(x: 30, y: 30), control1: CGPoint(x: 55, y: 24), control2: CGPoint(x: 40, y: 22))
        top.addCurve(to: CGPoint(x: 25, y: 46), control1: CGPoint(x: 27, y: 34), control2: CGPoint(x: 25, y: 40))
        context.fill(top, with: .color(hair))
        // Sideburns along the edge of the face, greying toward the bottom, leaving the ears visible.
        for side in [-1.0, 1.0] {
            let edge = 50 + side * 24.5
            let inner = 50 + side * 20.5
            var burn = Path()
            burn.move(to: CGPoint(x: edge, y: 34))
            burn.addLine(to: CGPoint(x: inner, y: 34))
            burn.addLine(to: CGPoint(x: inner + side * 0.5, y: 56))
            burn.addLine(to: CGPoint(x: edge - side * 1.5, y: 58))
            burn.closeSubpath()
            context.fill(burn, with: .linearGradient(Gradient(colors: [hair, grey]), startPoint: CGPoint(x: edge, y: 36), endPoint: CGPoint(x: edge, y: 56)))
        }
        // A little warmth in the cheeks.
        context.fill(Path(ellipseIn: CGRect(x: 31, y: 52, width: 10, height: 6)), with: .color(Color(red: 0.88, green: 0.55, blue: 0.50).opacity(0.25)))
        context.fill(Path(ellipseIn: CGRect(x: 59, y: 52, width: 10, height: 6)), with: .color(Color(red: 0.88, green: 0.55, blue: 0.50).opacity(0.25)))

        // Short trimmed beard and moustache.
        var jaw = Path()
        jaw.move(to: CGPoint(x: 27, y: 58))
        jaw.addCurve(to: CGPoint(x: 73, y: 58), control1: CGPoint(x: 28, y: 92), control2: CGPoint(x: 72, y: 92))
        jaw.addCurve(to: CGPoint(x: 64, y: 66), control1: CGPoint(x: 71, y: 62), control2: CGPoint(x: 68, y: 66))
        jaw.addCurve(to: CGPoint(x: 36, y: 66), control1: CGPoint(x: 56, y: 63), control2: CGPoint(x: 44, y: 63))
        jaw.addCurve(to: CGPoint(x: 27, y: 58), control1: CGPoint(x: 32, y: 66), control2: CGPoint(x: 29, y: 62))
        context.fill(jaw, with: .color(beard.opacity(0.9)))
        var moustache = Path()
        moustache.move(to: CGPoint(x: 39, y: 66))
        moustache.addQuadCurve(to: CGPoint(x: 61, y: 66), control: CGPoint(x: 50, y: 59))
        moustache.addQuadCurve(to: CGPoint(x: 39, y: 66), control: CGPoint(x: 50, y: 63))
        context.fill(moustache, with: .color(beard))

        if mood == .speaking {
            // Talking: the mouth opens and closes in an uneven rhythm, like speech.
            let open = 0.25 + 0.75 * abs(sin(time * 11) * cos(time * 4.3))
            let height = 1.5 + 5 * open
            let mouth = Path(ellipseIn: CGRect(x: 45, y: 69.5 - height / 2 + 1, width: 10, height: height))
            context.fill(mouth, with: .color(Color(red: 0.35, green: 0.12, blue: 0.10)))
            context.stroke(mouth, with: .color(ink.opacity(0.8)), style: StrokeStyle(lineWidth: 1))
        } else {
            // A slight smile.
            var mouth = Path()
            mouth.move(to: CGPoint(x: 44, y: 70))
            mouth.addQuadCurve(to: CGPoint(x: 56, y: 70), control: CGPoint(x: 50, y: 73))
            context.stroke(mouth, with: .color(ink.opacity(0.8)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }

        // Nose.
        var nose = Path()
        nose.move(to: CGPoint(x: 50, y: 46)); nose.addQuadCurve(to: CGPoint(x: 47, y: 58), control: CGPoint(x: 52, y: 54))
        nose.addQuadCurve(to: CGPoint(x: 54, y: 58), control: CGPoint(x: 50, y: 60))
        context.stroke(nose, with: .color(skinShade), lineWidth: 1.6)

        // Eyes: blink every few seconds, look up while thinking.
        let cycle = time.truncatingRemainder(dividingBy: 4.2)
        let blink = cycle < 0.12 ? 0.15 : 1
        let look: CGFloat = mood == .thinking ? -2.5 : 0
        for x in [36.0, 58.0] {
            context.fill(Path(ellipseIn: CGRect(x: x, y: 42 + look + (1 - blink) * 2, width: 6, height: 5 * blink)), with: .color(ink))
        }

        // Eyebrows, raised a little while thinking.
        let raise: CGFloat = mood == .thinking ? -2 : 0
        for (start, end) in [(CGPoint(x: 33, y: 38), CGPoint(x: 45, y: 37)), (CGPoint(x: 55, y: 37), CGPoint(x: 67, y: 38))] {
            var brow = Path()
            brow.move(to: CGPoint(x: start.x, y: start.y + raise))
            brow.addQuadCurve(to: CGPoint(x: end.x, y: end.y + raise), control: CGPoint(x: (start.x + end.x) / 2, y: start.y - 3 + raise))
            context.stroke(brow, with: .color(hair), style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
        }

        // Glasses.
        let frame = Color(red: 0.20, green: 0.16, blue: 0.14)
        context.stroke(Path(roundedRect: CGRect(x: 32, y: 39, width: 15, height: 11), cornerRadius: 4), with: .color(frame), lineWidth: 1.4)
        context.stroke(Path(roundedRect: CGRect(x: 53, y: 39, width: 15, height: 11), cornerRadius: 4), with: .color(frame), lineWidth: 1.4)
        var bridge = Path()
        bridge.move(to: CGPoint(x: 47, y: 43)); bridge.addQuadCurve(to: CGPoint(x: 53, y: 43), control: CGPoint(x: 50, y: 41))
        context.stroke(bridge, with: .color(frame), lineWidth: 1.4)

        // A thought bubble while thinking, and a hand stroking the beard.
        if mood == .thinking {
            let stroke = sin(time * 2.4) * 1.5
            let hand = Path(roundedRect: CGRect(x: 56, y: 76 + stroke, width: 14, height: 10), cornerRadius: 5)
            context.fill(hand, with: .color(Color(red: 0.90, green: 0.74, blue: 0.62)))
            context.stroke(hand, with: .color(Color(red: 0.55, green: 0.38, blue: 0.30)), lineWidth: 0.8)
            for finger in 0..<3 {
                var line = Path()
                let x = 59.5 + Double(finger) * 3.5
                line.move(to: CGPoint(x: x, y: 77 + stroke)); line.addLine(to: CGPoint(x: x, y: 81 + stroke))
                context.stroke(line, with: .color(Color(red: 0.55, green: 0.38, blue: 0.30).opacity(0.7)), lineWidth: 0.6)
            }
            let bob = sin(time * 3) * 1.2
            for (index, dot) in [(76.0, 26.0, 4.0), (82.0, 18.0, 6.0), (89.0, 8.0, 9.0)].enumerated() {
                let pulse = 0.6 + 0.4 * sin(time * 4 - Double(index))
                context.fill(Path(ellipseIn: CGRect(x: dot.0 - dot.2 / 2, y: dot.1 - dot.2 / 2 + bob, width: dot.2, height: dot.2)),
                             with: .color(.white.opacity(pulse)))
            }
        }
    }
}
