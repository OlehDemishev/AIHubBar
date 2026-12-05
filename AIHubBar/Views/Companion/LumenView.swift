import SwiftUI

/// Lumen, the «Глиф» of the mock-up (SPEC-companion §6): the ✦ of the menu bar grown into a glass star with eyes,
/// glowing in the state colour of its mood. Drawn in a `Canvas` from a 120-point box; the animation is a function of
/// time, drawn only while `animating` (the window visible, no «Уменьшить движение») and slowly in the calm moods.
struct LumenView: View {
    let mood: CompanionMood
    let animating: Bool
    /// The microphone waits for its name: a small ear by its side (SPEC-companion §5.1).
    var ear = false
    /// «Свечение»: the halo around it.
    var glow = true

    var body: some View {
        TimelineView(.animation(minimumInterval: mood.frameInterval, paused: !animating)) { timeline in
            let time = animating ? timeline.date.timeIntervalSinceReferenceDate : 0
            Canvas { context, size in
                LumenDrawing(mood: mood, time: time, ear: ear, glow: glow).draw(in: &context, size: size)
            }
        }
        .accessibilityHidden(true)
    }
}

/// One frame of Lumen. All in the 120 × 120 box of the mock-up, scaled to the view.
struct LumenDrawing {
    let mood: CompanionMood
    let time: TimeInterval
    var ear = false
    var glow = true

    private var tint: Color { mood.state.tint.color }
    private static let eye = Color(red: 0.067, green: 0.067, blue: 0.078)

    /// The four-point star of the menu bar's ✦, with soft concave sides.
    static let star: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 60, y: 10))
        path.addCurve(to: CGPoint(x: 110, y: 60), control1: CGPoint(x: 65, y: 42), control2: CGPoint(x: 78, y: 55))
        path.addCurve(to: CGPoint(x: 60, y: 110), control1: CGPoint(x: 78, y: 65), control2: CGPoint(x: 65, y: 78))
        path.addCurve(to: CGPoint(x: 10, y: 60), control1: CGPoint(x: 55, y: 78), control2: CGPoint(x: 42, y: 65))
        path.addCurve(to: CGPoint(x: 60, y: 10), control1: CGPoint(x: 42, y: 55), control2: CGPoint(x: 55, y: 42))
        path.closeSubpath()
        return path
    }()

    /// A small sparkle of the same shape.
    static func sparkle(at center: CGPoint, radius: CGFloat) -> Path {
        star.applying(CGAffineTransform(translationX: -60, y: -60)
            .concatenating(CGAffineTransform(scaleX: radius / 50, y: radius / 50))
            .concatenating(CGAffineTransform(translationX: center.x, y: center.y)))
    }

    private func wave(_ period: TimeInterval, phase: Double = 0) -> Double { sin((time / period + phase) * 2 * .pi) }

    /// The body's movement: offset, squash and turn around its bottom.
    private var pose: (dx: CGFloat, dy: CGFloat, sx: CGFloat, sy: CGFloat, turn: Angle) {
        switch mood {
        case .listening:
            // Leans towards the person, still.
            return (0, -1, 1, 1, .degrees(-5 + wave(2.4)))
        case .thinking:
            return (0, 0, 1, 1, .degrees(3 * wave(2.2)))
        case .speaking:
            return (0, -1.4 * abs(wave(0.7)), 1, 1, .zero)
        case .sleeping:
            let b = (wave(3.2) + 1) / 2
            return (0, 0, 1 + 0.04 * b, 1 - 0.03 * b, .zero)
        case .bored:
            return (0, 0, 1, 1, .degrees(2 * wave(6)))
        case .working:
            return (0, -1.2 - 1.2 * wave(0.9), 1, 1, .zero)
        case .calling:
            return (0, 0, 1, 1, .degrees(7 * wave(1.1)))
        case .waiting:
            let tap = max(0, wave(0.8))
            return (0, -2 * tap, 1, 1, .degrees(-3))
        case .stuck:
            return (0, 0, 1, 1, .degrees(-6 + 2 * wave(2.4)))
        case .sweating:
            return (1.2 * wave(0.25), 0, 1, 1, .zero)
        case .hungry:
            let b = (wave(3.6) + 1) / 2
            return (0, 5 + b, 1.02 + 0.02 * b, 0.93 - 0.03 * b, .zero)
        case .eating:
            let chew = (wave(0.5) + 1) / 2
            return (0, 0, 1 + 0.03 * chew, 1 - 0.03 * chew, .zero)
        case .happy:
            // A hop: up, a squash on landing, rest.
            let p = time.truncatingRemainder(dividingBy: 1.3) / 1.3
            if p < 0.28 { let k = p / 0.28; return (0, -18 * sin(k * .pi / 2), 0.97, 1.04, .zero) }
            if p < 0.52 { let k = (p - 0.28) / 0.24; return (0, -18 * cos(k * .pi / 2), 1, 1, .zero) }
            if p < 0.68 { let k = (p - 0.52) / 0.16; return (0, 0, 1.06 - 0.06 * k, 0.94 + 0.06 * k, .zero) }
            return (0, 0, 1, 1, .zero)
        }
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let unit = min(size.width, size.height) / 120
        context.translateBy(x: (size.width - 120 * unit) / 2, y: (size.height - 120 * unit) / 2)
        context.scaleBy(x: unit, y: unit)
        if glow { drawGlow(&context) }

        var body = context
        let pose = pose
        body.translateBy(x: 60 + pose.dx, y: 110 + pose.dy)
        body.rotate(by: pose.turn)
        body.scaleBy(x: pose.sx, y: pose.sy)
        body.translateBy(x: -60, y: -110)
        drawBody(&body)
        drawFace(&body)
        drawExtras(&context)
        if ear, mood != .listening { drawEar(&context) }
    }

    /// The small ear while it listens for its name: a dot with one arc, quiet so it does not pull the eye.
    private func drawEar(_ context: inout GraphicsContext) {
        let ink = GraphicsContext.Shading.color(tint.opacity(0.85))
        context.fill(Path(ellipseIn: CGRect(x: 19, y: 35, width: 5, height: 5)), with: ink)
        var arc = Path()
        arc.addArc(center: CGPoint(x: 21.5, y: 37.5), radius: 6.5, startAngle: .degrees(150), endAngle: .degrees(270), clockwise: false)
        context.stroke(arc, with: ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    }

    private func drawGlow(_ context: inout GraphicsContext) {
        var strength = mood == .sleeping ? 0.16 : 0.38
        if mood.isUrgent { strength = 0.3 + 0.12 * (wave(1.4) + 1) / 2 }
        let glow = Path(ellipseIn: CGRect(x: -20, y: -20, width: 160, height: 160))
        context.fill(glow, with: .radialGradient(Gradient(colors: [tint.opacity(strength), tint.opacity(0)]),
                                                 center: CGPoint(x: 60, y: 60), startRadius: 0, endRadius: 80))
    }

    private func drawBody(_ context: inout GraphicsContext) {
        context.fill(Self.star, with: .linearGradient(Gradient(colors: [.white.opacity(0.96), tint.opacity(0.9)]),
                                                     startPoint: CGPoint(x: 60, y: 10), endPoint: CGPoint(x: 60, y: 110)))
        context.stroke(Self.star, with: .color(.white.opacity(0.55)), lineWidth: 1.2)
        var shine = context
        shine.translateBy(x: 55, y: 40)
        shine.rotate(by: .degrees(18))
        shine.fill(Path(ellipseIn: CGRect(x: -2.4, y: -7, width: 4.8, height: 14)), with: .color(.white.opacity(0.75)))
    }

    private func drawFace(_ context: inout GraphicsContext) {
        let ink = GraphicsContext.Shading.color(Self.eye)
        let line = StrokeStyle(lineWidth: 1.8, lineCap: .round)
        var look = CGPoint.zero
        switch mood {
        case .working: look = CGPoint(x: 0, y: 3)
        case .calling, .waiting: look = CGPoint(x: 0, y: -1)
        case .bored: look = CGPoint(x: 2.5 * wave(6, phase: 0.25), y: 0)
        case .stuck: look = CGPoint(x: -1.5, y: -1.5)
        case .listening: look = CGPoint(x: 1.5, y: -0.5)
        case .thinking: look = CGPoint(x: 1.8, y: -2.4)
        default: break
        }
        switch mood {
        case .sleeping:
            var closed = Path()
            closed.move(to: CGPoint(x: 51.5, y: 59)); closed.addQuadCurve(to: CGPoint(x: 57.5, y: 59), control: CGPoint(x: 54.5, y: 61))
            closed.move(to: CGPoint(x: 62.5, y: 59)); closed.addQuadCurve(to: CGPoint(x: 68.5, y: 59), control: CGPoint(x: 65.5, y: 61))
            context.stroke(closed, with: ink, style: line)
        case .happy, .eating:
            var arcs = Path()
            arcs.move(to: CGPoint(x: 51.5, y: 59)); arcs.addQuadCurve(to: CGPoint(x: 57.5, y: 59), control: CGPoint(x: 54.5, y: 55))
            arcs.move(to: CGPoint(x: 62.5, y: 59)); arcs.addQuadCurve(to: CGPoint(x: 68.5, y: 59), control: CGPoint(x: 65.5, y: 55))
            context.stroke(arcs, with: ink, style: line)
        default:
            // A blink every few seconds; half-closed when hungry.
            let phase = time.truncatingRemainder(dividingBy: 4.2) / 4.2
            var open: CGFloat = phase > 0.94 && phase < 0.99 ? 0.12 : 1
            if mood == .hungry { open = 0.42 }
            if mood == .calling || mood == .listening { open = 1.12 }
            for x in [54.5, 65.5] {
                let height = 7.2 * open
                context.fill(Path(ellipseIn: CGRect(x: x - 2.7 + look.x, y: 58 - height / 2 + look.y + (mood == .hungry ? 1.5 : 0),
                                                    width: 5.4, height: height)), with: ink)
            }
        }
        var mouth = Path()
        switch mood {
        case .happy:
            mouth.move(to: CGPoint(x: 56.5, y: 65)); mouth.addQuadCurve(to: CGPoint(x: 63.5, y: 65), control: CGPoint(x: 60, y: 70))
        case .eating:
            let chew = (wave(0.5) + 1) / 2
            mouth.addEllipse(in: CGRect(x: 58, y: 64.5, width: 4, height: 1.5 + 3 * chew))
        case .hungry, .stuck, .sweating:
            mouth.move(to: CGPoint(x: 57.5, y: 67)); mouth.addQuadCurve(to: CGPoint(x: 62.5, y: 67), control: CGPoint(x: 60, y: 65))
        case .calling:
            mouth.addEllipse(in: CGRect(x: 58.3, y: 64.5, width: 3.4, height: 3.4))
        case .speaking:
            mouth.addEllipse(in: CGRect(x: 57.8, y: 64.5, width: 4.4, height: 1.2 + 3.8 * speech))
        case .thinking:
            mouth.move(to: CGPoint(x: 58, y: 66.2)); mouth.addLine(to: CGPoint(x: 62.5, y: 65.4))
        case .sleeping:
            mouth.addEllipse(in: CGRect(x: 59, y: 65.5, width: 2, height: 1.6))
        default:
            mouth.move(to: CGPoint(x: 57.5, y: 65.5)); mouth.addQuadCurve(to: CGPoint(x: 62.5, y: 65.5), control: CGPoint(x: 60, y: 67.5))
        }
        if mood == .eating || mood == .calling || mood == .sleeping || mood == .speaking {
            context.fill(mouth, with: ink)
        } else {
            context.stroke(mouth, with: ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    /// How open the mouth is while speaking, 0…1: two waves, so it does not look like a metronome.
    private var speech: Double { (wave(0.26) + 1) / 2 * (0.55 + 0.45 * (wave(0.83, phase: 0.2) + 1) / 2) }

    /// What goes with a mood: the level meter, the thought dots, the sound arcs, the laptop, «z z», «!», sparkles, a
    /// drop, «?», «…», the empty plate.
    private func drawExtras(_ context: inout GraphicsContext) {
        let tint = GraphicsContext.Shading.color(self.tint)
        switch mood {
        case .listening:
            // A small level meter by its side: it hears.
            for index in 0..<4 {
                let level = 0.3 + 0.7 * abs(wave(0.5 + Double(index) * 0.13, phase: Double(index) * 0.27))
                let height = 4 + 14 * level
                context.fill(Path(roundedRect: CGRect(x: 90 + Double(index) * 5.5, y: 40 - height / 2, width: 3, height: height),
                                  cornerRadius: 1.5), with: tint)
            }
        case .thinking:
            // A thought: three dots growing up and away, lit one after another.
            for (index, dot) in [(82.0, 38.0, 3.2), (88.5, 29.0, 4.4), (97.0, 18.5, 6.0)].enumerated() {
                let on = Int(time / 0.35) % 4 > index
                context.fill(Path(ellipseIn: CGRect(x: dot.0 - dot.2 / 2, y: dot.1 - dot.2 / 2, width: dot.2, height: dot.2)),
                             with: .color(self.tint.opacity(on ? 1 : 0.3)))
            }
        case .speaking:
            // Sound going out: two arcs that widen and fade.
            for index in 0..<2 {
                let p = (time / 1.1 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                var arc = Path()
                arc.addArc(center: CGPoint(x: 76, y: 64), radius: 8 + 12 * p, startAngle: .degrees(-35), endAngle: .degrees(35), clockwise: false)
                var faded = context
                faded.opacity = 1 - p
                faded.stroke(arc, with: tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        case .working:
            context.fill(Path(roundedRect: CGRect(x: 38, y: 92, width: 44, height: 22), cornerRadius: 4), with: .color(Color(white: 0.16)))
            context.stroke(Path(roundedRect: CGRect(x: 38, y: 92, width: 44, height: 22), cornerRadius: 4), with: .color(.white.opacity(0.16)), lineWidth: 1)
            context.fill(Path(roundedRect: CGRect(x: 31, y: 113, width: 58, height: 4.5), cornerRadius: 2.2), with: .color(Color(white: 0.24)))
            // Two lines of «typing», growing in steps.
            let first = CGFloat(Int(time / 0.22) % 5 + 1) / 5, second = CGFloat(Int(time / 0.26 + 2) % 6 + 1) / 6
            context.fill(Path(roundedRect: CGRect(x: 44, y: 99, width: 20 * first, height: 2.4), cornerRadius: 1.2), with: tint)
            context.fill(Path(roundedRect: CGRect(x: 44, y: 105, width: 28 * second, height: 2.4), cornerRadius: 1.2), with: .color(self.tint.opacity(0.55)))
        case .sleeping:
            for (index, size) in [13.0, 10.0].enumerated() {
                let p = (time / 2.6 + Double(index) * 0.5).truncatingRemainder(dividingBy: 1)
                let opacity = p < 0.3 ? p / 0.3 : 1 - (p - 0.3) / 0.7
                let text = Text(verbatim: "z").font(.system(size: size, weight: .semibold, design: .rounded)).foregroundStyle(Color.secondary)
                var z = context
                z.opacity = opacity
                z.draw(text, at: CGPoint(x: 90 + 8 * p + Double(index) * 8, y: 34 - 14 * p - Double(index) * 12))
            }
        case .calling:
            let lift = 3 * (wave(1.1) + 1) / 2
            context.fill(Path(ellipseIn: CGRect(x: 88, y: 14 - lift, width: 20, height: 20)), with: tint)
            context.draw(Text(verbatim: "!").font(.system(size: 14, weight: .bold)).foregroundStyle(Color(white: 0.07)), at: CGPoint(x: 98, y: 24 - lift))
        case .waiting:
            for index in 0..<3 {
                let on = Int(time / 0.4) % 3 >= index
                context.fill(Path(ellipseIn: CGRect(x: 88 + Double(index) * 7, y: 22, width: 4.5, height: 4.5)), with: .color(self.tint.opacity(on ? 1 : 0.3)))
            }
        case .stuck:
            context.draw(Text(verbatim: "?").font(.system(size: 18, weight: .bold, design: .rounded)).foregroundStyle(self.tint), at: CGPoint(x: 96, y: 26 + 2 * wave(2.4)))
        case .sweating:
            let p = time.truncatingRemainder(dividingBy: 1.4) / 1.4
            var drop = Path()
            drop.move(to: CGPoint(x: 80, y: 34))
            drop.addQuadCurve(to: CGPoint(x: 80, y: 44), control: CGPoint(x: 86, y: 42))
            drop.addQuadCurve(to: CGPoint(x: 80, y: 34), control: CGPoint(x: 74, y: 42))
            var falling = context
            falling.opacity = 1 - p
            falling.translateBy(x: 0, y: 14 * p)
            falling.fill(drop, with: .color(Color(red: 0.55, green: 0.78, blue: 1)))
        case .hungry:
            context.stroke(Path(ellipseIn: CGRect(x: 38, y: 110, width: 44, height: 8)), with: tint,
                           style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
        case .eating:
            // A crumb of a cookie by the mouth, getting smaller.
            let left = 1 - time.truncatingRemainder(dividingBy: CompanionMood.eatingFor) / CompanionMood.eatingFor
            context.fill(Path(ellipseIn: CGRect(x: 66, y: 62, width: 7 * left + 2, height: 7 * left + 2)), with: .color(Color(red: 0.82, green: 0.6, blue: 0.34)))
        case .happy:
            for (index, point) in [CGPoint(x: 20, y: 34), CGPoint(x: 100, y: 82)].enumerated() {
                let twinkle = 0.4 + 0.6 * (wave(1.3, phase: Double(index) * 0.3) + 1) / 2
                var spark = context
                spark.opacity = twinkle
                spark.fill(Self.sparkle(at: point, radius: 7 * twinkle), with: tint)
            }
        case .bored:
            break
        }
    }
}
