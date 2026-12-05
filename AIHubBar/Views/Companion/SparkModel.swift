import AppKit
import SceneKit

/// «Искра», Lumen's 3D figure (SPEC-companion §6): a graphite capsule hovering over a light, its body and head apart
/// with a light at the waist, a wrap-round visor with two eyes, two hands hovering beside it. Built once from SceneKit's
/// shapes and turned surfaces; a `SparkPose` moves it and lights it in the mood's colour. Nothing here runs by itself:
/// the view draws a frame when the pose changes.
@MainActor
final class SparkModel {
    let scene = SCNScene()
    let camera = SCNNode()

    private let body = SCNNode()
    private let head = SCNNode()
    private let eyes = SCNNode()
    private let hands = SCNNode()
    /// The lights in the mood's colour: the waist, the chest, the hands, the thruster.
    private let glow = SparkModel.light()
    /// The eyes apart: they also blink, close and flicker while it speaks.
    private let eyeLight = SparkModel.light()

    /// Where the camera looks: the middle of the figure, above the floor it hovers over.
    static let middle: CGFloat = 0.66

    init() {
        let graphite = Self.material("#626973", metal: 0.6, rough: 0.4)
        let satin = Self.material("#4a5058", metal: 0.5, rough: 0.56)
        let dark = Self.material("#24272b", metal: 0.35, rough: 0.5)
        let titanium = Self.material("#a3aab3", metal: 1, rough: 0.32)
        let glass = Self.material("#05070a", metal: 0, rough: 0.06)

        scene.rootNode.addChildNode(body)
        // The head turns around the waist: its parts are placed in the body's coordinates under a pivot there.
        let neck = SCNNode()
        neck.position = SCNVector3(0, 0.66, 0)
        body.addChildNode(neck)
        neck.addChildNode(head)
        let headParts = SCNNode()
        headParts.position = SCNVector3(0, -0.66, 0)
        head.addChildNode(headParts)
        let eyePivot = SCNNode()
        eyePivot.position = SCNVector3(0, 0.925, 0.41)
        headParts.addChildNode(eyePivot)
        eyePivot.addChildNode(eyes)
        let eyeParts = SCNNode()
        eyeParts.position = SCNVector3(0, -0.925, -0.41)
        eyes.addChildNode(eyeParts)
        body.addChildNode(hands)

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

        lightUp()
    }

    /// The pose shown now: the same pose again changes nothing, so SceneKit has no frame to draw.
    private var shown: SparkPose?

    /// Moves and lights it. The lights' colour and strength are set only when they change: setting a material's
    /// contents, even to the same colour, makes SceneKit prepare the material again.
    func apply(_ pose: SparkPose) {
        guard pose != shown else { return }
        defer { shown = pose }
        body.position = SCNVector3(pose.dx, pose.hover, 0)
        body.eulerAngles = SCNVector3(0, pose.bodyYaw, pose.roll)
        head.eulerAngles = SCNVector3(pose.headPitch, pose.headYaw, pose.roll * 0.5)
        eyes.scale = SCNVector3(1, max(0.08, pose.eyeOpen), 1)
        hands.position = SCNVector3(0, pose.handLift, 0)
        if pose.color != shown?.color {
            let dim = pose.color.blended(withFraction: 0.75, of: .black) ?? pose.color
            for material in [glow, eyeLight] {
                material.emission.contents = pose.color
                material.diffuse.contents = dim
            }
        }
        if pose.glow != shown?.glow { glow.emission.intensity = pose.glow }
        let eyeStrength = pose.glow * pose.eyeGlow
        if eyeStrength != shown.map({ $0.glow * $0.eyeGlow }) { eyeLight.emission.intensity = eyeStrength }
    }

    // MARK: - Light and camera

    private func lightUp() {
        scene.lightingEnvironment.contents = Self.studio()
        scene.lightingEnvironment.intensity = 1.1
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
        camera.position = SCNVector3(0, Self.middle + distance * sin(pitch), distance * cos(pitch))
        camera.look(at: SCNVector3(0, Self.middle, 0))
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

    /// The capsule's outline: radius and height at an angle from its bottom (0) to its top (π), wider below.
    private static func r(_ t: CGFloat) -> CGFloat { 0.47 * sin(t) * (1 + 0.07 * cos(t)) }
    private static func y(_ t: CGFloat) -> CGFloat { 0.62 - cos(t) * 0.6 }
    private static func t(_ y: CGFloat) -> CGFloat { acos((0.62 - y) / 0.6) }
    private static func span(_ from: CGFloat, _ to: CGFloat, _ steps: Int, out: CGFloat = 0) -> [CGPoint] {
        (0...steps).map { let t = from + (to - from) * CGFloat($0) / CGFloat(steps); return CGPoint(x: r(t) + out, y: y(t)) }
    }

    /// A cylinder's outline with a small bevel, standing on the middle.
    private static func cylinder(radius: CGFloat, height: CGFloat, bevel: CGFloat = 0.004) -> [CGPoint] {
        let h = height / 2
        return [CGPoint(x: 0, y: -h), CGPoint(x: radius - bevel, y: -h), CGPoint(x: radius, y: -h + bevel),
                CGPoint(x: radius, y: h - bevel), CGPoint(x: radius - bevel, y: h), CGPoint(x: 0, y: h)]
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

    private static func material(_ hex: String, metal: CGFloat, rough: CGFloat) -> SCNMaterial {
        let material = SCNMaterial()
        material.lightingModel = .physicallyBased
        material.diffuse.contents = color(hex)
        material.metalness.contents = metal
        material.roughness.contents = rough
        material.isDoubleSided = true
        return material
    }

    private static func light() -> SCNMaterial {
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

/// How «Искра» stands and shines in one frame: lengths in its own units (it is 1.2 tall), angles in radians.
struct SparkPose: Equatable {
    var dx: CGFloat = 0
    var hover: CGFloat = 0.05
    var bodyYaw: CGFloat = 0
    var roll: CGFloat = 0
    var headYaw: CGFloat = 0
    /// Positive nods it down.
    var headPitch: CGFloat = 0
    var eyeOpen: CGFloat = 1
    var handLift: CGFloat = 0
    /// The lights' strength: 1 — as at work.
    var glow: CGFloat = 1
    /// The eyes against the other lights (they flicker while it speaks).
    var eyeGlow: CGFloat = 1
    var color: NSColor = SparkModel.color("#4C9BFF")
}

private extension SCNNode {
    func add(_ geometry: SCNGeometry, _ material: SCNMaterial, at position: SCNVector3 = SCNVector3Zero,
             turn: SCNVector3 = SCNVector3Zero, scale: SCNVector3 = SCNVector3(1, 1, 1)) {
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        node.position = position
        node.eulerAngles = turn
        node.scale = scale
        addChildNode(node)
    }
}
