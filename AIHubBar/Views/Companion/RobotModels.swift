import AppKit
import SceneKit

/// The three white robots among Lumen's 3D figures (SPEC-companion §6), each our own: «Бит», «Скаут» and «Чип». They
/// stand on their feet (the hover is only a bob and a hop), their arms open as the pose lifts its hands, and their eyes
/// and a light or two take the mood's colour; the rest — a tie, an orange core, cyan trim — keeps its own.
private enum Robot {
    /// Glossy white plastic under a clear coat.
    @MainActor static var white: SCNMaterial { FigureModel.material("#eef1f5", metal: 0, rough: 0.3, coat: 0.7) }
    /// The joints and the claws.
    @MainActor static var joint: SCNMaterial { FigureModel.material("#3a4451", metal: 0.35, rough: 0.36) }
    /// The black glass of a visor or a lens.
    @MainActor static var glass: SCNMaterial { FigureModel.material("#04060a", metal: 0, rough: 0.05, coat: 1) }
    /// The small white catch-light in an eye.
    @MainActor static var spark: SCNMaterial { FigureModel.lamp("#ffffff", strength: 0.9) }

    /// A point on a sphere's surface (or `lift` above it) at the given x and y, on its front.
    static func onSphere(_ center: SCNVector3, radius: CGFloat, x: CGFloat, y: CGFloat, lift: CGFloat = 0) -> SCNVector3 {
        let dx = x - center.x, dy = y - center.y
        let z = (max(0, radius * radius - dx * dx - dy * dy)).squareRoot()
        let scale = (radius + lift) / radius
        return SCNVector3(center.x + dx * scale, center.y + dy * scale, center.z + z * scale)
    }

    /// A point on the front of an ellipsoid (a visor) at the given x and y, and how much it turns there to face out.
    static func onVisor(_ center: SCNVector3, _ radii: SCNVector3, x: CGFloat, y: CGFloat) -> (point: SCNVector3, yaw: CGFloat, pitch: CGFloat) {
        let u = (x - center.x) / radii.x, v = (y - center.y) / radii.y
        let w = (max(0, 1 - u * u - v * v)).squareRoot()
        let point = SCNVector3(x, y, center.z + radii.z * w)
        // The normal of the ellipsoid there.
        let nx = u / radii.x, ny = v / radii.y, nz = w / radii.z
        return (point, atan2(nx, nz), -atan2(ny, nz))
    }
}

// MARK: - «Бит»

/// «Бит»: a round white head nearly as big as the rest, a wide black visor with two glowing rings for eyes, dark
/// headphones, a short body with a collar and a blue tie, a light button on the chest, short arms with two claws and
/// short legs.
@MainActor
final class BitModel: FigureModel {
    init() {
        super.init(middle: 0.63, environment: 1.6)
        let white = Robot.white, joint = Robot.joint, glass = Robot.glass
        let tie = Self.material("#2f63b3", metal: 0, rough: 0.55)

        // The head: it turns round the neck; the eyes close towards their middle.
        let center = SCNVector3(0, 0.9, 0)
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.56, 0))
        headParts.add(SCNSphere(radius: 0.36), white, at: center, scale: SCNVector3(1.05, 1, 1))
        let visor = SCNVector3(0, 0.885, 0.19), radii = SCNVector3(0.325, 0.185, 0.21)
        headParts.add(SCNSphere(radius: 1), glass, at: visor, scale: radii)
        headParts.add(SCNSphere(radius: 1), joint, at: SCNVector3(0, 1.245, 0.03), scale: SCNVector3(0.12, 0.035, 0.075))
        for side in [-1.0, 1.0] {
            let x = side * 0.37
            headParts.add(Self.lathe(Self.cylinder(radius: 0.105, height: 0.07, bevel: 0.015), segments: 40), joint,
                          at: SCNVector3(x, 0.9, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            headParts.add(SCNTorus(ringRadius: 0.07, pipeRadius: 0.008), Self.material("#55606e", metal: 0.5, rough: 0.3),
                          at: SCNVector3(x + side * 0.036, 0.9, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
        }
        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(0, 0.885, 0.39))
        for side in [-1.0, 1.0] {
            let spot = Robot.onVisor(visor, radii, x: side * 0.135, y: 0.885)
            let eye = SCNNode()
            eye.position = spot.point
            eye.eulerAngles = SCNVector3(spot.pitch, spot.yaw, 0)
            eyeParts.addChildNode(eye)
            eye.add(SCNTorus(ringRadius: 0.077, pipeRadius: 0.012), eyeLight, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
            eye.add(SCNTorus(ringRadius: 0.053, pipeRadius: 0.006), eyeLight, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
            eye.add(SCNSphere(radius: 0.017), Robot.spark, at: SCNVector3(-0.022, 0.024, 0.01))
        }

        // The neck and the body.
        body.add(Self.lathe(Self.cylinder(radius: 0.075, height: 0.08), segments: 32), joint, at: SCNVector3(0, 0.545, 0))
        let torso = Self.round([CGPoint(x: 0.19, y: 0.19), CGPoint(x: 0.25, y: 0.26), CGPoint(x: 0.265, y: 0.37),
                                CGPoint(x: 0.24, y: 0.47), CGPoint(x: 0.15, y: 0.535)])
        body.add(Self.lathe(torso, segments: 64), white, scale: SCNVector3(1, 1, 0.86))

        // The collar and the tie down the front.
        for side in [-1.0, 1.0] {
            body.add(SCNBox(width: 0.085, height: 0.032, length: 0.012, chamferRadius: 0.008), white,
                     at: SCNVector3(side * 0.045, 0.5, 0.185), turn: SCNVector3(-0.55, 0, -side * 0.55))
        }
        let knot = NSBezierPath()
        knot.move(to: NSPoint(x: -0.028, y: 0))
        knot.line(to: NSPoint(x: 0.028, y: 0))
        knot.line(to: NSPoint(x: 0.019, y: -0.038))
        knot.line(to: NSPoint(x: -0.019, y: -0.038))
        knot.close()
        let blade = NSBezierPath()
        blade.move(to: NSPoint(x: -0.017, y: -0.042))
        blade.line(to: NSPoint(x: 0.017, y: -0.042))
        blade.line(to: NSPoint(x: 0.042, y: -0.2))
        blade.line(to: NSPoint(x: 0, y: -0.238))
        blade.line(to: NSPoint(x: -0.042, y: -0.2))
        blade.close()
        for (path, depth) in [(knot, 0.02), (blade, 0.012)] {
            path.flatness = 0.001
            let shape = SCNShape(path: path, extrusionDepth: depth)
            shape.chamferRadius = 0.004
            body.add(shape, tie, at: SCNVector3(0, 0.505, 0.205), turn: SCNVector3(-0.14, 0, 0))
        }

        // The button on the chest, in the mood's colour.
        let button = SCNNode()
        button.position = SCNVector3(0.12, 0.41, 0.2)
        button.eulerAngles = SCNVector3(0, 0.5, 0)
        body.addChildNode(button)
        button.add(Self.lathe(Self.cylinder(radius: 0.04, height: 0.02, bevel: 0.006), segments: 32), joint, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        button.add(SCNTorus(ringRadius: 0.022, pipeRadius: 0.006), glow, at: SCNVector3(0, 0, 0.011), turn: SCNVector3(CGFloat.pi / 2, 0, 0))

        // The arms: a dark shoulder, a white forearm with a dark cuff, two claws.
        for side in [-1.0, 1.0] {
            let limb = arm(side: side, at: SCNVector3(side * 0.27, 0.47, 0), rest: 0.06)
            let x = side * 0.35
            limb.add(SCNSphere(radius: 0.058), joint, at: SCNVector3(side * 0.27, 0.47, 0))
            limb.rod(from: SCNVector3(side * 0.27, 0.47, 0), to: SCNVector3(x, 0.4, 0), radius: 0.034, joint)
            let forearm = Self.round([CGPoint(x: 0.062, y: 0.2), CGPoint(x: 0.076, y: 0.25), CGPoint(x: 0.078, y: 0.33),
                                      CGPoint(x: 0.066, y: 0.405)])
            limb.add(Self.lathe(forearm, segments: 40), white, at: SCNVector3(x, 0, 0))
            limb.add(Self.lathe(Self.cylinder(radius: 0.07, height: 0.035, bevel: 0.01), segments: 32), joint, at: SCNVector3(x, 0.2, 0))
            for claw in [-1.0, 1.0] {
                limb.strand([SCNVector3(x + claw * 0.026, 0.185, 0), SCNVector3(x + claw * 0.044, 0.14, 0),
                            SCNVector3(x + claw * 0.026, 0.105, 0)], radius: 0.012, joint)
            }
        }

        // The legs: a short dark hip, a white shin, a foot with a dark sole.
        for side in [-1.0, 1.0] {
            let x = side * 0.11
            body.rod(from: SCNVector3(x, 0.22, 0), to: SCNVector3(x, 0.14, 0), radius: 0.05, joint)
            let shin = Self.round([CGPoint(x: 0.072, y: 0.055), CGPoint(x: 0.084, y: 0.09), CGPoint(x: 0.084, y: 0.14),
                                   CGPoint(x: 0.074, y: 0.165)])
            body.add(Self.lathe(shin, segments: 40), white, at: SCNVector3(x, 0, 0))
            body.add(Self.lathe(Self.cylinder(radius: 0.1, height: 0.035, bevel: 0.012), segments: 40), joint,
                     at: SCNVector3(x, 0.018, 0.02), scale: SCNVector3(1, 1, 1.25))
            body.add(SCNSphere(radius: 1), white, at: SCNVector3(x, 0.035, 0.03), scale: SCNVector3(0.09, 0.04, 0.11))
        }
    }
}

// MARK: - «Скаут»

/// «Скаут»: a round head under a dark visor with two glowing discs for eyes, a ring of light in each ear and a dot on
/// the forehead, an orange core on the chest, jointed arms — the left one holding a tablet — and sneakers with orange
/// laces.
@MainActor
final class ScoutModel: FigureModel {
    init() {
        super.init(middle: 0.64, environment: 1.6)
        let white = Robot.white, joint = Robot.joint, glass = Robot.glass
        let orange = Self.lamp("#ff8a3d", strength: 0.8)
        let laces = Self.material("#ff9a3c", metal: 0, rough: 0.6)

        // The head.
        let center = SCNVector3(0, 0.99, 0)
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.74, 0))
        headParts.add(SCNSphere(radius: 0.28), white, at: center)
        let visor = SCNVector3(0, 0.975, 0.13), radii = SCNVector3(0.25, 0.15, 0.2)
        headParts.add(SCNSphere(radius: 1), glass, at: visor, scale: radii)
        headParts.add(SCNSphere(radius: 0.02), glow, at: Robot.onSphere(center, radius: 0.28, x: 0, y: 1.17), scale: SCNVector3(1, 1, 0.5))
        for side in [-1.0, 1.0] {
            let x = side * 0.27
            headParts.add(Self.lathe(Self.cylinder(radius: 0.12, height: 0.06, bevel: 0.015), segments: 40), joint,
                          at: SCNVector3(x, 0.98, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            headParts.add(SCNTorus(ringRadius: 0.082, pipeRadius: 0.016), glow, at: SCNVector3(x + side * 0.03, 0.98, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            headParts.add(Self.lathe(Self.cylinder(radius: 0.06, height: 0.01), segments: 32), glass,
                          at: SCNVector3(x + side * 0.031, 0.98, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
        }
        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(0, 0.975, 0.31))
        for side in [-1.0, 1.0] {
            let spot = Robot.onVisor(visor, radii, x: side * 0.1, y: 0.975)
            let eye = SCNNode()
            eye.position = spot.point
            eye.eulerAngles = SCNVector3(spot.pitch, spot.yaw, 0)
            eyeParts.addChildNode(eye)
            eye.add(Self.lathe(Self.cylinder(radius: 0.058, height: 0.006, bevel: 0.002), segments: 32), eyeLight, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
            eye.add(SCNTorus(ringRadius: 0.062, pipeRadius: 0.004), eyeLight, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        }

        // The neck, the body with its core, the waist.
        body.add(Self.lathe(Self.cylinder(radius: 0.06, height: 0.06), segments: 32), joint, at: SCNVector3(0, 0.735, 0))
        let torso = Self.round([CGPoint(x: 0.16, y: 0.43), CGPoint(x: 0.205, y: 0.5), CGPoint(x: 0.222, y: 0.6),
                                CGPoint(x: 0.208, y: 0.68), CGPoint(x: 0.14, y: 0.73)])
        body.add(Self.lathe(torso, segments: 64), white, scale: SCNVector3(1, 1, 0.86))
        let core = SCNNode()
        core.position = SCNVector3(0, 0.6, 0.188)
        body.addChildNode(core)
        core.add(Self.lathe(Self.cylinder(radius: 0.062, height: 0.02, bevel: 0.006), segments: 40), joint, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        core.add(SCNTorus(ringRadius: 0.043, pipeRadius: 0.011), orange, at: SCNVector3(0, 0, 0.011), turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        core.add(Self.lathe(Self.cylinder(radius: 0.028, height: 0.006), segments: 24), glow, at: SCNVector3(0, 0, 0.012), turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        body.add(Self.lathe(Self.cylinder(radius: 0.15, height: 0.07, bevel: 0.02), segments: 48), joint,
                 at: SCNVector3(0, 0.405, 0), scale: SCNVector3(1, 1, 0.86))

        // The arms: the right one hangs, the left one holds the tablet in front.
        for side in [-1.0, 1.0] {
            let shoulder = SCNVector3(side * 0.245, 0.67, 0)
            let limb = arm(side: side, at: shoulder, rest: 0.04)
            let elbow = SCNVector3(side * 0.29, 0.51, side < 0 ? 0.04 : 0)
            limb.add(SCNSphere(radius: 0.064), joint, at: shoulder)
            limb.rod(from: shoulder, to: elbow, radius: 0.05, white)
            limb.add(SCNSphere(radius: 0.042), joint, at: elbow)
            if side < 0 {
                let hand = SCNVector3(-0.25, 0.46, 0.22)
                limb.rod(from: elbow, to: hand, radius: 0.046, white)
                limb.add(SCNSphere(radius: 0.042), joint, at: hand)
                let tablet = SCNNode()
                tablet.position = SCNVector3(-0.22, 0.5, 0.28)
                tablet.eulerAngles = SCNVector3(-0.6, 0.35, 0.1)
                limb.addChildNode(tablet)
                tablet.add(SCNBox(width: 0.26, height: 0.18, length: 0.014, chamferRadius: 0.012), Self.material("#1c2735", metal: 0.4, rough: 0.3))
                tablet.add(SCNBox(width: 0.23, height: 0.15, length: 0.002, chamferRadius: 0.004), glass, at: SCNVector3(0, 0, 0.0075))
                for (y, width) in [(0.045, 0.12), (0.015, 0.15), (-0.015, 0.1), (-0.045, 0.13)] {
                    tablet.add(SCNBox(width: width, height: 0.008, length: 0.002, chamferRadius: 0.003), glow,
                               at: SCNVector3(-0.1 + width / 2 + 0.04, y, 0.009))
                }
                tablet.add(SCNSphere(radius: 0.014), glow, at: SCNVector3(-0.085, 0.045, 0.009), scale: SCNVector3(1, 1, 0.2))
                tablet.add(SCNSphere(radius: 0.014), glow, at: SCNVector3(-0.085, -0.03, 0.009), scale: SCNVector3(1, 1, 0.2))
            } else {
                let wrist = SCNVector3(0.31, 0.37, 0.02)
                limb.rod(from: elbow, to: wrist, radius: 0.046, white)
                limb.add(SCNSphere(radius: 0.044), joint, at: wrist)
                for finger in [-1.0, 0, 1.0] {
                    limb.strand([SCNVector3(0.31 + finger * 0.02, 0.35, 0.02 + finger * 0.012), SCNVector3(0.315 + finger * 0.024, 0.31, 0.035)],
                               radius: 0.012, joint)
                }
            }
        }

        // The legs: jointed, in sneakers with orange laces.
        for side in [-1.0, 1.0] {
            let x = side * 0.1
            body.add(SCNSphere(radius: 0.055), joint, at: SCNVector3(x, 0.36, 0))
            body.rod(from: SCNVector3(x, 0.36, 0), to: SCNVector3(x, 0.255, 0), radius: 0.055, white)
            body.add(SCNSphere(radius: 0.045), joint, at: SCNVector3(x, 0.25, 0))
            let shin = Self.round([CGPoint(x: 0.05, y: 0.09), CGPoint(x: 0.066, y: 0.13), CGPoint(x: 0.062, y: 0.2), CGPoint(x: 0.048, y: 0.235)])
            body.add(Self.lathe(shin, segments: 40), white, at: SCNVector3(x, 0, 0))
            body.add(SCNSphere(radius: 1), white, at: SCNVector3(x, 0.06, 0.035), scale: SCNVector3(0.092, 0.065, 0.14))
            body.add(Self.lathe(Self.cylinder(radius: 1, height: 1, bevel: 0.2), segments: 40), Self.material("#9aaabb", metal: 0, rough: 0.5),
                     at: SCNVector3(x, 0.014, 0.035), scale: SCNVector3(0.1, 0.028, 0.15))
            for (z, y) in [(0.1, 0.103), (0.125, 0.094), (0.148, 0.08)] {
                body.rod(from: SCNVector3(x - 0.032, y, z), to: SCNVector3(x + 0.032, y, z), radius: 0.008, laces)
            }
        }
    }
}

// MARK: - «Чип»

/// «Чип»: a cheerful round head with big eyes in cyan rims, brows and a smile, cyan headphones and a cyan stripe on
/// top, a small screen on the chest, its hands up as if it were talking, cyan shoes.
@MainActor
final class ChipModel: FigureModel {
    init() {
        super.init(middle: 0.64, environment: 1.6)
        let white = Robot.white, joint = Robot.joint, glass = Robot.glass
        let cyan = Self.material("#1fa7ef", metal: 0.1, rough: 0.25, coat: 0.8)
        let ink = Self.material("#1b2028", metal: 0, rough: 0.4)
        let amber = Self.lamp("#f0a040", strength: 0.6)

        // The head: the face is on it, so the brows and the smile turn with it.
        let center = SCNVector3(0, 0.93, 0), radius: CGFloat = 0.33
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.62, 0))
        headParts.add(SCNSphere(radius: radius), white, at: center)
        let ridge = (0...10).map { step -> SCNVector3 in
            let angle = -0.55 + 1.45 * CGFloat(step) / 10
            return SCNVector3(0, center.y + (radius - 0.012) * cos(angle), center.z + (radius - 0.012) * sin(-angle))
        }
        headParts.strand(ridge, radius: 0.04, cyan)
        for side in [-1.0, 1.0] {
            let x = side * 0.325
            headParts.add(Self.lathe(Self.cylinder(radius: 0.125, height: 0.075, bevel: 0.02), segments: 40), cyan,
                          at: SCNVector3(x, 0.93, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            headParts.add(Self.lathe(Self.cylinder(radius: 0.08, height: 0.01), segments: 32), white,
                          at: SCNVector3(x + side * 0.038, 0.93, 0), turn: SCNVector3(0, 0, CGFloat.pi / 2))
            // The brows, a little raised.
            let brow = [(-0.05, 1.045), (0, 1.06), (0.045, 1.052)].map {
                Robot.onSphere(center, radius: radius, x: side * 0.125 + side * $0.0, y: $0.1, lift: 0.006)
            }
            headParts.strand(brow, radius: 0.011, ink)
        }
        let smile = (0...8).map { step -> SCNVector3 in
            let t = CGFloat(step) / 4 - 1
            return Robot.onSphere(center, radius: radius, x: 0.11 * t, y: 0.8 + 0.035 * t * t, lift: 0.006)
        }
        headParts.strand(smile, radius: 0.012, ink)

        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(0, 0.945, 0.3))
        for side in [-1.0, 1.0] {
            let point = Robot.onSphere(center, radius: radius, x: side * 0.125, y: 0.945, lift: 0.005)
            let facing = SCNVector3(-atan2(point.y - center.y, point.z - center.z), atan2(point.x - center.x, point.z - center.z), 0)
            let rim = SCNNode()
            rim.position = point
            rim.eulerAngles = facing
            headParts.addChildNode(rim)
            rim.add(SCNTorus(ringRadius: 0.078, pipeRadius: 0.022), cyan, turn: SCNVector3(CGFloat.pi / 2, 0, 0))
            let eye = SCNNode()
            eye.position = point
            eye.eulerAngles = facing
            eyeParts.addChildNode(eye)
            eye.add(SCNSphere(radius: 0.068), glass, scale: SCNVector3(1, 1, 0.45))
            eye.add(SCNTorus(ringRadius: 0.042, pipeRadius: 0.009), amber, at: SCNVector3(0, 0, 0.026), turn: SCNVector3(CGFloat.pi / 2, 0, 0))
            eye.add(SCNTorus(ringRadius: 0.026, pipeRadius: 0.005), eyeLight, at: SCNVector3(0, 0, 0.029), turn: SCNVector3(CGFloat.pi / 2, 0, 0))
            eye.add(SCNSphere(radius: 0.014), Robot.spark, at: SCNVector3(-0.022, 0.024, 0.03))
        }

        // The neck with a cyan collar, the body, the screen on the chest.
        body.add(Self.lathe(Self.cylinder(radius: 0.065, height: 0.06), segments: 32), joint, at: SCNVector3(0, 0.62, 0))
        body.add(SCNTorus(ringRadius: 0.12, pipeRadius: 0.022), cyan, at: SCNVector3(0, 0.605, 0), scale: SCNVector3(1, 1, 0.86))
        let torso = Self.round([CGPoint(x: 0.17, y: 0.3), CGPoint(x: 0.225, y: 0.38), CGPoint(x: 0.235, y: 0.48),
                                CGPoint(x: 0.21, y: 0.565), CGPoint(x: 0.13, y: 0.615)])
        body.add(Self.lathe(torso, segments: 64), white, scale: SCNVector3(1, 1, 0.86))
        body.add(SCNTorus(ringRadius: 0.2, pipeRadius: 0.016), cyan, at: SCNVector3(0, 0.33, 0), scale: SCNVector3(1, 1, 0.86))
        let screen = SCNNode()
        screen.position = SCNVector3(0, 0.47, 0.2)
        screen.eulerAngles = SCNVector3(-0.08, 0, 0)
        body.addChildNode(screen)
        screen.add(SCNBox(width: 0.12, height: 0.095, length: 0.02, chamferRadius: 0.016), glass)
        screen.add(SCNTorus(ringRadius: 0.017, pipeRadius: 0.0045), glow, at: SCNVector3(-0.022, 0.008, 0.011), turn: SCNVector3(CGFloat.pi / 2, 0, 0))
        screen.add(SCNBox(width: 0.008, height: 0.044, length: 0.002, chamferRadius: 0.003), glow, at: SCNVector3(0.022, 0.003, 0.011))
        for x in [-0.03, -0.015, 0.0] {
            screen.add(SCNBox(width: 0.009, height: 0.005, length: 0.002, chamferRadius: 0.002), glow, at: SCNVector3(x, -0.032, 0.011))
        }

        // The arms, both raised as it talks: cyan shoulders, white arms, dark hands with open fingers.
        for side in [-1.0, 1.0] {
            let shoulder = SCNVector3(side * 0.235, 0.555, 0)
            let limb = arm(side: side, at: shoulder, rest: 0)
            let elbow = SCNVector3(side * 0.355, 0.44, 0.06), wrist = SCNVector3(side * 0.4, 0.6, 0.1)
            limb.add(SCNSphere(radius: 0.07), cyan, at: shoulder)
            limb.rod(from: shoulder, to: elbow, radius: 0.048, white)
            limb.add(SCNSphere(radius: 0.04), joint, at: elbow)
            limb.rod(from: elbow, to: wrist, radius: 0.048, white)
            limb.add(SCNTorus(ringRadius: 0.05, pipeRadius: 0.012), cyan, at: SCNVector3(side * 0.392, 0.57, 0.093), turn: SCNVector3(0.3, 0, -side * 0.25))
            let palm = SCNVector3(side * 0.41, 0.64, 0.105)
            limb.add(SCNSphere(radius: 0.042), joint, at: palm)
            for (index, spread) in [-0.6, -0.2, 0.2, 0.6].enumerated() {
                let length = index == 0 ? 0.045 : 0.06
                let tip = SCNVector3(palm.x + side * sin(spread) * length, palm.y + 0.03 + cos(spread) * length, palm.z + 0.01)
                limb.strand([SCNVector3(palm.x + side * sin(spread) * 0.03, palm.y + 0.025, palm.z), tip], radius: 0.011, joint)
            }
        }

        // The legs, in cyan shoes.
        for side in [-1.0, 1.0] {
            let x = side * 0.1
            body.add(SCNSphere(radius: 0.05), joint, at: SCNVector3(x, 0.29, 0))
            body.rod(from: SCNVector3(x, 0.29, 0), to: SCNVector3(x, 0.2, 0), radius: 0.05, white)
            body.add(SCNSphere(radius: 0.04), joint, at: SCNVector3(x, 0.19, 0))
            let shin = Self.round([CGPoint(x: 0.048, y: 0.08), CGPoint(x: 0.064, y: 0.12), CGPoint(x: 0.058, y: 0.175)])
            body.add(Self.lathe(shin, segments: 40), white, at: SCNVector3(x, 0, 0))
            body.add(SCNSphere(radius: 1), cyan, at: SCNVector3(x, 0.055, 0.03), scale: SCNVector3(0.09, 0.06, 0.135))
            body.add(Self.lathe(Self.cylinder(radius: 1, height: 1, bevel: 0.2), segments: 40), white,
                     at: SCNVector3(x, 0.013, 0.03), scale: SCNVector3(0.095, 0.026, 0.14))
        }
    }
}
