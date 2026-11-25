import SwiftUI

/// The coach's face, drawn like a pen-and-ink sketch with watercolor washes: an original chess coach in his
/// seventies, white-haired and calm, in a tweed jacket and bow tie. The ink lines are redrawn a few times a second, like hand-drawn animation, and his face
/// reacts to the student's moves.
struct CoachAvatarView: View {
    enum Mood {
        case idle
        case speaking
        case thinking
        case listening
    }

    /// A short expression after the student's move.
    struct Reaction: Equatable {
        enum Kind {
            case impressed
            case approving
            case doubtful
            case concerned
            case wince
        }

        var kind: Kind
        var start: Date
    }

    let mood: Mood
    var reaction: Reaction?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let date = timeline.date
            Canvas { context, size in
                draw(in: &context, size: size, date: date)
            }
        }
        .clipShape(.rect(cornerRadius: 14))
        .accessibilityLabel("The coach")
    }

    // MARK: Expression

    /// Where each feature sits this frame.
    private struct Face {
        /// Both brows, from lowered (-1) to raised (1).
        var raise: CGFloat = 0
        /// Inner ends of the brows drawn down and together.
        var knit: CGFloat = 0
        /// Inner ends of the brows lifted, as in worry.
        var worry: CGFloat = 0
        /// The right brow up and the left one down.
        var asym: CGFloat = 0
        /// From a frown (-1) to a broad smile (1).
        var smile: CGFloat = 0.3
        /// From open eyes (0) to shut (1).
        var squint: CGFloat = 0
        var lookX: CGFloat = 0
        var lookY: CGFloat = 0
        /// Head tilt in degrees, and how far it dips for a nod.
        var tilt: Double = 0
        var nod: CGFloat = 0
        var blush: Double = 0.18
    }

    private func face(time: TimeInterval, date: Date) -> Face {
        var face = Face()
        let motion: CGFloat = reduceMotion ? 0 : 1
        face.tilt = sin(time * 0.5) * 0.8 * Double(motion)
        // Every eight seconds he glances down at the board for a moment.
        let glance = time.truncatingRemainder(dividingBy: 8)
        if glance > 6.4, glance < 7.6 {
            face.lookX = -0.4
            face.lookY = 1.3
        }
        switch mood {
        case .idle:
            break
        case .speaking:
            face.raise = 0.3 * CGFloat(sin(time * 2.3))
            face.tilt += sin(time * 1.7) * 1.2 * Double(motion)
        case .thinking:
            face.lookX = 1.4
            face.lookY = -1.3
            face.asym = 0.8
            face.smile = 0
            face.tilt = -3 * Double(motion)
        case .listening:
            face.raise = 0.4
            face.lookX = 0
            face.lookY = 0
            face.tilt = (4 + sin(time * 0.8)) * Double(motion)
            face.nod = CGFloat(max(0, sin(time * 1.6)) * 0.7) * motion
        }
        guard let reaction else { return face }
        let t = date.timeIntervalSince(reaction.start)
        let duration = 3.4
        guard t >= 0, t < duration else { return face }
        let e = CGFloat(Self.smoothstep(0, 0.25, t) * (1 - Self.smoothstep(duration - 0.7, duration, t)))
        func blend(_ value: inout CGFloat, _ target: CGFloat) { value += (target - value) * e }
        // A nod or a shake in the first second.
        let early = CGFloat(max(0, 1 - t))
        switch reaction.kind {
        case .impressed:
            blend(&face.raise, 1)
            blend(&face.smile, 1)
            blend(&face.squint, 0.35)
            face.blush += 0.3 * Double(e)
            face.nod += CGFloat(max(0, sin(t * 12))) * 1.4 * early * motion
        case .approving:
            blend(&face.raise, 0.35)
            blend(&face.smile, 0.65)
            face.nod += CGFloat(max(0, sin(t * 6))) * 1.0 * early * motion
        case .doubtful:
            blend(&face.asym, 1)
            blend(&face.smile, -0.15)
            blend(&face.squint, 0.2)
            face.tilt += 2.5 * Double(e * motion)
        case .concerned:
            blend(&face.worry, 1)
            blend(&face.smile, -0.6)
        case .wince:
            blend(&face.knit, 1)
            blend(&face.raise, -0.4)
            blend(&face.squint, 0.55)
            blend(&face.smile, -0.9)
            face.tilt += sin(t * 16) * 4 * Double(early * motion)
        }
        return face
    }

    private static func smoothstep(_ edge0: Double, _ edge1: Double, _ x: Double) -> Double {
        let t = min(max((x - edge0) / (edge1 - edge0), 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: Drawing

    private static let skin = Color(red: 0.94, green: 0.76, blue: 0.62)
    private static let hair = Color(red: 0.90, green: 0.89, blue: 0.88)
    private static let beardColor = Color(red: 0.93, green: 0.92, blue: 0.90)
    private static let moustacheColor = Color(red: 0.86, green: 0.85, blue: 0.83)
    private static let tweed = Color(red: 0.52, green: 0.39, blue: 0.26)
    private static let waistcoat = Color(red: 0.22, green: 0.40, blue: 0.31)
    private static let bowTie = Color(red: 0.74, green: 0.18, blue: 0.17)

    /// Draws in a 100 by 120 space scaled to fill the view.
    private func draw(in context: inout GraphicsContext, size: CGSize, date: Date) {
        let time = date.timeIntervalSinceReferenceDate
        let pen = Pen(line: Ink(seed: reduceMotion ? 0 : Int(time * 6) % 4), paint: Ink(seed: 0))
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(Theme.paper))
        let scale = max(size.width / 100, size.height / 120)
        context.translateBy(x: (size.width - 100 * scale) / 2, y: (size.height - 120 * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        let face = face(time: time, date: date)

        drawBackdrop(&context, pen)
        var body = context
        body.translateBy(x: 0, y: reduceMotion ? 0 : sin(time * 1.6) * 0.5)
        drawBody(&body, pen)

        var head = body
        head.translateBy(x: 50, y: 84)
        head.rotate(by: .degrees(face.tilt))
        head.translateBy(x: -50, y: -84 + face.nod)
        drawHead(&head, pen, face: face, time: time)

        if mood == .thinking { drawThought(&context, pen, time: time) }
        // A hand-drawn border, as on a sketchbook page.
        pen.stroke(&context, [CGPoint(x: 3, y: 3), CGPoint(x: 50, y: 2.6), CGPoint(x: 97, y: 3), CGPoint(x: 97.4, y: 60),
                              CGPoint(x: 97, y: 117), CGPoint(x: 50, y: 117.4), CGPoint(x: 3, y: 117), CGPoint(x: 2.6, y: 60)],
                   closed: true, width: 0.8, salt: 900, opacity: 0.55)
    }

    private func drawBackdrop(_ c: inout GraphicsContext, _ pen: Pen) {
        pen.wash(&c, Ink.ellipse(CGRect(x: 8, y: 8, width: 84, height: 92), count: 18), Theme.brass, opacity: 0.28, salt: 1, spread: 3)
        pen.wash(&c, Ink.ellipse(CGRect(x: 18, y: 64, width: 70, height: 64), count: 16), Theme.felt, opacity: 0.12, salt: 2, spread: 3)
    }

    private func drawBody(_ c: inout GraphicsContext, _ pen: Pen) {
        let jacket = [CGPoint(x: 0, y: 121), CGPoint(x: 1, y: 108), CGPoint(x: 8, y: 99), CGPoint(x: 20, y: 93), CGPoint(x: 34, y: 89.5),
                      CGPoint(x: 42, y: 88.5), CGPoint(x: 58, y: 88.5), CGPoint(x: 66, y: 89.5), CGPoint(x: 80, y: 93),
                      CGPoint(x: 92, y: 99), CGPoint(x: 99, y: 108), CGPoint(x: 100, y: 121)]
        pen.wash(&c, jacket, Self.tweed, opacity: 0.75, salt: 10)
        let jacketShape = Ink.smooth(jacket, closed: true)
        pen.hatch(&c, clip: jacketShape, in: CGRect(x: 0, y: 86, width: 100, height: 36), spacing: 3, opacity: 0.14)
        pen.hatch(&c, clip: jacketShape, in: CGRect(x: 72, y: 86, width: 28, height: 36), spacing: 2.6, opacity: 0.14, flipped: true)
        pen.stroke(&c, Array(jacket.dropFirst().dropLast()), width: 1.1, salt: 11)

        let vest = [CGPoint(x: 41, y: 92), CGPoint(x: 59, y: 92), CGPoint(x: 55.5, y: 121), CGPoint(x: 44.5, y: 121)]
        pen.wash(&c, vest, Self.waistcoat, opacity: 0.8, salt: 12)
        pen.stroke(&c, [CGPoint(x: 41, y: 92), CGPoint(x: 44.5, y: 121)], width: 0.9, salt: 13)
        pen.stroke(&c, [CGPoint(x: 59, y: 92), CGPoint(x: 55.5, y: 121)], width: 0.9, salt: 14)

        let shirt = [CGPoint(x: 42, y: 88.5), CGPoint(x: 58, y: 88.5), CGPoint(x: 50, y: 104)]
        pen.wash(&c, shirt, .white, opacity: 0.85, salt: 15, spread: 0.4)
        pen.stroke(&c, [CGPoint(x: 42, y: 88.5), CGPoint(x: 46, y: 96), CGPoint(x: 50, y: 104)], width: 0.8, salt: 16)
        pen.stroke(&c, [CGPoint(x: 58, y: 88.5), CGPoint(x: 54, y: 96), CGPoint(x: 50, y: 104)], width: 0.8, salt: 17)

        for side in [-1.0, 1.0] {
            let lapel = [CGPoint(x: 42, y: 88.5), CGPoint(x: 35, y: 95), CGPoint(x: 38.5, y: 101), CGPoint(x: 45, y: 121),
                         CGPoint(x: 40, y: 121), CGPoint(x: 33, y: 104), CGPoint(x: 30, y: 96), CGPoint(x: 34, y: 89.5)]
                .map { CGPoint(x: 50 + ($0.x - 50) * side, y: $0.y) }
            let salt = side < 0 ? 20 : 24
            pen.wash(&c, lapel, Self.tweed, opacity: 0.9, salt: salt)
            pen.stroke(&c, lapel, closed: true, width: 0.9, salt: salt + 1)
        }

        // A brass knight on the lapel and a pocket square.
        c.draw(Text("\u{265E}\u{FE0E}").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.brass), at: CGPoint(x: 65, y: 101))
        let square = [CGPoint(x: 15, y: 104.5), CGPoint(x: 17, y: 100.5), CGPoint(x: 19.5, y: 103), CGPoint(x: 21.5, y: 99.8),
                      CGPoint(x: 23.5, y: 103), CGPoint(x: 25.5, y: 100.8), CGPoint(x: 26.5, y: 104.5)]
        pen.wash(&c, square + [CGPoint(x: 26.5, y: 105.5), CGPoint(x: 15, y: 105.5)], .white, opacity: 0.9, salt: 30, spread: 0.3)
        pen.stroke(&c, square, width: 0.7, salt: 31)
        pen.stroke(&c, [CGPoint(x: 13, y: 105.8), CGPoint(x: 28.5, y: 105.8)], width: 0.8, salt: 32)

        // Waistcoat buttons and the bow tie.
        for y in [109.0, 115.0] {
            let button = Ink.ellipse(CGRect(x: 48.9, y: y - 1.1, width: 2.2, height: 2.2), count: 8)
            pen.wash(&c, button, Theme.brass, opacity: 0.95, salt: 40, spread: 0.1)
            pen.stroke(&c, button, closed: true, width: 0.5, salt: 41)
        }
        for side in [-1.0, 1.0] {
            let wing = [CGPoint(x: 50, y: 92), CGPoint(x: 43.5, y: 88.6), CGPoint(x: 42.6, y: 92), CGPoint(x: 43.5, y: 95.4)]
                .map { CGPoint(x: 50 + ($0.x - 50) * side, y: $0.y) }
            pen.wash(&c, wing, Self.bowTie, opacity: 0.9, salt: side < 0 ? 44 : 46, spread: 0.4)
            pen.stroke(&c, wing, closed: true, width: 0.8, salt: side < 0 ? 45 : 47)
        }
        let knot = Ink.ellipse(CGRect(x: 48.3, y: 90.3, width: 3.4, height: 3.4), count: 8)
        pen.wash(&c, knot, Self.bowTie, opacity: 1, salt: 48, spread: 0.1)
        pen.stroke(&c, knot, closed: true, width: 0.7, salt: 49)
    }

    private func drawHead(_ c: inout GraphicsContext, _ pen: Pen, face: Face, time: TimeInterval) {
        // Neck, with a shadow under the chin.
        let neck = [CGPoint(x: 42, y: 76), CGPoint(x: 58, y: 76), CGPoint(x: 58, y: 90), CGPoint(x: 42, y: 90)]
        pen.wash(&c, neck, Self.skin, opacity: 0.85, salt: 50, spread: 0.3)
        pen.hatch(&c, clip: Path(CGRect(x: 42, y: 76, width: 16, height: 12)), in: CGRect(x: 42, y: 76, width: 16, height: 12), spacing: 1.8, opacity: 0.25)
        pen.stroke(&c, [CGPoint(x: 43, y: 78), CGPoint(x: 43, y: 89)], width: 0.9, salt: 51)
        pen.stroke(&c, [CGPoint(x: 57, y: 78), CGPoint(x: 57, y: 89)], width: 0.9, salt: 52)

        for (index, x) in [20.5, 70.5].enumerated() {
            let ear = Ink.ellipse(CGRect(x: x, y: 47, width: 9, height: 15), count: 10)
            pen.wash(&c, ear, Self.skin, opacity: 0.9, salt: 53 + index)
            pen.stroke(&c, ear, closed: true, width: 0.9, salt: 55 + index)
            let mid = x + 4.5
            pen.stroke(&c, [CGPoint(x: mid, y: 50.5), CGPoint(x: mid + (index == 0 ? -1.5 : 1.5), y: 54), CGPoint(x: mid, y: 58)], width: 0.6, salt: 57 + index, opacity: 0.7)
        }

        let headRect = CGRect(x: 25, y: 18, width: 50, height: 64)
        let headPoints = Ink.ellipse(headRect, count: 18)
        pen.wash(&c, headPoints, Self.skin, opacity: 0.9, salt: 60)
        // Light from the lamp on his right, so the far side of the face is shaded.
        pen.hatch(&c, clip: Path(ellipseIn: headRect), in: CGRect(x: 63, y: 28, width: 13, height: 40), spacing: 2.2, opacity: 0.16)
        pen.stroke(&c, headPoints, closed: true, width: 1.1, salt: 61)

        // Cheeks warm up when he's pleased.
        for x in [30.5, 60.5] {
            pen.wash(&c, Ink.ellipse(CGRect(x: x, y: 52.5, width: 9, height: 5), count: 8), Color(red: 0.92, green: 0.45, blue: 0.42), opacity: face.blush, salt: 62, spread: 0.6)
        }

        drawHair(&c, pen)
        drawBeard(&c, pen, face: face)
        drawEyes(&c, pen, face: face, time: time)
        drawBrows(&c, pen, face: face)
        drawGlasses(&c, pen)
        pen.stroke(&c, [CGPoint(x: 50.5, y: 46), CGPoint(x: 51.5, y: 52.5), CGPoint(x: 48.5, y: 57.2), CGPoint(x: 50.8, y: 58.6), CGPoint(x: 53.6, y: 57.4)],
                   width: 1, salt: 70)
        drawMouth(&c, pen, face: face, time: time)
    }

    private func drawHair(_ c: inout GraphicsContext, _ pen: Pen) {
        let outer = [CGPoint(x: 25, y: 46), CGPoint(x: 24, y: 34), CGPoint(x: 28, y: 22), CGPoint(x: 38, y: 13.5), CGPoint(x: 50, y: 11),
                     CGPoint(x: 62, y: 12), CGPoint(x: 72, y: 20), CGPoint(x: 76, y: 32), CGPoint(x: 75, y: 44)]
        // Receding at the temples, with a high forehead.
        let hairline = [CGPoint(x: 73, y: 38), CGPoint(x: 70, y: 26), CGPoint(x: 62, y: 19), CGPoint(x: 50, y: 18),
                        CGPoint(x: 38, y: 19.5), CGPoint(x: 30, y: 26), CGPoint(x: 27, y: 39)]
        pen.wash(&c, outer + hairline, Self.hair, opacity: 0.9, salt: 80)
        pen.stroke(&c, outer, width: 0.9, salt: 81, opacity: 0.75)
        pen.stroke(&c, hairline, width: 0.6, salt: 82, opacity: 0.55)
        // Swept back, a few strands at a time.
        for (index, strand) in [[CGPoint(x: 31, y: 24), CGPoint(x: 38, y: 16), CGPoint(x: 49, y: 13.5)],
                                [CGPoint(x: 45, y: 17), CGPoint(x: 53, y: 13.5), CGPoint(x: 63, y: 14.5)],
                                [CGPoint(x: 60, y: 17.5), CGPoint(x: 67, y: 18), CGPoint(x: 72, y: 24)]].enumerated() {
            pen.stroke(&c, strand, width: 0.5, salt: 83 + index, opacity: 0.45)
        }
        // Lines across the forehead.
        for (index, y) in [27.5, 31.0].enumerated() {
            pen.stroke(&c, [CGPoint(x: 40, y: y + 0.8), CGPoint(x: 50, y: y), CGPoint(x: 60, y: y + 0.8)], width: 0.5, salt: 87 + index, opacity: 0.35)
        }
        // Sideburns as short flicks.
        for side in [-1.0, 1.0] {
            for row in 0..<4 {
                let y = 38 + Double(row) * 4.5
                let x = 50 + side * 23.2
                pen.stroke(&c, [CGPoint(x: x, y: y), CGPoint(x: x - side * 1.4, y: y + 3)], width: 0.5, salt: 90 + row + (side < 0 ? 0 : 5), opacity: 0.45)
            }
        }
    }

    private func drawBeard(_ c: inout GraphicsContext, _ pen: Pen, face: Face) {
        let jaw = [CGPoint(x: 26.5, y: 57), CGPoint(x: 28, y: 72), CGPoint(x: 35, y: 84), CGPoint(x: 50, y: 89.5), CGPoint(x: 65, y: 84),
                   CGPoint(x: 72, y: 72), CGPoint(x: 73.5, y: 57)]
        let mouthHole = [CGPoint(x: 64, y: 66), CGPoint(x: 56, y: 64), CGPoint(x: 44, y: 64), CGPoint(x: 36, y: 66)]
        pen.wash(&c, jaw + mouthHole, Self.beardColor, opacity: 0.95, salt: 100)
        pen.stroke(&c, jaw, width: 0.9, salt: 101, opacity: 0.7)
        // Soft grey flicks in the white beard.
        for index in 0..<30 {
            let u = Double(index) / 30
            let x = 31 + u * 38 + sin(Double(index) * 7.3) * 2
            let depth = 1 - abs(u - 0.5) * 2
            let y = 69 + depth * 10 * abs(sin(Double(index) * 3.1)) + abs(u - 0.5) * 2
            pen.stroke(&c, [CGPoint(x: x, y: y), CGPoint(x: x + 0.4, y: y + 1.6)], width: 0.4, salt: 110 + index, opacity: 0.3)
        }
        let lift = face.smile * 0.9
        let moustache = [CGPoint(x: 38.5, y: 67 - lift), CGPoint(x: 44, y: 63.2), CGPoint(x: 50, y: 62.6), CGPoint(x: 56, y: 63.2),
                         CGPoint(x: 61.5, y: 67 - lift), CGPoint(x: 56, y: 65.8), CGPoint(x: 50, y: 66.3), CGPoint(x: 44, y: 65.8)]
        pen.wash(&c, moustache, Self.moustacheColor, opacity: 1, salt: 150, spread: 0.4)
        pen.stroke(&c, moustache, closed: true, width: 0.7, salt: 151, opacity: 0.7)
    }

    private func drawEyes(_ c: inout GraphicsContext, _ pen: Pen, face: Face, time: TimeInterval) {
        let cycle = time.truncatingRemainder(dividingBy: 4.6)
        let blink: CGFloat = cycle < 0.13 ? 0.1 : 1
        let open = blink * (1 - face.squint * 0.7)
        for center in [CGPoint(x: 39.5, y: 44.5), CGPoint(x: 60.5, y: 44.5)] {
            let dot = CGPoint(x: center.x + face.lookX, y: center.y + face.lookY * 0.8)
            if open < 0.3 {
                pen.stroke(&c, [CGPoint(x: center.x - 2.4, y: center.y + 0.4), CGPoint(x: center.x, y: center.y + 1), CGPoint(x: center.x + 2.4, y: center.y + 0.4)],
                           width: 1, salt: 160)
            } else {
                let height = 3.4 * open
                c.fill(Path(ellipseIn: CGRect(x: dot.x - 1.6, y: dot.y - height / 2, width: 3.2, height: height)), with: .color(Ink.color))
                if open > 0.5 {
                    c.fill(Path(ellipseIn: CGRect(x: dot.x - 0.1, y: dot.y - 1.2, width: 1, height: 1)), with: .color(Theme.paper))
                }
            }
            let lid = face.squint * 1.4
            pen.stroke(&c, [CGPoint(x: center.x - 3.4, y: center.y - 0.4 + lid), CGPoint(x: center.x, y: center.y - 2.6 + lid),
                            CGPoint(x: center.x + 3.4, y: center.y - 0.4 + lid)], width: 0.7, salt: 161, opacity: 0.8)
            // Smile lines at the corners of the eyes.
            // Laughter lines at the corners of the eyes, deeper when he smiles.
            let outward: CGFloat = center.x < 50 ? -1 : 1
            let lines = 0.3 + 0.5 * Double(max(0, face.smile))
            pen.stroke(&c, [CGPoint(x: center.x + outward * 4.2, y: center.y + 0.2), CGPoint(x: center.x + outward * 5.8, y: center.y + 1.6)],
                       width: 0.45, salt: 162, opacity: lines)
            pen.stroke(&c, [CGPoint(x: center.x + outward * 4.2, y: center.y - 0.6), CGPoint(x: center.x + outward * 5.8, y: center.y - 1.4)],
                       width: 0.45, salt: 163, opacity: lines * 0.8)
            // Soft bags under the eyes.
            pen.stroke(&c, [CGPoint(x: center.x - 2.6, y: center.y + 3.2), CGPoint(x: center.x, y: center.y + 4), CGPoint(x: center.x + 2.6, y: center.y + 3.2)],
                       width: 0.4, salt: 164, opacity: 0.3)
        }
    }

    private func drawBrows(_ c: inout GraphicsContext, _ pen: Pen, face: Face) {
        let raise = face.raise * 2.4
        for side in [-1.0, 1.0] {
            let tilt = face.asym * (side > 0 ? -2.2 : 0.6)
            let outerX = 50 + side * 17.5
            let innerX = 50 + side * (5 + face.knit * 1.2)
            let innerY = 36.2 - raise + tilt + face.knit * 2 - face.worry * 2.4
            let outerY = 37.2 - raise + tilt + face.worry * 0.6
            let brow = [CGPoint(x: outerX, y: outerY), CGPoint(x: (outerX + innerX) / 2, y: min(outerY, innerY) - 1.6), CGPoint(x: innerX, y: innerY)]
            // Bushy white brows: a pale band, a fine ink edge and a few stray hairs.
            c.stroke(Ink.smooth(brow, closed: false), with: .color(Self.hair), style: StrokeStyle(lineWidth: 3.4, lineCap: .round))
            pen.stroke(&c, brow, width: 0.7, salt: side < 0 ? 170 : 175, opacity: 0.6)
            for index in 0..<4 {
                let u = 0.2 + Double(index) * 0.2
                let x = innerX + (outerX - innerX) * u
                let y = innerY + (outerY - innerY) * u - 1.6 * sin(u * .pi)
                pen.stroke(&c, [CGPoint(x: x, y: y - 0.6), CGPoint(x: x + side * 1.2, y: y - 2)], width: 0.4, salt: 176 + index, opacity: 0.45)
            }
        }
    }

    private func drawGlasses(_ c: inout GraphicsContext, _ pen: Pen) {
        for (index, x) in [32.0, 53.0].enumerated() {
            let rim = Ink.ellipse(CGRect(x: x, y: 38.5, width: 15, height: 12.5), count: 12)
            pen.stroke(&c, rim, closed: true, width: 1.2, salt: 180 + index)
            // A glint on each lens.
            c.stroke(Path { path in
                path.move(to: CGPoint(x: x + 3, y: 42.6))
                path.addLine(to: CGPoint(x: x + 5.4, y: 40.4))
            }, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 0.9, lineCap: .round))
        }
        pen.stroke(&c, [CGPoint(x: 47, y: 43.8), CGPoint(x: 50, y: 42.2), CGPoint(x: 53, y: 43.8)], width: 1, salt: 184)
        pen.stroke(&c, [CGPoint(x: 32, y: 43.5), CGPoint(x: 25.5, y: 45)], width: 0.9, salt: 185)
        pen.stroke(&c, [CGPoint(x: 68, y: 43.5), CGPoint(x: 74.5, y: 45)], width: 0.9, salt: 186)
    }

    private func drawMouth(_ c: inout GraphicsContext, _ pen: Pen, face: Face, time: TimeInterval) {
        if mood == .speaking {
            let open = 0.2 + 0.7 * abs(sin(time * 7) * cos(time * 2.6))
            let height = 1.2 + 4.4 * open
            let width = 8 + 1.6 * sin(time * 5.1)
            let mouth = Ink.ellipse(CGRect(x: 50 - width / 2, y: 68.6, width: width, height: height), count: 10)
            pen.wash(&c, mouth, Color(red: 0.42, green: 0.14, blue: 0.12), opacity: 0.85, salt: 190, spread: 0.2)
            pen.stroke(&c, mouth, closed: true, width: 0.9, salt: 191)
        } else {
            let s = face.smile
            let half: CGFloat = s < -0.5 ? 4.5 : 6
            pen.stroke(&c, [CGPoint(x: 50 - half, y: 70.2 - s * 1.6), CGPoint(x: 50, y: 70.2 + s * 2.2), CGPoint(x: 50 + half, y: 70.2 - s * 1.6)],
                       width: 1.1, salt: 192)
        }
    }

    /// A thought cloud that turns over one chess piece after another.
    private func drawThought(_ c: inout GraphicsContext, _ pen: Pen, time: TimeInterval) {
        let bob = sin(time * 3) * 0.8
        for (index, bubble) in [(74.5, 27.5, 1.4), (78.5, 23.0, 2.1)].enumerated() {
            let rect = CGRect(x: bubble.0 - bubble.2, y: bubble.1 - bubble.2 + bob, width: bubble.2 * 2, height: bubble.2 * 2)
            c.fill(Path(ellipseIn: rect), with: .color(Theme.paper))
            pen.stroke(&c, Ink.ellipse(rect, count: 8), closed: true, width: 0.7, salt: 200 + index)
        }
        let cloud = (0..<26).map { index -> CGPoint in
            let angle = Double(index) / 26 * 2 * .pi
            let bump = 0.9 + 0.14 * abs(sin(angle * 4))
            return CGPoint(x: 84 + cos(angle) * 12.5 * bump, y: 13 + bob + sin(angle) * 9.5 * bump)
        }
        c.fill(Ink.smooth(cloud, closed: true), with: .color(Theme.paper))
        pen.stroke(&c, cloud, closed: true, width: 0.9, salt: 205)
        let pieces = ["\u{265E}", "\u{265D}", "\u{265C}", "\u{265B}"]
        let piece = pieces[Int(time / 0.9) % pieces.count] + "\u{FE0E}"
        c.draw(Text(piece).font(.system(size: 11)).foregroundStyle(Ink.color), at: CGPoint(x: 84, y: 13.5 + bob))
    }
}

/// Deterministic wobble for hand-drawn lines; a new seed redraws every line slightly differently.
private struct Ink {
    let seed: Int
    static let color = Color(red: 0.17, green: 0.12, blue: 0.09)

    func jitter(_ index: Int, _ salt: Int) -> CGFloat {
        let value = sin(Double(index &* 127 &+ salt &* 311 &+ seed &* 977) * 12.9898) * 43_758.5453
        return CGFloat(value - value.rounded(.down)) * 2 - 1
    }

    func wobbled(_ points: [CGPoint], amount: CGFloat, salt: Int) -> [CGPoint] {
        points.enumerated().map { index, point in
            CGPoint(x: point.x + jitter(index, salt) * amount, y: point.y + jitter(index, salt + 7) * amount)
        }
    }

    /// A smooth curve through the points.
    static func smooth(_ points: [CGPoint], closed: Bool) -> Path {
        var path = Path()
        let count = points.count
        guard count > 1 else { return path }
        func at(_ index: Int) -> CGPoint {
            closed ? points[(index % count + count) % count] : points[min(max(index, 0), count - 1)]
        }
        path.move(to: points[0])
        for index in 0..<(closed ? count : count - 1) {
            let p0 = at(index - 1), p1 = at(index), p2 = at(index + 1), p3 = at(index + 2)
            path.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
        if closed { path.closeSubpath() }
        return path
    }

    static func ellipse(_ rect: CGRect, count: Int = 14) -> [CGPoint] {
        (0..<count).map { index in
            let angle = Double(index) / Double(count) * 2 * .pi
            return CGPoint(x: rect.midX + cos(angle) * rect.width / 2, y: rect.midY + sin(angle) * rect.height / 2)
        }
    }
}

/// Ink lines that are redrawn as the seed changes, and watercolor that stays put.
private struct Pen {
    let line: Ink
    let paint: Ink

    /// An ink line, gone over twice like a pen sketch.
    func stroke(_ c: inout GraphicsContext, _ points: [CGPoint], closed: Bool = false, width: CGFloat = 1, salt: Int, opacity: Double = 1) {
        let style = StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round)
        c.stroke(Ink.smooth(line.wobbled(points, amount: 0.42, salt: salt), closed: closed), with: .color(Ink.color.opacity(0.9 * opacity)), style: style)
        let echo = StrokeStyle(lineWidth: width * 0.45, lineCap: .round, lineJoin: .round)
        c.stroke(Ink.smooth(line.wobbled(points, amount: 0.7, salt: salt + 31), closed: closed), with: .color(Ink.color.opacity(0.35 * opacity)), style: echo)
    }

    /// A watercolor wash, a little off the line as if painted by hand.
    func wash(_ c: inout GraphicsContext, _ points: [CGPoint], _ color: Color, opacity: Double = 0.6, salt: Int, spread: CGFloat = 0.9) {
        let shifted = points.map { CGPoint(x: $0.x + spread * 0.6, y: $0.y + spread * 0.8) }
        c.fill(Ink.smooth(paint.wobbled(shifted, amount: spread, salt: salt), closed: true), with: .color(color.opacity(opacity)))
    }

    /// Diagonal hatching inside a shape, for shading.
    func hatch(_ c: inout GraphicsContext, clip: Path, in rect: CGRect, spacing: CGFloat = 2.6, opacity: Double = 0.2, flipped: Bool = false) {
        c.drawLayer { layer in
            layer.clip(to: clip)
            var lines = Path()
            var x = rect.minX - rect.height
            while x < rect.maxX + rect.height {
                if flipped {
                    lines.move(to: CGPoint(x: x, y: rect.minY))
                    lines.addLine(to: CGPoint(x: x + rect.height, y: rect.maxY))
                } else {
                    lines.move(to: CGPoint(x: x, y: rect.maxY))
                    lines.addLine(to: CGPoint(x: x + rect.height, y: rect.minY))
                }
                x += spacing
            }
            layer.stroke(lines, with: .color(Ink.color.opacity(opacity)), lineWidth: 0.5)
        }
    }
}
