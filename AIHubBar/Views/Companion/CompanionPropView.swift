import AppKit
import SwiftUI

/// The window Lumen's tools are drawn in (docs/specs/SPEC-companion-life.md §12, stage 8): from the floor to the edge
/// it climbs to, behind Lumen's own window. It never takes the mouse and shows nothing between climbs.
final class CompanionPropPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The ladder or the grapnel with its rope at each moment of the walk that uses it, in the figures' colours and their
/// big pixels.
struct CompanionPropView: View {
    let controller: CompanionController

    var body: some View {
        if let walk = controller.walk, let frame = walk.walk.propFrame(side: controller.side) {
            let side = controller.side
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
                Canvas { context, _ in
                    guard let prop = walk.walk.prop(at: timeline.date.timeIntervalSince(walk.started)) else { return }
                    CompanionPropDrawing(prop: prop, side: side, frame: frame).draw(in: &context)
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }
}

/// One frame of a tool. Points are worked out on the screen (y upwards) and turned over into the window's own.
struct CompanionPropDrawing {
    let prop: CompanionProp
    let side: CGFloat
    /// The window on the screen.
    let frame: CGRect

    /// A cube of the figures, as large as it is on the screen.
    private var pixel: CGFloat { side / 87 }

    private static let copper = Color(nsColor: FigureModel.color("#cf7e43"))
    private static let darkCopper = Color(nsColor: FigureModel.color("#9c5a2c"))
    private static let cream = Color(nsColor: FigureModel.color("#efe2c8"))
    private static let shade = Color(nsColor: FigureModel.color("#b9a37c"))
    private static let brown = Color(nsColor: FigureModel.color("#3a2c24"))
    private static let steel = Color(nsColor: FigureModel.color("#b4b1ab"))
    private static let darkSteel = Color(nsColor: FigureModel.color("#7c7974"))
    private static let rope = Color(nsColor: FigureModel.color("#d8c7a6"))
    private static let twist = Color(nsColor: FigureModel.color("#a48f6a"))

    func draw(in context: inout GraphicsContext) {
        switch prop.tool {
        case .ladder: ladder(in: &context)
        case .grapnel: grapnel(in: &context)
        }
    }

    /// A box on the screen — its left, its bottom, its size — filled in the window, its edges on half points.
    private func fill(_ context: inout GraphicsContext, x: CGFloat, y: CGFloat, width: CGFloat, height: CGFloat, _ color: Color) {
        guard width > 0, height > 0 else { return }
        func snap(_ value: CGFloat) -> CGFloat { (value * 2).rounded() / 2 }
        let left = snap(x - frame.minX), right = snap(x + width - frame.minX)
        let top = snap(frame.maxY - y - height), bottom = snap(frame.maxY - y)
        context.fill(Path(CGRect(x: left, y: top, width: max(right - left, 0.5), height: max(bottom - top, 0.5))), with: .color(color))
    }

    /// Two copper rails and cream rungs, growing from the floor up as it is stood; down and gone when taken away.
    private func ladder(in context: inout GraphicsContext) {
        let p = pixel, middle = prop.middle(side: side)
        let slide = CGFloat(prop.away) * side * 0.25
        let ground = prop.ground(side: side) - slide
        let top = ground + (prop.edge(side: side) + side * 0.2 - prop.ground(side: side)) * CGFloat(prop.up)
        guard top - ground > 2 * p else { return }
        context.opacity = 1 - prop.away
        let half = side * 0.2, rail = 2.4 * p
        var rung = ground + side * 0.1
        while rung < top - 2 * p {
            fill(&context, x: middle - half, y: rung, width: 2 * half, height: 1.7 * p, Self.cream)
            fill(&context, x: middle - half, y: rung - 0.8 * p, width: 2 * half, height: 0.8 * p, Self.shade)
            rung += side * 0.11
        }
        for at in [middle - half - rail / 2, middle + half - rail / 2] {
            fill(&context, x: at, y: ground, width: rail, height: top - ground, Self.copper)
            fill(&context, x: at + rail * 0.6, y: ground, width: rail * 0.4, height: top - ground, Self.darkCopper)
            // A dark shoe on the floor, a steel cap on top.
            fill(&context, x: at - 0.6 * p, y: ground, width: rail + 1.2 * p, height: 2.4 * p, Self.brown)
            fill(&context, x: at, y: top - 1.6 * p, width: rail, height: 1.6 * p, Self.steel)
        }
    }

    /// The hook — whirled round the hand, flying, caught on the edge — and its rope: from the hand while it is thrown,
    /// down to the floor once it has caught, pulled up after the climb.
    private func grapnel(in context: inout GraphicsContext) {
        let p = pixel, hook = prop.hook(side: side), hand = prop.hand(side: side)
        let caught = prop.whirl == nil && prop.up >= 1
        context.opacity = 1 - CompanionRide.ramp(prop.away, 0.6, 1)
        if caught {
            // Taut from the hook to the floor, shaken by a tug; its end goes up when it is pulled in.
            let ground = prop.ground(side: side)
            let bottom = ground + (hook.y - ground) * CGFloat(prop.away)
            let x = hook.x + CGFloat(prop.tug) * 1.5 * p
            fill(&context, x: x - 1.3 * p, y: bottom, width: 2.6 * p, height: hook.y - bottom, Self.rope)
            var mark = hook.y - 3 * p, left = true
            while mark > bottom {
                fill(&context, x: x - 1.3 * p + (left ? 0 : 1.3 * p), y: mark, width: 1.3 * p, height: 1.3 * p, Self.twist)
                mark -= 4 * p
                left.toggle()
            }
        } else {
            // From the hand to the hook, sagging on its way; the rest of it coiled by its feet.
            let sag = prop.whirl == nil ? side * 0.1 * CGFloat(1 - prop.up) : 0
            let control = CGPoint(x: (hand.x + hook.x) / 2, y: (hand.y + hook.y) / 2 - sag)
            let steps = max(Int(hypot(hook.x - hand.x, hook.y - hand.y) / (1.5 * p)), 1)
            for step in 0...steps {
                let k = CGFloat(step) / CGFloat(steps)
                let x = (1 - k) * (1 - k) * hand.x + 2 * k * (1 - k) * control.x + k * k * hook.x
                let y = (1 - k) * (1 - k) * hand.y + 2 * k * (1 - k) * control.y + k * k * hook.y
                fill(&context, x: x - 1.3 * p, y: y - 1.3 * p, width: 2.6 * p, height: 2.6 * p, step % 3 == 2 ? Self.twist : Self.rope)
            }
            let ground = prop.ground(side: side), coil = hand.x + (prop.toward < 0 ? -1 : 1) * side * 0.12
            for turn in 0..<3 {
                fill(&context, x: coil - (4 - CGFloat(turn)) * p, y: ground + CGFloat(turn) * 2 * p, width: (8 - 2 * CGFloat(turn)) * p, height: 2 * p,
                     turn == 1 ? Self.twist : Self.rope)
            }
        }
        // The hook: a ring for the rope, a shank, and a claw to each side it can catch on.
        fill(&context, x: hook.x - 2.2 * p, y: hook.y - 2.2 * p, width: 4.4 * p, height: 4.4 * p, Self.darkSteel)
        fill(&context, x: hook.x - 1.5 * p, y: hook.y + 2.2 * p, width: 3 * p, height: 6.8 * p, Self.steel)
        let sides: [CGFloat] = prop.toward == 0 ? [-1, 1] : [prop.toward]
        let span = prop.toward == 0 ? 8 * p : side * 0.12 + 5 * p
        for way in sides {
            let end = hook.x + way * span
            fill(&context, x: min(hook.x, end), y: hook.y + 6 * p, width: abs(end - hook.x), height: 3 * p, Self.steel)
            fill(&context, x: way > 0 ? end - 3 * p : end, y: hook.y - 2 * p, width: 3 * p, height: 11 * p, Self.darkSteel)
        }
    }
}
