import AppKit
import SceneKit

/// «Искра», Lumen's 3D figure (SPEC-companion §6): a graphite capsule hovering over a light, its body and head apart
/// with a light at the waist, a wrap-round visor with two eyes, two hands hovering beside it. Built once from SceneKit's
/// shapes and turned surfaces; a `FigurePose` moves it and lights it in the mood's colour. Nothing here runs by itself:
/// the view draws a frame when the pose changes.
@MainActor
final class SparkModel: FigureModel {
    init() {
        super.init(middle: 0.66, rest: 0.05, lift: 1)
        let graphite = Self.material("#626973", metal: 0.6, rough: 0.4)
        let satin = Self.material("#4a5058", metal: 0.5, rough: 0.56)
        let dark = Self.material("#24272b", metal: 0.35, rough: 0.5)
        let titanium = Self.material("#a3aab3", metal: 1, rough: 0.32)
        let glass = Self.material("#05070a", metal: 0, rough: 0.06)

        // The head turns around the waist; the eyes close towards their middle.
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.66, 0))
        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(0, 0.925, 0.41))

        // The shell: the lower half satin, the head gloss, a dark core with a light between them.
        let lower = Self.span(0, Self.t(0.64), 30)
        let upper = Self.span(Self.t(0.68), .pi, 30)
        body.add(Self.lathe(lower + [lower[lower.count - 1], CGPoint(x: lower[lower.count - 1].x - 0.03, y: 0.64)], segments: 72), satin)
        headParts.add(Self.lathe([CGPoint(x: upper[0].x - 0.03, y: 0.68), upper[0]] + upper, segments: 72), graphite)
        body.add(Self.lathe(Self.cylinder(radius: 0.445, height: 0.06), segments: 64), dark, at: SCNVector3(0, 0.66, 0))
        body.add(SCNTorus(ringRadius: 0.447, pipeRadius: 0.005), glow, at: SCNVector3(0, 0.66, 0))
        for y in [0.4, 0.22] { body.add(SCNTorus(ringRadius: Self.r(Self.t(y)) + 0.001, pipeRadius: 0.004), dark, at: SCNVector3(0, y, 0)) }
        headParts.add(SCNTorus(ringRadius: Self.r(Self.t(1.08)) + 0.001, pipeRadius: 0.004), dark, at: SCNVector3(0, 1.08, 0))

        // The chest: a small grille with three lights.
        let chest = Self.r(Self.t(0.45))
        body.add(SCNBox(width: 0.13, height: 0.05, length: 0.02, chamferRadius: 0.01), dark, at: SCNVector3(0, 0.45, chest - 0.004))
        for x in [-0.032, 0, 0.032] { body.add(SCNSphere(radius: 0.009), glow, at: SCNVector3(x, 0.45, chest + 0.008)) }

        // The thruster under it.
        body.add(SCNTorus(ringRadius: 0.13, pipeRadius: 0.018), titanium, at: SCNVector3(0, 0.025, 0))
        body.add(Self.lathe(Self.cylinder(radius: 0.11, height: 0.012), segments: 48), glow, at: SCNVector3(0, 0.016, 0))

        // The visor round the front of the head, and the two eyes in it.
        let t0 = Self.t(0.84), t1 = Self.t(1.015)
        let band = Self.span(t0, t1, 10, out: 0.012)
        let visor = [CGPoint(x: Self.r(t0) - 0.006, y: 0.84), band[0]] + band + [band[band.count - 1], CGPoint(x: Self.r(t1) - 0.006, y: 1.015)]
        headParts.add(Self.lathe(visor, segments: 60, from: .pi / 2 - 1.25, to: .pi / 2 + 1.25), glass)
        let eye = [CGPoint(x: Self.r(Self.t(0.9)) + 0.017, y: 0.9), CGPoint(x: Self.r(Self.t(0.95)) + 0.017, y: 0.95)]
        for (from, to) in [(CGFloat.pi / 2 - 0.4, CGFloat.pi / 2 - 0.13), (.pi / 2 + 0.13, .pi / 2 + 0.4)] {
            eyeParts.add(Self.lathe(eye, segments: 16, from: from, to: to), eyeLight)
        }

        // Sensors at the sides and on top.
        for side in [-1.0, 1.0] {
            let x = side * (Self.r(Self.t(0.93)) + 0.004)
            headParts.add(Self.lathe(Self.cylinder(radius: 0.062, height: 0.03), segments: 32), dark, at: SCNVector3(x, 0.93, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            headParts.add(SCNTorus(ringRadius: 0.058, pipeRadius: 0.008), titanium, at: SCNVector3(x + side * 0.016, 0.93, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            headParts.add(SCNSphere(radius: 0.018), glass, at: SCNVector3(x + side * 0.018, 0.93, 0))
        }
        headParts.add(SCNTorus(ringRadius: 0.088, pipeRadius: 0.008), titanium, at: SCNVector3(0, 1.197, 0))
        headParts.add(SCNSphere(radius: 1), glass, at: SCNVector3(0, 1.2, 0), scale: SCNVector3(0.07, 0.025, 0.07))

        // The hands: hovering beside it, a titanium band and a light each.
        for side in [-1.0, 1.0] {
            let hand = SCNNode()
            hand.position = SCNVector3(side * 0.63, 0.58, 0.04)
            hand.eulerAngles = SCNVector3(0, 0, -side * 0.22)
            hands.addChildNode(hand)
            hand.add(SCNSphere(radius: 1), graphite, scale: SCNVector3(0.1, 0.18, 0.1))
            hand.add(SCNTorus(ringRadius: 0.101, pipeRadius: 0.006), titanium)
            hand.add(SCNBox(width: 0.014, height: 0.09, length: 0.01, chamferRadius: 0.005), glow, at: SCNVector3(0, 0.06, 0.1))
        }
    }

    // MARK: - Shapes

    /// The capsule's outline: radius and height at an angle from its bottom (0) to its top (π), wider below.
    private static func r(_ t: CGFloat) -> CGFloat { 0.47 * sin(t) * (1 + 0.07 * cos(t)) }
    private static func y(_ t: CGFloat) -> CGFloat { 0.62 - cos(t) * 0.6 }
    private static func t(_ y: CGFloat) -> CGFloat { acos((0.62 - y) / 0.6) }
    private static func span(_ from: CGFloat, _ to: CGFloat, _ steps: Int, out: CGFloat = 0) -> [CGPoint] {
        (0...steps).map { let t = from + (to - from) * CGFloat($0) / CGFloat(steps); return CGPoint(x: r(t) + out, y: y(t)) }
    }
}
