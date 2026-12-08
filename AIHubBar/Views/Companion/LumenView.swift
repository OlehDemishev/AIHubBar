import SwiftUI

/// Lumen as the person chose it (SPEC-companion §6): «Глиф» — the ✦ of the menu bar grown into a glass star with eyes,
/// «Робот» — a small graphite robot whose face is a screen, «Капля» — a soft glass drop, «Искра» — a graphite capsule
/// in 3D, «Бит», «Скаут» and «Чип» — white robots in 3D (`Figure3D`, the halo and the signs of their mood still drawn
/// here); each glowing in the state colour of its
/// mood. Drawn in a `Canvas` from a 120-point box; the animation is a function of time, drawn only while
/// `animating` (the window visible, no «Уменьшить движение») and slowly in the calm moods.
struct LumenView: View {
    let mood: CompanionMood
    let animating: Bool
    /// The microphone waits for its name: a small ear by its side (SPEC-companion §5.1).
    var ear = false
    /// «Свечение»: the halo around it.
    var glow = true
    var figure: CompanionFigure = .glyph
    /// The action played over the mood and where the pointer is (SPEC-companion-life §3, §4.Д): the 3D figures only.
    var action: FigureActionState?
    var look: CGPoint = .zero
    /// The walk it is on and whether the pointer carries it (§4.Б, §4.Е).
    var walk: CompanionWalkState?
    var carried = false
    /// How it holds itself on a window (§4.В).
    var stance: CompanionStance = .standing
    /// The sign on «Ретро»'s screen (§4.З).
    var sign: FigureSignState?
    /// The Mac is on its battery (§12, stage 6): fewer frames.
    var saving = false
    /// How loud the microphone hears, 0…1: the meter of «Слушает» shows it. Nil — the meter just moves.
    var level: Double?

    /// An action, a walk, the pointer's hand or a sign needs every frame; a lasting mood by itself is drawn slowly.
    private var isBusy: Bool { action != nil || walk != nil || carried || sign != nil }
    private var frameInterval: TimeInterval { CompanionEnergy.frameInterval(isBusy ? 1.0 / 30 : mood.frameInterval, saving: saving) }
    /// A 3D figure in a lasting mood moves in stretches (`FigureRhythm`, §11) — with nothing else to draw, no frames
    /// between them.
    private var rhythm: Bool { figure.is3D && mood.rests }
    private var rests: Bool { rhythm && animating && !isBusy }
    @State private var still = false

    var body: some View {
        GeometryReader { proxy in
            // The halo reaches past the figure's box: the canvas is drawn that much larger than the view, so it
            // fades out instead of being cut at the box's edge (the window leaves the same room, `haloRoom`).
            let room = min(proxy.size.width, proxy.size.height) * LumenDrawing.haloRoom
            TimelineView(.animation(minimumInterval: frameInterval, paused: !animating || (rests && still))) { timeline in
                let time = animating ? timeline.date.timeIntervalSinceReferenceDate : 0
                // «Пиксель» in pixels (§4.Б): 0 — whole, 1 — all in pixels, at the middle of its way.
                let pixels = animating ? Self.pixels(of: walk, at: timeline.date) : 0
                // In the elevator behind closed doors (§12, stage 7) it is not drawn.
                let gone = walk.map { !$0.isOver(at: timeline.date) && $0.moment(at: timeline.date).ride?.hidden == true } ?? false
                ZStack {
                    Canvas { context, size in
                        // The flat laptop: put away while it walks or is carried; the figures that sit to work have
                        // one of their own on their knees.
                        let moving = carried || (walk.map { !$0.isOver(at: timeline.date) } ?? false)
                        LumenDrawing(mood: mood, time: time, ear: ear, glow: glow, figure: figure,
                                     laptop: !moving && !figure.sitsToWork && (stance == .standing || stance == .typing),
                                     gaze: figure.is3D ? .zero : look, level: level)
                            .draw(in: &context, size: size, room: LumenDrawing.haloRoom * 120)
                    }
                    .padding(-room)
                    if figure.is3D {
                        Figure3D(figure: figure, mood: mood, time: time, action: action, look: look, walk: walk, carried: carried,
                                 stance: stance, sign: sign, rhythm: rhythm)
                            .allowsHitTesting(false)
                            .opacity(1 - pixels)
                    }
                    if pixels > 0 {
                        Canvas { context, size in
                            LumenPixels(amount: pixels, tint: mood.state.tint.color).draw(in: &context, size: size)
                        }
                        .padding(-room)
                        .allowsHitTesting(false)
                    }
                }
                .opacity(gone ? 0 : 1)
            }
        }
        .accessibilityHidden(true)
        // Two wake-ups in each round of a lasting mood: to stop drawing and to start again.
        .task(id: rests) {
            still = false
            guard rests else { return }
            while !Task.isCancelled {
                let now = Date.now.timeIntervalSinceReferenceDate
                still = FigureRhythm.isStill(at: now)
                try? await Task.sleep(for: .seconds(FigureRhythm.untilChange(at: now) + 0.02))
            }
        }
    }

    /// How much of it is in pixels at a moment of a walk: rising over the first half of a scatter (where it was),
    /// falling over the second (where it comes together).
    static func pixels(of walk: CompanionWalkState?, at date: Date) -> Double {
        guard let walk, !walk.isOver(at: date) else { return 0 }
        let moment = walk.moment(at: date)
        guard moment.kind == .scatter else { return 0 }
        let k = moment.progress < 0.5 ? moment.progress * 2 : (1 - moment.progress) * 2
        return FigureAction.smooth(k)
    }
}

/// «Пиксель» fallen into pixels: small squares flying out from its middle and fading; gathering is the same backwards.
struct LumenPixels {
    /// 0 — together, 1 — all apart and gone.
    let amount: Double
    let tint: Color

    static let count = 36

    /// Where square `index` flies to, in the unit box around the middle, and its colour's turn: fixed by its number.
    static func flight(_ index: Int) -> (dx: CGFloat, dy: CGFloat, shade: Int) {
        let a = Double(index) * 2.399963 // the golden angle: evenly round
        let r = 0.25 + 0.75 * (Double((index * 37) % 11) / 10)
        return (CGFloat(cos(a) * r), CGFloat(sin(a) * r), index % 3)
    }

    func draw(in context: inout GraphicsContext, size: CGSize) {
        let box = min(size.width, size.height)
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        let square = max(box / 34, 2)
        // Seen at once, gone by the end.
        let alpha = min(1, amount * 5) * (1 - amount)
        guard alpha > 0 else { return }
        for index in 0..<Self.count {
            let flight = Self.flight(index)
            // Each starts inside the figure and flies out.
            let start = CGPoint(x: middle.x + flight.dx * box * 0.12, y: middle.y + flight.dy * box * 0.2)
            let x = start.x + flight.dx * box * 0.34 * amount
            let y = start.y + flight.dy * box * 0.34 * amount - box * 0.06 * amount
            let color: Color = switch flight.shade {
            case 0: .white
            case 1: tint
            default: Color(white: 0.25)
            }
            // On whole pixels, as its cubes are.
            let rect = CGRect(x: (x - square / 2).rounded(), y: (y - square / 2).rounded(), width: square.rounded(), height: square.rounded())
            context.fill(Path(rect), with: .color(color.opacity(alpha)))
        }
    }
}

/// One frame of Lumen. All in the 120 × 120 box of the mock-up, scaled to the view.
struct LumenDrawing {
    let mood: CompanionMood
    let time: TimeInterval
    var ear = false
    var glow = true
    var figure: CompanionFigure = .glyph
    /// The flat laptop of «Работает» is out: not while it walks, and not for a figure that has its own.
    var laptop = true
    /// Where it was asked to look (SPEC-companion-acts §7): −1…1 each way, up is positive; zero — its mood's own look.
    var gaze: CGPoint = .zero
    /// What the microphone hears, 0…1 (nil — not known: the meter moves by itself).
    var level: Double?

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

    /// The drop of the mock-up: a point on top, round below.
    static let drop: Path = {
        var path = Path()
        path.move(to: CGPoint(x: 60, y: 16))
        path.addCurve(to: CGPoint(x: 99, y: 69), control1: CGPoint(x: 70, y: 30), control2: CGPoint(x: 99, y: 44))
        path.addCurve(to: CGPoint(x: 60, y: 105), control1: CGPoint(x: 99, y: 91), control2: CGPoint(x: 82, y: 105))
        path.addCurve(to: CGPoint(x: 21, y: 69), control1: CGPoint(x: 38, y: 105), control2: CGPoint(x: 21, y: 91))
        path.addCurve(to: CGPoint(x: 60, y: 16), control1: CGPoint(x: 21, y: 44), control2: CGPoint(x: 50, y: 30))
        path.closeSubpath()
        return path
    }()

    /// Where the face is and how it is drawn, per figure, in the 120 box.
    private struct Face {
        /// The eyes' centres; their size; rounded rectangles (the robot's screen) or ovals.
        var eyes: (left: CGFloat, right: CGFloat, y: CGFloat)
        var eye: CGSize
        var screen = false
        /// Closed and happy eyes: the arc's half width, its ends' and middle's offsets from the eyes' centre.
        var lid: CGFloat
        var closed: (ends: CGFloat, middle: CGFloat)
        var happy: (ends: CGFloat, middle: CGFloat)
        var line: CGFloat
        /// The mouth: its centre and its scale against the star's.
        var mouth: CGPoint
        var mouthScale: CGFloat
        /// How far the eyes look, against the star's.
        var reach: CGFloat
    }

    private var face: Face {
        switch figure {
        case .glyph:
            Face(eyes: (54.5, 65.5, 58), eye: CGSize(width: 5.4, height: 7.2), lid: 3, closed: (1, 3), happy: (1, -3), line: 1.8,
                 mouth: CGPoint(x: 60, y: 66), mouthScale: 1, reach: 1)
        case .robot:
            Face(eyes: (48.5, 71.5, 49), eye: CGSize(width: 9, height: 12), screen: true, lid: 4.5, closed: (2, 2), happy: (3, -4),
                 line: 2.6, mouth: CGPoint(x: 60, y: 62.5), mouthScale: 1.4, reach: 1.3)
        case .drop:
            Face(eyes: (50, 70, 69), eye: CGSize(width: 6.6, height: 8.8), lid: 4, closed: (1, 4), happy: (2, -3.5), line: 2,
                 mouth: CGPoint(x: 60, y: 78.5), mouthScale: 1.5, reach: 1.2)
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel:
            // Its face is in 3D; only the crumb of «Ест» is placed by the mouth it would have.
            Face(eyes: (52, 68, 40), eye: CGSize(width: 6, height: 4), lid: 4, closed: (1, 3), happy: (1, -3), line: 2,
                 mouth: CGPoint(x: 60, y: 52), mouthScale: 1.3, reach: 1)
        }
    }

    /// Where the things beside it stand, against the star's: the robot's head is wider and higher, the drop's middle
    /// wider.
    private var aside: CGPoint {
        switch figure {
        case .glyph: .zero
        case .robot: CGPoint(x: 12, y: -8)
        case .drop: CGPoint(x: 6, y: 0)
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: CGPoint(x: 10, y: -4)
        }
    }

    /// The bottom it stands on and turns around.
    private var foot: CGFloat {
        switch figure {
        case .glyph: 110
        case .robot: 102
        case .drop: 105
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: 104
        }
    }

    /// The middle of the halo.
    private var middle: CGPoint {
        switch figure {
        case .glyph: CGPoint(x: 60, y: 60)
        case .robot: CGPoint(x: 60, y: 54)
        case .drop: CGPoint(x: 60, y: 66)
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: CGPoint(x: 60, y: 58)
        }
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

    /// How far past the figure's box the halo reaches, as a part of the box's side: 30 of its 120 points (the halo's
    /// radius is 80 around a middle at most 66 from an edge).
    static let haloRoom: CGFloat = 0.25

    /// Draws the 120-point box in the middle of `size`, with `room` points of the box's scale left around it.
    func draw(in context: inout GraphicsContext, size: CGSize, room: CGFloat = 0) {
        let box = 120 + 2 * room
        let unit = min(size.width, size.height) / box
        context.translateBy(x: (size.width - box * unit) / 2 + room * unit, y: (size.height - box * unit) / 2 + room * unit)
        context.scaleBy(x: unit, y: unit)
        if glow { drawGlow(&context) }

        var body = context
        var pose = pose
        if figure == .drop {
            // The drop is never quite still: it slowly stretches and squashes.
            let ooze = 0.025 * wave(2.8)
            pose.sx *= 1 + ooze
            pose.sy *= 1 - ooze
        }
        body.translateBy(x: 60 + pose.dx, y: foot + pose.dy)
        body.rotate(by: pose.turn)
        body.scaleBy(x: pose.sx, y: pose.sy)
        body.translateBy(x: -60, y: -foot)
        switch figure {
        case .glyph: drawStar(&body)
        case .robot: drawRobot(&body)
        case .drop: drawDrop(&body)
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: break
        }
        if !figure.is3D { drawFace(&body) }
        drawExtras(context)
        if ear, mood != .listening { drawEar(&context) }
    }

    /// The small ear while it listens for its name: a dot with one arc, quiet so it does not pull the eye.
    private func drawEar(_ context: inout GraphicsContext) {
        var context = context
        // Clear of the robot's wide head and the drop's side.
        if figure == .robot { context.translateBy(x: -9, y: 0) }
        if figure == .drop { context.translateBy(x: -2, y: 10) }
        if figure.is3D { context.translateBy(x: -8, y: 4) }
        let ink = GraphicsContext.Shading.color(tint.opacity(0.85))
        context.fill(Path(ellipseIn: CGRect(x: 19, y: 35, width: 5, height: 5)), with: ink)
        var arc = Path()
        arc.addArc(center: CGPoint(x: 21.5, y: 37.5), radius: 6.5, startAngle: .degrees(150), endAngle: .degrees(270), clockwise: false)
        context.stroke(arc, with: ink, style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
    }

    private func drawGlow(_ context: inout GraphicsContext) {
        var strength = mood == .sleeping ? 0.16 : 0.38
        if mood.isUrgent { strength = 0.3 + 0.12 * (wave(1.4) + 1) / 2 }
        let glow = Path(ellipseIn: CGRect(x: middle.x - 80, y: middle.y - 80, width: 160, height: 160))
        context.fill(glow, with: .radialGradient(Gradient(colors: [tint.opacity(strength), tint.opacity(0)]),
                                                 center: middle, startRadius: 0, endRadius: 80))
    }

    private func drawStar(_ context: inout GraphicsContext) {
        context.fill(Self.star, with: .linearGradient(Gradient(colors: [.white.opacity(0.96), tint.opacity(0.9)]),
                                                     startPoint: CGPoint(x: 60, y: 10), endPoint: CGPoint(x: 60, y: 110)))
        context.stroke(Self.star, with: .color(.white.opacity(0.55)), lineWidth: 1.2)
        var shine = context
        shine.translateBy(x: 55, y: 40)
        shine.rotate(by: .degrees(18))
        shine.fill(Path(ellipseIn: CGRect(x: -2.4, y: -7, width: 4.8, height: 14)), with: .color(.white.opacity(0.75)))
    }

    /// The robot of the mock-up: graphite, an antenna with a light in the mood's colour, a dark screen for a face.
    private func drawRobot(_ context: inout GraphicsContext) {
        let graphite = GraphicsContext.Shading.linearGradient(Gradient(colors: [Color(red: 0.29, green: 0.29, blue: 0.33),
                                                                                Color(red: 0.11, green: 0.11, blue: 0.13)]),
                                                              startPoint: CGPoint(x: 60, y: 22), endPoint: CGPoint(x: 60, y: 102))
        var antenna = Path()
        antenna.move(to: CGPoint(x: 60, y: 22)); antenna.addLine(to: CGPoint(x: 60, y: 12))
        context.stroke(antenna, with: .color(Color(red: 0.33, green: 0.33, blue: 0.37)), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
        context.fill(Path(ellipseIn: CGRect(x: 55.8, y: 5.8, width: 8.4, height: 8.4)), with: .color(tint))
        var arms = Path()
        arms.move(to: CGPoint(x: 44, y: 84)); arms.addLine(to: CGPoint(x: 33, y: 95))
        arms.move(to: CGPoint(x: 76, y: 84)); arms.addLine(to: CGPoint(x: 87, y: 95))
        context.stroke(arms, with: .color(Color(red: 0.23, green: 0.23, blue: 0.26)), style: StrokeStyle(lineWidth: 6, lineCap: .round))
        let torso = Path(roundedRect: CGRect(x: 42, y: 76, width: 36, height: 26), cornerRadius: 10)
        context.fill(torso, with: graphite)
        context.stroke(torso, with: .color(.white.opacity(0.12)), lineWidth: 1)
        let head = Path(roundedRect: CGRect(x: 26, y: 22, width: 68, height: 56), cornerRadius: 17)
        context.fill(head, with: graphite)
        context.stroke(head, with: .color(.white.opacity(0.16)), lineWidth: 1)
        var shine = Path()
        shine.move(to: CGPoint(x: 38, y: 24.5)); shine.addLine(to: CGPoint(x: 82, y: 24.5))
        context.stroke(shine, with: .color(.white.opacity(0.28)), style: StrokeStyle(lineWidth: 1.2, lineCap: .round))
        context.fill(Path(roundedRect: CGRect(x: 34, y: 31, width: 52, height: 38), cornerRadius: 11),
                     with: .color(Color(red: 0.027, green: 0.027, blue: 0.039)))
    }

    /// The drop of the mock-up: glass in the mood's colour, clearer at the top.
    private func drawDrop(_ context: inout GraphicsContext) {
        context.fill(Self.drop, with: .linearGradient(Gradient(colors: [tint.opacity(0.35), tint.opacity(0.92)]),
                                                     startPoint: CGPoint(x: 60, y: 16), endPoint: CGPoint(x: 60, y: 105)))
        context.stroke(Self.drop, with: .color(.white.opacity(0.45)), lineWidth: 1.2)
        var shine = context
        shine.translateBy(x: 43, y: 52)
        shine.rotate(by: .degrees(-38))
        shine.fill(Path(ellipseIn: CGRect(x: -9, y: -4.5, width: 18, height: 9)), with: .color(.white.opacity(0.55)))
    }

    private func drawFace(_ context: inout GraphicsContext) {
        let face = face
        // The robot's eyes and mouth glow on its screen; the others' are dark.
        let ink = GraphicsContext.Shading.color(face.screen ? tint : Self.eye)
        let line = StrokeStyle(lineWidth: face.line, lineCap: .round)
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
        // Asked to look at a window, the eyes go that way whatever the mood.
        if gaze != .zero { look = CGPoint(x: 3 * gaze.x, y: -3 * gaze.y) }
        look = CGPoint(x: look.x * face.reach, y: look.y * face.reach)
        let y = face.eyes.y
        switch mood {
        case .sleeping, .happy, .eating:
            let arc = mood == .sleeping ? face.closed : face.happy
            var lids = Path()
            for x in [face.eyes.left, face.eyes.right] {
                lids.move(to: CGPoint(x: x - face.lid, y: y + arc.ends))
                lids.addQuadCurve(to: CGPoint(x: x + face.lid, y: y + arc.ends), control: CGPoint(x: x, y: y + arc.middle))
            }
            context.stroke(lids, with: ink, style: line)
        default:
            // A blink every few seconds; half-closed when hungry.
            let phase = time.truncatingRemainder(dividingBy: 4.2) / 4.2
            var open: CGFloat = phase > 0.94 && phase < 0.99 ? 0.12 : 1
            if mood == .hungry { open = 0.42 }
            if mood == .calling || mood == .listening { open = 1.12 }
            for x in [face.eyes.left, face.eyes.right] {
                let height = face.eye.height * open
                let rect = CGRect(x: x - face.eye.width / 2 + look.x, y: y - height / 2 + look.y + (mood == .hungry ? face.eye.height * 0.2 : 0),
                                  width: face.eye.width, height: height)
                context.fill(face.screen ? Path(roundedRect: rect, cornerRadius: min(rect.width, rect.height) / 2) : Path(ellipseIn: rect), with: ink)
            }
        }
        // The mouth is drawn in the star's own place and size, then moved to the figure's.
        var mouthContext = context
        mouthContext.translateBy(x: face.mouth.x, y: face.mouth.y)
        mouthContext.scaleBy(x: face.mouthScale, y: face.mouthScale)
        mouthContext.translateBy(x: -60, y: -66)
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
            mouthContext.fill(mouth, with: ink)
        } else {
            mouthContext.stroke(mouth, with: ink, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
        }
    }

    /// How open the mouth is while speaking, 0…1: two waves, so it does not look like a metronome.
    private var speech: Double { (wave(0.26) + 1) / 2 * (0.55 + 0.45 * (wave(0.83, phase: 0.2) + 1) / 2) }

    /// Where the sound goes out from while it speaks: beside the mouth, clear of the robot's head and the drop's side.
    private var sound: CGPoint {
        switch figure {
        case .glyph: CGPoint(x: 76, y: 64)
        case .robot: CGPoint(x: 99, y: 50)
        case .drop: CGPoint(x: 101, y: 74)
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: CGPoint(x: 100, y: 46)
        }
    }

    /// The two sparkles of «Радуется», as the mock-up places them.
    private var sparkles: [CGPoint] {
        switch figure {
        case .glyph: [CGPoint(x: 20, y: 34), CGPoint(x: 100, y: 82)]
        case .robot: [CGPoint(x: 16, y: 38), CGPoint(x: 104, y: 72)]
        case .drop: [CGPoint(x: 18, y: 38), CGPoint(x: 104, y: 86)]
        case .spark, .bit, .scout, .chip, .retro, .waiter, .pixel: [CGPoint(x: 14, y: 30), CGPoint(x: 106, y: 84)]
        }
    }

    /// What goes with a mood: the level meter, the thought dots, the sound arcs, the laptop, «z z», «!», sparkles, a
    /// drop, «?», «…», the empty plate.
    private func drawExtras(_ base: GraphicsContext) {
        let tint = GraphicsContext.Shading.color(self.tint)
        // What stands beside the head moves with the figure's outline; what it holds or sits on stays.
        var context = base
        switch mood {
        case .listening, .thinking, .sleeping, .calling, .waiting, .stuck, .sweating: context.translateBy(x: aside.x, y: aside.y)
        default: break
        }
        switch mood {
        case .listening:
            // A small level meter by its side: it hears.
            for index in 0..<4 {
                let moving = abs(wave(0.5 + Double(index) * 0.13, phase: Double(index) * 0.27))
                // Heard: the bars stand as tall as the voice is loud, with a little life of their own; silence is low.
                let level = self.level.map { 0.12 + 0.88 * $0 * (0.55 + 0.45 * moving) } ?? 0.3 + 0.7 * moving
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
                arc.addArc(center: sound, radius: 8 + 12 * p, startAngle: .degrees(-35), endAngle: .degrees(35), clockwise: false)
                var faded = context
                faded.opacity = 1 - p
                faded.stroke(arc, with: tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
            }
        case .working where laptop:
            context.fill(Path(roundedRect: CGRect(x: 38, y: 92, width: 44, height: 22), cornerRadius: 4), with: .color(Color(white: 0.16)))
            context.stroke(Path(roundedRect: CGRect(x: 38, y: 92, width: 44, height: 22), cornerRadius: 4), with: .color(.white.opacity(0.16)), lineWidth: 1)
            context.fill(Path(roundedRect: CGRect(x: 31, y: 113, width: 58, height: 4.5), cornerRadius: 2.2), with: .color(Color(white: 0.24)))
            // Two lines of «typing», growing in steps.
            let first = CGFloat(Int(time / 0.22) % 5 + 1) / 5, second = CGFloat(Int(time / 0.26 + 2) % 6 + 1) / 6
            context.fill(Path(roundedRect: CGRect(x: 44, y: 99, width: 20 * first, height: 2.4), cornerRadius: 1.2), with: tint)
            context.fill(Path(roundedRect: CGRect(x: 44, y: 105, width: 28 * second, height: 2.4), cornerRadius: 1.2), with: .color(self.tint.opacity(0.55)))
        case .working:
            break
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
            let face = face
            context.translateBy(x: face.mouth.x, y: face.mouth.y)
            context.scaleBy(x: face.mouthScale, y: face.mouthScale)
            context.translateBy(x: -60, y: -66)
            context.fill(Path(ellipseIn: CGRect(x: 66, y: 62, width: 7 * left + 2, height: 7 * left + 2)), with: .color(Color(red: 0.82, green: 0.6, blue: 0.34)))
        case .happy:
            for (index, point) in sparkles.enumerated() {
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
