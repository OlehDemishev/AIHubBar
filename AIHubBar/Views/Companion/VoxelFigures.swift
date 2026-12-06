import AppKit
import SceneKit
import simd

// The voxel figures of SPEC-companion-life §2 — «Ретро», «Официант», «Пиксель» — our own takes on the looks Oleh chose,
// built from cubes with `VoxelKit`. Each puts its head, eyes, arms, legs and its own moving part on the skeleton's
// hinges (`FigureModel`), so an action (`FigureAction`) moves them.

private typealias V = SIMD3<Double>

// MARK: - Ретро: an old TV for a head, two antennas, knobs and a grille, a cream body, a backpack

@MainActor
final class RetroModel: VoxelFigure {
    /// The sign over its screen when it «switches channels» (§4.З): a flat picture in big pixels, unseen at rest.
    private let signNode = SCNNode()
    private let signMaterial = SCNMaterial()
    private var signShown: (text: String, color: NSColor)?
    /// What the screen shows next time it is given to a sign.
    var sign = ""

    override func show(sign amount: CGFloat, color: NSColor) {
        let text = FigureSign.shown(sign)
        guard amount > 0.01, !text.isEmpty else {
            if !signNode.isHidden { signNode.isHidden = true }
            return
        }
        if signShown?.text != text || signShown?.color != color {
            let image = FigureSign.image(for: text, color: color)
            signMaterial.diffuse.contents = image
            signMaterial.emission.contents = image
            signShown = (text, color)
        }
        signNode.isHidden = false
        signNode.opacity = amount
    }

    init() {
        super.init(middle: 0.66, environment: 1.4)
        let copper = Paint.hex("#cf7e43"), darkCopper = Paint.hex("#9c5a2c"), cream = Paint.hex("#efe2c8")
        let brown = Paint.hex("#3a2c24"), screen = Paint.hex("#101519"), bezel = Paint.hex("#d8c7a6"), steel = Paint.hex("#8d8a86")

        // The head: a TV with rounded corners, a framed screen to the left, two knobs and a grille to the right.
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.68, 0))
        var tv = grid()
        tv.box(V(-0.34, 0.7, -0.2), V(0.34, 1.16, 0.2), copper, round: 0.05)
        tv.box(V(-0.32, 0.7, -0.18), V(0.32, 0.73, 0.18), darkCopper)
        tv.box(V(-0.29, 0.76, 0.17), V(0.15, 1.1, 0.24), bezel, round: 0.03)
        tv.box(V(-0.25, 0.8, 0.2), V(0.11, 1.06, 0.25), screen, round: 0.02)
        for y in [1.02, 0.92] { tv.cylinder(V(0.25, y, 0.21), axis: 2, radius: 0.035, length: 0.06, bezel) }
        tv.paint(brown) { p, _ in p.z > 0.2 && abs(p.x - 0.25) < 0.012 && p.y > 0.98 && p.y < 1.06 }
        tv.paint(brown) { p, _ in p.z > 0.2 && abs(p.y - 0.92) < 0.012 && abs(p.x - 0.25) < 0.035 }
        tv.paint(brown) { p, front in front && p.x > 0.19 && p.x < 0.31 && p.y > 0.77 && p.y < 0.86 && Int((p.y / Self.voxel).rounded()) % 2 == 0 }
        // The antennas turn on their own: they straighten while it listens.
        for side in [-1.0, 1.0] {
            let antenna = extra(in: headParts, at: SCNVector3(side * 0.06, 1.16, 0), axis: SCNVector3(0, 0, -side * 0.6))
            var rod = grid()
            rod.rod(V(side * 0.06, 1.16, 0), V(side * 0.22, 1.42, -0.02), 0.012, brown)
            rod.ellipsoid(V(side * 0.23, 1.44, -0.02), V(0.035, 0.035, 0.035), cream)
            put(rod, in: antenna)
        }
        tv.box(V(-0.08, 1.15, -0.06), V(0.08, 1.19, 0.06), darkCopper, round: 0.02)
        // The face on the screen: two tall eyes and a straight mouth, in light.
        tv.paint(.eye) { p, front in front && abs(p.y - 0.84) < 0.012 && abs(p.x + 0.07) < 0.07 }
        put(tv, in: headParts)
        // The sign's picture, just in front of the face.
        let plate = SCNPlane(width: 0.36, height: 0.26)
        signMaterial.lightingModel = .constant
        signMaterial.diffuse.magnificationFilter = .nearest
        signMaterial.emission.magnificationFilter = .nearest
        signMaterial.diffuse.minificationFilter = .nearest
        signMaterial.emission.minificationFilter = .nearest
        plate.materials = [signMaterial]
        signNode.geometry = plate
        signNode.position = SCNVector3(-0.07, 0.93, 0.275)
        signNode.isHidden = true
        headParts.addChildNode(signNode)
        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(-0.07, 0.96, 0.25))
        eyes(from: tv, in: eyeParts) { p in abs(p.y - 0.96) < 0.06 && (abs(p.x + 0.16) < 0.03 || abs(p.x - 0.02) < 0.03) }

        // The neck, the body with a gauge of lights, a backpack.
        var torso = grid()
        torso.cylinder(V(0, 0.67, 0), axis: 1, radius: 0.07, length: 0.06, brown)
        torso.box(V(-0.22, 0.28, -0.16), V(0.22, 0.64, 0.16), cream, round: 0.05)
        torso.box(V(-0.12, 0.38, 0.14), V(0.12, 0.56, 0.18), copper, round: 0.02)
        torso.paint(.glow) { p, front in front && p.z > 0.15 && abs(p.x) < 0.09 && p.y > 0.41 && p.y < 0.53
            && (abs(abs(p.x) - (p.y - 0.41)) < 0.012 || abs(abs(p.x) - (0.53 - p.y)) < 0.012) }
        torso.box(V(-0.2, 0.26, -0.15), V(0.2, 0.3, 0.15), brown)
        torso.box(V(-0.16, 0.34, -0.29), V(0.16, 0.6, -0.15), darkCopper, round: 0.03)
        torso.paint(steel) { p, _ in p.z < -0.27 && abs(p.y - 0.47) < 0.012 }
        put(torso, in: body)
        // The legs: a joint, a leg, a shoe — each on its hip.
        for side in [-1.0, 1.0] {
            var l = grid()
            l.box(V(side * 0.11 - 0.05, 0.2, -0.05), V(side * 0.11 + 0.05, 0.27, 0.05), brown)
            l.box(V(side * 0.11 - 0.06, 0.06, -0.06), V(side * 0.11 + 0.06, 0.2, 0.06), copper, round: 0.02)
            l.box(V(side * 0.11 - 0.075, 0, -0.07), V(side * 0.11 + 0.075, 0.06, 0.13), brown, round: 0.02)
            put(l, in: leg(side: side, at: SCNVector3(side * 0.11, 0.25, 0)))
        }

        // The arms: a round shoulder, an upper arm, an elbow, a forearm and a three-fingered hand that reaches its
        // knees — long enough to hold an edge over its head.
        for side in [-1.0, 1.0] {
            let limb = arm(side: side, at: SCNVector3(side * 0.25, 0.58, 0), rest: 0.08)
            var a = grid()
            a.ellipsoid(V(side * 0.26, 0.58, 0), V(0.06, 0.06, 0.06), darkCopper)
            a.box(V(side * 0.28 - 0.045, 0.43, -0.045), V(side * 0.28 + 0.045, 0.56, 0.045), copper, round: 0.02)
            put(a, in: limb)
            let lower = forearm(side: side, at: SCNVector3(side * 0.28, 0.42, 0))
            var f = grid()
            f.ellipsoid(V(side * 0.28, 0.42, 0), V(0.05, 0.05, 0.05), brown)
            f.box(V(side * 0.28 - 0.04, 0.25, -0.04), V(side * 0.28 + 0.04, 0.41, 0.04), copper, round: 0.02)
            f.box(V(side * 0.28 - 0.047, 0.25, -0.047), V(side * 0.28 + 0.047, 0.28, 0.047), brown)
            f.box(V(side * 0.28 - 0.052, 0.17, -0.052), V(side * 0.28 + 0.052, 0.25, 0.052), brown, round: 0.015)
            for finger in [-0.034, 0.0, 0.034] {
                f.box(V(side * 0.28 + finger - 0.013, 0.125, -0.02), V(side * 0.28 + finger + 0.013, 0.175, 0.03), brown)
            }
            put(f, in: lower)
        }
    }
}

// MARK: - Официант: a floating white robot with a tray and a cup in one hand, a towel over the other

@MainActor
final class WaiterModel: VoxelFigure {
    init() {
        super.init(middle: 0.68, rest: 0.07, lift: 1, environment: 1.6)
        let white = Paint.hex("#eef1f4"), grey = Paint.hex("#9ea6b0"), dark = Paint.hex("#1d2228"), visor = Paint.hex("#07090c")
        let red = Paint.hex("#c8423c"), darkRed = Paint.hex("#9c2f2b")

        // The head: wide and round, a black visor wrapped round its front, round ears with grey rims.
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.7, 0))
        var h = grid()
        h.ellipsoid(V(0, 0.98, 0), V(0.36, 0.29, 0.31), white)
        for side in [-1.0, 1.0] {
            h.cylinder(V(side * 0.355, 0.97, 0), axis: 0, radius: 0.1, length: 0.06, grey)
            h.cylinder(V(side * 0.37, 0.97, 0), axis: 0, radius: 0.075, length: 0.06, white)
        }
        h.paint(visor) { p, front in
            (front || p.z > 0.2) && p.z > 0 && VoxelGrid.roundRect(p, center: SIMD2(0, 0.97), half: SIMD2(0.27, 0.12), radius: 0.09)
        }
        put(h, in: headParts)
        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(0, 0.98, 0.33))
        eyes(from: h, in: eyeParts) { p in
            [-0.12, 0.12].contains { x in
                // A rounded top on a flat bottom, as a smiling eye.
                p.y > 0.935 && simd_length(SIMD2(p.x - x, max(0, p.y - 0.965)) / SIMD2(0.065, 0.05)) < 1
            }
        }

        // The neck: a dark spring.
        var spring = grid()
        spring.cylinder(V(0, 0.67, 0), axis: 1, radius: 0.062, length: 0.13, dark)
        let step = Self.voxel
        spring.remove { p in Int((p.y / step).rounded()) % 2 != 0 && simd_length(SIMD2(p.x, p.z)) > 0.042 }
        put(spring, in: body)

        // The body: an egg, a dark screen on the chest with a light face of its own.
        var b = grid()
        b.ellipsoid(V(0, 0.38, 0), V(0.25, 0.27, 0.23), white)
        b.remove { p in p.y > 0.6 }
        b.paint(dark) { p, front in front && abs(p.x) < 0.12 && p.y > 0.37 && p.y < 0.5 }
        b.paint(.glow) { p, front in
            front && ((abs(abs(p.x) - 0.05) < 0.02 && abs(p.y - 0.46) < 0.015)
                              || (abs(p.x) < 0.045 && abs(p.y - 0.405) < 0.012))
        }
        put(b, in: body)

        // The right arm (the viewer's right) holds the tray out; it does not swing, or the cup would fall. It turns as a
        // whole to bring the cup forward (a break) — the figure's own part.
        let trayParts = extra(in: body, at: SCNVector3(0.22, 0.48, 0), axis: SCNVector3(0, -1, 0))
        var tray = grid()
        tray.rod(V(0.22, 0.48, 0), V(0.38, 0.4, 0.06), 0.03, dark)
        tray.rod(V(0.38, 0.4, 0.06), V(0.5, 0.56, 0.1), 0.03, dark)
        tray.ellipsoid(V(0.52, 0.6, 0.11), V(0.06, 0.055, 0.055), white)
        tray.cylinder(V(0.6, 0.66, 0.1), axis: 1, radius: 0.17, length: 0.022, dark)
        tray.cylinder(V(0.64, 0.73, 0.1), axis: 1, radius: 0.045, length: 0.11, white)
        tray.cylinder(V(0.64, 0.79, 0.1), axis: 1, radius: 0.035, length: 0.02, grey)
        put(tray, in: trayParts)

        // The left arm hangs, a red towel over it.
        let limb = arm(side: -1, at: SCNVector3(-0.22, 0.48, 0), rest: 0.05)
        var left = grid()
        left.rod(V(-0.22, 0.48, 0), V(-0.33, 0.34, 0.06), 0.03, dark)
        left.rod(V(-0.33, 0.34, 0.06), V(-0.27, 0.24, 0.12), 0.03, dark)
        left.ellipsoid(V(-0.26, 0.21, 0.13), V(0.06, 0.055, 0.055), white)
        // Two thin layers over the forearm, the front one in folds.
        left.box(V(-0.37, 0.2, 0.08), V(-0.19, 0.245, 0.19), red, round: 0.02)
        left.box(V(-0.37, 0.09, 0.08), V(-0.19, 0.22, 0.095), darkRed)
        let fold = Self.voxel
        left.fill(V(-0.37, 0.0, 0.17), V(-0.19, 0.22, 0.2), red) { p in
            let column = Int(((p.x + 0.37) / (fold * 2)).rounded(.down))
            return abs(p.z - (column % 2 == 0 ? 0.172 : 0.194)) < fold * 0.6
        }
        left.paint(darkRed) { p, _ in p.y < 0.03 && p.z > 0.16 }
        put(left, in: limb)
    }
}

// MARK: - Пиксель: a helmet with a dark face and two light eyes, headphones, a dark suit with a light chest

@MainActor
final class PixelModel: VoxelFigure {
    init() {
        super.init(middle: 0.66, environment: 1.5)
        let white = Paint.hex("#f1f4f7"), dark = Paint.hex("#1c2129"), face = Paint.hex("#0d1117"), ice = Paint.hex("#8fd8f2")
        let deep = Paint.hex("#2d3a4a")

        // The helmet: round, a dark face with a white rim, headphones.
        let headParts = hinge(head, in: body, at: SCNVector3(0, 0.66, 0))
        var h = grid()
        h.ellipsoid(V(0, 0.96, 0), V(0.32, 0.3, 0.29), white)
        // The headphones apart: it straightens them while it listens.
        let phonesParts = extra(in: headParts, at: SCNVector3(0, 0.95, 0), axis: SCNVector3(0.35, 0, 0))
        var phones = grid()
        for side in [-1.0, 1.0] {
            phones.cylinder(V(side * 0.32, 0.95, 0), axis: 0, radius: 0.1, length: 0.06, deep)
            phones.cylinder(V(side * 0.345, 0.95, 0), axis: 0, radius: 0.07, length: 0.04, ice)
        }
        put(phones, in: phonesParts)
        h.paint(face) { p, front in
            (front || p.z > 0.2) && p.z > 0 && VoxelGrid.roundRect(p, center: SIMD2(0, 0.94), half: SIMD2(0.23, 0.19), radius: 0.1)
        }
        put(h, in: headParts)
        let eyeParts = hinge(eyes, in: headParts, at: SCNVector3(0, 0.97, 0.31))
        eyes(from: h, in: eyeParts) { p in
            [-0.1, 0.1].contains { x in abs(p.x - x) < 0.045 && abs(p.y - 0.97) < 0.07 }
        }

        // The body: a dark suit, a light chest plate with a light of the mood, a belt.
        var b = grid()
        b.cylinder(V(0, 0.65, 0), axis: 1, radius: 0.06, length: 0.05, dark)
        b.box(V(-0.18, 0.34, -0.13), V(0.18, 0.63, 0.13), dark, round: 0.04)
        b.box(V(-0.13, 0.43, 0.1), V(0.13, 0.6, 0.155), ice, round: 0.03)
        b.paint(white) { p, front in front && p.z > 0.13 && p.y > 0.55 }
        b.paint(.glow) { p, front in front && p.z > 0.13 && abs(p.x) < 0.05 && abs(p.y - 0.48) < 0.02 }
        b.box(V(-0.17, 0.32, -0.12), V(0.17, 0.36, 0.12), deep)
        put(b, in: body)
        for side in [-1.0, 1.0] {
            var l = grid()
            l.box(V(side * 0.09 - 0.055, 0.12, -0.055), V(side * 0.09 + 0.055, 0.33, 0.055), dark, round: 0.015)
            l.box(V(side * 0.09 - 0.058, 0.2, -0.058), V(side * 0.09 + 0.058, 0.24, 0.058), white)
            l.box(V(side * 0.09 - 0.07, 0, -0.07), V(side * 0.09 + 0.07, 0.12, 0.11), ice, round: 0.025)
            l.box(V(side * 0.09 - 0.07, 0, -0.07), V(side * 0.09 + 0.07, 0.025, 0.11), white)
            put(l, in: leg(side: side, at: SCNVector3(side * 0.09, 0.32, 0)))
        }

        for side in [-1.0, 1.0] {
            let limb = arm(side: side, at: SCNVector3(side * 0.2, 0.58, 0), rest: 0.12)
            var a = grid()
            a.box(V(side * 0.23 - 0.055, 0.5, -0.055), V(side * 0.23 + 0.055, 0.62, 0.055), white, round: 0.025)
            a.box(V(side * 0.25 - 0.045, 0.45, -0.045), V(side * 0.25 + 0.045, 0.5, 0.045), dark, round: 0.015)
            put(a, in: limb)
            // The forearm bends at the elbow; the glove reaches its knees.
            let lower = forearm(side: side, at: SCNVector3(side * 0.25, 0.45, 0))
            var f = grid()
            f.box(V(side * 0.25 - 0.045, 0.29, -0.045), V(side * 0.25 + 0.045, 0.45, 0.045), dark, round: 0.015)
            f.box(V(side * 0.25 - 0.055, 0.19, -0.055), V(side * 0.25 + 0.055, 0.29, 0.055), ice, round: 0.02)
            put(f, in: lower)
        }
    }
}
