import AppKit
import SceneKit
import simd

/// One of Lumen's 3D figures (SPEC-companion §6): a scene built once from SceneKit's shapes and turned surfaces, which a
/// `FigurePose` moves and lights in the mood's colour. The figure puts its parts under `body`, `head`, `eyes`, `hands`
/// and its arms (`arm(_:at:)`); this class moves them, lights the scene and holds the camera. Nothing here runs by
/// itself: the view draws a frame when the pose changes.
@MainActor
class FigureModel {
    let scene = SCNScene()
    let camera = SCNNode()

    let body = SCNNode()
    let head = SCNNode()
    let eyes = SCNNode()
    /// Moved up and down as a whole: «Искра»'s hovering hands.
    let hands = SCNNode()
    /// The arms of the figures that have them: each turns out from its shoulder as the hands lift.
    private var arms: [(node: SCNNode, side: CGFloat, rest: CGFloat, parts: SCNNode, forearm: SCNNode?)] = []
    /// How far the elbows are bent at rest: an arm never hangs like a stick.
    static let restBend: CGFloat = 0.14
    /// The laptop it works on (SPEC-companion-life §5): on its knees while it sits and types, put away when it gets up.
    private var laptop: SCNNode?
    /// The legs of the figures that stand on them: each swings forward and back from its hip.
    private var legs: [(node: SCNNode, side: CGFloat)] = []
    /// How high its hips are: how far it comes down to sit.
    private var hip: CGFloat = 0
    /// Parts a figure moves on its own in an action (antennas, headphones, a tray): turned by `FigurePose.extra`.
    private var extras: [(node: SCNNode, axis: SCNVector3)] = []
    /// The lights in the mood's colour.
    let glow = FigureModel.light()
    /// The eyes apart: they also blink, close and flicker while it speaks.
    let eyeLight = FigureModel.light()

    /// Where the body rests and how much of the pose's hover it takes: «Искра» floats, the robots stand on their feet
    /// and only bob and hop.
    private let rest: CGFloat
    private let lift: CGFloat

    /// - Parameters:
    ///   - middle: the height the camera looks at.
    ///   - rest: the body's height at the pose's resting hover (0.05).
    ///   - lift: how much of the hover's movement the body takes.
    ///   - environment: how strongly the studio shows in the surfaces: more for the white robots.
    init(middle: CGFloat, rest: CGFloat = 0, lift: CGFloat = 0.5, environment: CGFloat = 1.1) {
        self.rest = rest
        self.lift = lift
        scene.rootNode.addChildNode(body)
        body.addChildNode(hands)
        lightUp(middle: middle, environment: environment)
    }

    /// Hangs `node` under `parent`, turning round `point` (in the parent's coordinates), and gives the node to put its
    /// parts in — also in the parent's coordinates, so every part of a figure is placed in the body's.
    @discardableResult
    func hinge(_ node: SCNNode, in parent: SCNNode, at point: SCNVector3) -> SCNNode {
        let joint = SCNNode()
        joint.position = point
        parent.addChildNode(joint)
        joint.addChildNode(node)
        let parts = SCNNode()
        parts.position = SCNVector3(-point.x, -point.y, -point.z)
        node.addChildNode(parts)
        return parts
    }

    /// An arm turning round its shoulder: `side` is -1 for the left (the viewer's), 1 for the right; `rest` is its
    /// turn at rest, outwards positive. Gives the node to put its parts in, in the body's coordinates.
    func arm(side: CGFloat, at shoulder: SCNVector3, rest: CGFloat = 0) -> SCNNode {
        let node = SCNNode()
        let parts = hinge(node, in: body, at: shoulder)
        arms.append((node, side, rest, parts, nil))
        node.eulerAngles = SCNVector3(0, 0, side * rest)
        return parts
    }

    /// The forearm of the arm on that side, bending at its elbow (`FigurePose.leftBend` / `rightBend`): the hand comes
    /// forward and up as it bends. Gives the node to put the forearm and the hand in, in the body's coordinates.
    func forearm(side: CGFloat, at elbow: SCNVector3) -> SCNNode {
        guard let index = arms.firstIndex(where: { $0.side == side }) else { return body }
        let node = SCNNode()
        let parts = hinge(node, in: arms[index].parts, at: elbow)
        arms[index].forearm = node
        node.eulerAngles = SCNVector3(-Self.restBend, 0, 0)
        return parts
    }

    /// Whether its arms bend at the elbow.
    var bendsArms: Bool { arms.contains { $0.forearm != nil } }

    /// A leg swinging from its hip: `side` -1 for the viewer's left. Gives the node to put its parts in, in the body's
    /// coordinates.
    func leg(side: CGFloat, at hip: SCNVector3) -> SCNNode {
        let node = SCNNode()
        let parts = hinge(node, in: body, at: hip)
        legs.append((node, side))
        self.hip = max(self.hip, CGFloat(hip.y))
        return parts
    }

    /// A part of the figure's own that `FigurePose.extra` turns round `axis` (radians per unit), from `point` in `parent`.
    func extra(in parent: SCNNode, at point: SCNVector3, axis: SCNVector3) -> SCNNode {
        let node = SCNNode()
        let parts = hinge(node, in: parent, at: point)
        extras.append((node, axis))
        return parts
    }

    /// The pose shown now: the same pose again changes nothing, so SceneKit has no frame to draw.
    private var shown: FigurePose?

    /// Moves and lights it. The lights' colour and strength are set only when they change: setting a material's
    /// contents, even to the same colour, makes SceneKit prepare the material again.
    func apply(_ pose: FigurePose) {
        guard pose != shown else { return }
        defer { shown = pose }
        // Sitting, it comes down by its legs' length and they hang forward over the edge.
        body.position = SCNVector3(pose.dx, rest + (pose.hover - 0.05) * lift + pose.jump - pose.sit * hip * 0.9, pose.dz)
        body.eulerAngles = SCNVector3(pose.lean, pose.bodyYaw, pose.roll)
        // Squashed from the feet: as tall as `squash`, as wide as it keeps the volume.
        let wide = 1 / max(0.3, pose.squash).squareRoot()
        body.scale = SCNVector3(wide, pose.squash, wide)
        head.eulerAngles = SCNVector3(pose.headPitch, pose.headYaw, pose.roll * 0.5 + pose.headRoll)
        eyes.scale = SCNVector3(1, max(0.08, pose.eyeOpen), 1)
        hands.position = SCNVector3(0, pose.handLift, 0)
        // Lifted hands open the arms; lowered ones bring them in only a little, clear of the body. An action raises
        // each arm out and swings it forward on its own.
        for arm in arms {
            let left = arm.side < 0
            let raise = left ? pose.leftRaise : pose.rightRaise, swing = left ? pose.leftSwing : pose.rightSwing
            arm.node.eulerAngles = SCNVector3(-swing, 0, arm.side * (arm.rest + max(-0.01, pose.handLift) * 7 + raise))
            arm.forearm?.eulerAngles = SCNVector3(-(Self.restBend + max(0, left ? pose.leftBend : pose.rightBend)), 0, 0)
        }
        if pose.laptop != (shown?.laptop ?? 0) { show(laptop: pose.laptop) }
        for leg in legs { leg.node.eulerAngles = SCNVector3(-(leg.side < 0 ? pose.leftLeg : pose.rightLeg) - 1.45 * pose.sit, 0, 0) }
        for part in extras {
            part.node.eulerAngles = SCNVector3(part.axis.x * pose.extra, part.axis.y * pose.extra, part.axis.z * pose.extra)
        }
        if pose.color != shown?.color {
            let dim = pose.color.blended(withFraction: 0.75, of: .black) ?? pose.color
            for material in [glow, eyeLight] {
                material.emission.contents = pose.color
                material.diffuse.contents = dim
            }
        }
        if pose.glow != shown?.glow { glow.emission.intensity = pose.glow }
        if pose.sign != shown?.sign || pose.color != shown?.color { show(sign: pose.sign, color: pose.color) }
        let eyeStrength = pose.glow * pose.eyeGlow
        if eyeStrength != shown.map({ $0.glow * $0.eyeGlow }) { eyeLight.emission.intensity = eyeStrength }
    }

    /// The laptop on its knees, opened by `amount`: built the first time it is needed, hidden when put away.
    private func show(laptop amount: CGFloat) {
        guard amount > 0.01 else {
            laptop?.isHidden = true
            return
        }
        let node = laptop ?? makeLaptop()
        laptop = node
        node.isHidden = false
        node.scale = SCNVector3(amount, amount, amount)
    }

    /// A small dark laptop seen from behind its lid, a light of the mood on the lid: it lies on the knees of a figure
    /// that sits, in front of one that has no legs.
    private func makeLaptop() -> SCNNode {
        let node = SCNNode()
        let seat = hip > 0 ? hip + 0.065 : 0.3
        node.position = SCNVector3(0, seat, hip > 0 ? 0.3 : 0.34)
        let shell = Self.material("#22262d", metal: 0.6, rough: 0.4), keys = Self.material("#3a4049", metal: 0.2, rough: 0.6)
        node.add(SCNBox(width: 0.34, height: 0.022, length: 0.22, chamferRadius: 0.008), shell)
        node.add(SCNBox(width: 0.28, height: 0.004, length: 0.12, chamferRadius: 0), keys, at: SCNVector3(0, 0.012, -0.02))
        // The lid stands at the far edge, leaning away from it; its back is to us.
        let lid = SCNNode()
        lid.position = SCNVector3(0, 0.011, 0.105)
        lid.eulerAngles = SCNVector3(0.3, 0, 0)
        lid.add(SCNBox(width: 0.34, height: 0.2, length: 0.016, chamferRadius: 0.008), shell, at: SCNVector3(0, 0.1, 0))
        lid.add(SCNBox(width: 0.3, height: 0.165, length: 0.004, chamferRadius: 0), glow, at: SCNVector3(0, 0.1, -0.009))
        lid.add(SCNCylinder(radius: 0.022, height: 0.004), glow, at: SCNVector3(0, 0.1, 0.009), turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        node.addChildNode(lid)
        body.addChildNode(node)
        return node
    }

    /// The figure's screen given to a sign by `amount`; only «Ретро» has one.
    func show(sign amount: CGFloat, color: NSColor) {}

    // MARK: - Light and camera

    private func lightUp(middle: CGFloat, environment: CGFloat) {
        scene.lightingEnvironment.contents = Self.studio()
        scene.lightingEnvironment.intensity = environment
        for (direction, color, intensity) in [
            (SCNVector3(-0.55, 1, 0.65), NSColor(white: 1, alpha: 1), 900.0),
            (SCNVector3(0.9, 0.35, 0.5), NSColor(red: 0.75, green: 0.82, blue: 1, alpha: 1), 220),
            (SCNVector3(0.3, 0.6, -1), NSColor(red: 0.85, green: 0.9, blue: 1, alpha: 1), 750),
        ] {
            let light = SCNLight()
            light.type = .directional
            light.color = color
            light.intensity = intensity
            let node = SCNNode()
            node.light = light
            node.position = direction
            node.look(at: SCNVector3Zero)
            scene.rootNode.addChildNode(node)
        }
        let lens = SCNCamera()
        lens.fieldOfView = 22
        lens.zNear = 0.5
        lens.zFar = 20
        lens.wantsHDR = true
        lens.bloomIntensity = 0.9
        lens.bloomThreshold = 0.75
        lens.bloomBlurRadius = 5
        lens.wantsExposureAdaptation = false
        camera.camera = lens
        let distance: CGFloat = 4.9, pitch: CGFloat = 0.1
        camera.position = SCNVector3(0, middle + distance * sin(pitch), distance * cos(pitch))
        camera.look(at: SCNVector3(0, middle, 0))
        scene.rootNode.addChildNode(camera)
    }

    /// A small studio for the reflections: a dark floor, a grey sky, two softboxes and a strip.
    private static func studio() -> CGImage? {
        let width = 256, height = 128
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        let colors = [CGColor(gray: 0.02, alpha: 1), CGColor(gray: 0.1, alpha: 1), CGColor(gray: 0.32, alpha: 1)] as CFArray
        if let gradient = CGGradient(colorsSpace: space, colors: colors, locations: [0, 0.5, 1]) {
            context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 0, y: height), options: [])
        }
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.addPath(CGPath(roundedRect: CGRect(x: 70, y: 80, width: 34, height: 26), cornerWidth: 6, cornerHeight: 6, transform: nil))
        context.fillPath()
        context.setFillColor(CGColor(red: 0.8, green: 0.88, blue: 1, alpha: 1))
        context.addPath(CGPath(roundedRect: CGRect(x: 182, y: 66, width: 14, height: 40), cornerWidth: 4, cornerHeight: 4, transform: nil))
        context.fillPath()
        context.setFillColor(CGColor(gray: 0.55, alpha: 1))
        context.fill(CGRect(x: 0, y: 70, width: width, height: 3))
        return context.makeImage()
    }

    // MARK: - Shapes

    /// A cylinder's outline with a small bevel, standing on the middle.
    static func cylinder(radius: CGFloat, height: CGFloat, bevel: CGFloat = 0.004) -> [CGPoint] {
        let h = height / 2
        return [CGPoint(x: 0, y: -h), CGPoint(x: radius - bevel, y: -h), CGPoint(x: radius, y: -h + bevel),
                CGPoint(x: radius, y: h - bevel), CGPoint(x: radius - bevel, y: h), CGPoint(x: 0, y: h)]
    }

    /// An outline through the given (radius, height) points, closed on the axis at both ends and smoothed: a body, a
    /// leg or a shoe turned round its axis.
    static func round(_ points: [CGPoint], steps: Int = 6) -> [CGPoint] {
        guard points.count > 1 else { return points }
        var outline: [CGPoint] = [CGPoint(x: 0, y: points[0].y)]
        // A Catmull-Rom curve through the points, so the profile has no corners.
        for index in 0..<(points.count - 1) {
            let p0 = points[max(0, index - 1)], p1 = points[index], p2 = points[index + 1], p3 = points[min(points.count - 1, index + 2)]
            for step in 0..<steps {
                let t = CGFloat(step) / CGFloat(steps), t2 = t * t, t3 = t2 * t
                func mix(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) -> CGFloat {
                    0.5 * (2 * b + (c - a) * t + (2 * a - 5 * b + 4 * c - d) * t2 + (3 * b - a - 3 * c + d) * t3)
                }
                outline.append(CGPoint(x: mix(p0.x, p1.x, p2.x, p3.x), y: mix(p0.y, p1.y, p2.y, p3.y)))
            }
        }
        outline.append(points[points.count - 1])
        outline.append(CGPoint(x: 0, y: points[points.count - 1].y))
        return outline
    }

    /// An outline (radius, height) turned round the vertical axis, from one angle to another (front is π/2). Repeating
    /// a point makes a sharp edge there; otherwise the normals are smooth.
    static func lathe(_ outline: [CGPoint], segments: Int, from start: CGFloat = 0, to end: CGFloat = 2 * .pi) -> SCNGeometry {
        let count = outline.count
        let edges: [CGPoint?] = (0..<(count - 1)).map { index in
            let dr = outline[index + 1].x - outline[index].x, dy = outline[index + 1].y - outline[index].y
            let length = hypot(dr, dy)
            return length < 1e-6 ? nil : CGPoint(x: dy / length, y: -dr / length)
        }
        let normals: [CGPoint] = (0..<count).map { index in
            var sum = CGPoint.zero
            for edge in [index > 0 ? edges[index - 1] : nil, index < count - 1 ? edges[index] : nil].compactMap({ $0 }) {
                sum.x += edge.x
                sum.y += edge.y
            }
            let length = hypot(sum.x, sum.y)
            return length > 0 ? CGPoint(x: sum.x / length, y: sum.y / length) : CGPoint(x: 0, y: 1)
        }
        var vertices: [SCNVector3] = [], vertexNormals: [SCNVector3] = [], indices: [UInt32] = []
        for step in 0...segments {
            let angle = start + (end - start) * CGFloat(step) / CGFloat(segments)
            let c = cos(angle), s = sin(angle)
            for index in 0..<count {
                vertices.append(SCNVector3(outline[index].x * c, outline[index].y, outline[index].x * s))
                vertexNormals.append(SCNVector3(normals[index].x * c, normals[index].y, normals[index].x * s))
            }
        }
        for step in 0..<segments {
            for index in 0..<(count - 1) {
                let a = UInt32(step * count + index), b = a + UInt32(count)
                indices += [a, a + 1, b, a + 1, b + 1, b]
            }
        }
        return SCNGeometry(sources: [SCNGeometrySource(vertices: vertices), SCNGeometrySource(normals: vertexNormals)],
                           elements: [SCNGeometryElement(indices: indices, primitiveType: .triangles)])
    }

    static func material(_ hex: String, metal: CGFloat, rough: CGFloat, coat: CGFloat = 0) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = color(hex)
        material.metalness.contents = metal
        material.roughness.contents = rough
        if coat > 0 {
            material.clearCoat.contents = coat
            material.clearCoatRoughness.contents = 0.08
        }
        material.isDoubleSided = true
        return material
    }

    /// A light of a fixed colour: the robots' own accents that do not follow the mood.
    static func lamp(_ hex: String, strength: CGFloat = 1) -> SCNMaterial {
        let material = material("#000000", metal: 0, rough: 0.5)
        material.diffuse.contents = color(hex).blended(withFraction: 0.6, of: .black)
        material.emission.contents = color(hex)
        material.emission.intensity = strength
        return material
    }

    static func light() -> SCNMaterial {
        let material = material("#000000", metal: 0, rough: 0.5)
        material.emission.contents = NSColor.white
        return material
    }

    nonisolated static func color(_ hex: String) -> NSColor {
        let value = Int(hex.dropFirst(), radix: 16) ?? 0
        return NSColor(srgbRed: CGFloat(value >> 16 & 255) / 255, green: CGFloat(value >> 8 & 255) / 255,
                       blue: CGFloat(value & 255) / 255, alpha: 1)
    }
}

/// How a 3D figure stands and shines in one frame: lengths in its own units (it is about 1.2 tall), angles in radians.
struct FigurePose: Equatable {
    var dx: CGFloat = 0
    var hover: CGFloat = 0.05
    var bodyYaw: CGFloat = 0
    var roll: CGFloat = 0
    var headYaw: CGFloat = 0
    /// Positive nods it down.
    var headPitch: CGFloat = 0
    var eyeOpen: CGFloat = 1
    /// «Искра»'s hands rise by this; the robots' arms open by it.
    var handLift: CGFloat = 0
    /// The lights' strength: 1 — as at work.
    var glow: CGFloat = 1
    /// The eyes against the other lights (they flicker while it speaks).
    var eyeGlow: CGFloat = 1
    var color: NSColor = FigureModel.color("#4C9BFF")

    // The skeleton's own moves, set by an action (SPEC-companion-life §3); all at rest by default.
    /// Up from where it stands, apart from the hover: a jump.
    var jump: CGFloat = 0
    /// Towards the viewer: keeps its middle in place while it turns over.
    var dz: CGFloat = 0
    /// Its height against its own: below 1 squashed (a crouch, a landing), above 1 stretched.
    var squash: CGFloat = 1
    /// Forward (positive) or back from the feet: a bow, a knock, a lean in.
    var lean: CGFloat = 0
    /// The head tilted to a side.
    var headRoll: CGFloat = 0
    /// Each arm out from its rest (up when large) and forward from it; the viewer's left and right.
    var leftRaise: CGFloat = 0
    var rightRaise: CGFloat = 0
    var leftSwing: CGFloat = 0
    var rightSwing: CGFloat = 0
    /// Each elbow bent from its rest: the forearm forward and up (the figures whose arms have an elbow).
    var leftBend: CGFloat = 0
    var rightBend: CGFloat = 0
    /// Each leg forward from its hip.
    var leftLeg: CGFloat = 0
    var rightLeg: CGFloat = 0
    /// The figure's own part (`FigureModel.extra`): antennas, headphones, a tray.
    var extra: CGFloat = 0
    /// Sitting, 0…1: the body down by the legs' length, the legs forward over the edge.
    var sit: CGFloat = 0
    /// «Ретро»'s screen given to a sign, 0…1 (`FigureSign`): the face goes dark under it.
    var sign: CGFloat = 0
    /// The laptop on its knees, 0…1: out and open while it sits and types.
    var laptop: CGFloat = 0
}

extension SCNNode {
    func add(_ geometry: SCNGeometry, _ material: SCNMaterial, at position: SCNVector3 = SCNVector3Zero,
             turn: SCNVector3 = SCNVector3Zero, scale: SCNVector3 = SCNVector3(1, 1, 1)) {
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.position = position
        node.eulerAngles = turn
        node.scale = scale
        addChildNode(node)
    }

    /// A round rod from one point to another, with round ends: a claw, a finger, a lace, a smile.
    func rod(from a: SCNVector3, to b: SCNVector3, radius: CGFloat, _ material: SCNMaterial) {
        let start = SIMD3<Float>(Float(a.x), Float(a.y), Float(a.z)), end = SIMD3<Float>(Float(b.x), Float(b.y), Float(b.z))
        let length = simd_length(end - start)
        guard length > 1e-5 else { return }
        let capsule = SCNCapsule(capRadius: radius, height: CGFloat(length) + 2 * radius)
        capsule.materials = [material]
        let node = SCNNode(geometry: capsule)
        node.simdPosition = (start + end) / 2
        node.simdOrientation = simd_quatf(from: SIMD3<Float>(0, 1, 0), to: simd_normalize(end - start))
        addChildNode(node)
    }

    /// Rods through several points, joined smoothly.
    func strand(_ points: [SCNVector3], radius: CGFloat, _ material: SCNMaterial) {
        for index in 0..<max(0, points.count - 1) { rod(from: points[index], to: points[index + 1], radius: radius, material) }
    }
}
