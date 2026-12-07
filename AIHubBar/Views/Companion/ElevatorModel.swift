import AppKit
import SceneKit
import SwiftUI
import simd

private typealias V = SIMD3<Double>

/// The elevator's cabin (docs/specs/SPEC-companion-life.md §12, stage 7), built from the same cubes as «Ретро» and in
/// its colours: a copper frame, cream folding doors, a dark inside with a warm lamp, a roof with the cable's block.
/// It stands behind the rider (`CompanionRide.depth`), seen by the figure's own camera through a taller window, so
/// the rider stepping back into its depth fits it. Drawn twice: the whole cabin behind the rider, and the doors
/// alone in front of it once it is inside.
@MainActor
final class ElevatorModel: VoxelFigure {
    enum Part { case cabin, doors }

    /// The view is this many of the figure's sides tall, the figure's box in its middle.
    static let tall: CGFloat = 1.5
    /// Where the cable leaves the roof, from the view's top, in sides.
    static let cableTop: CGFloat = 0.13

    /// The doors' leaves: each folds towards its own post.
    private var leaves: [SCNNode] = []
    private var shown: (doors: CGFloat, tint: NSColor)?

    init(part: Part) {
        // «Ретро»'s own camera: only it rides.
        super.init(middle: 0.66, environment: 1.4)
        // The same camera through a taller window: a wider angle, the same size of things.
        if let lens = camera.camera {
            lens.fieldOfView = 2 * atan(Self.tall * tan(lens.fieldOfView / 2 * .pi / 180)) * 180 / .pi
        }
        // The lamp is its own warm light, whatever the mood.
        eyeLight.emission.contents = NSColor(srgbRed: 1, green: 0.84, blue: 0.6, alpha: 1)
        eyeLight.diffuse.contents = NSColor(srgbRed: 0.3, green: 0.24, blue: 0.16, alpha: 1)
        eyeLight.emission.intensity = 1.2

        let copper = Paint.hex("#cf7e43"), darkCopper = Paint.hex("#9c5a2c"), cream = Paint.hex("#efe2c8")
        let shade = Paint.hex("#d8c7a6"), brown = Paint.hex("#3a2c24"), steel = Paint.hex("#8d8a86")
        let wall = Paint.hex("#2b2320"), panel = Paint.hex("#40332c")
        let front = -Double(CompanionRide.depth) + 0.31, back = -Double(CompanionRide.depth) - 0.31
        let half = 0.58, opening = 0.42, top = 1.8, lintel = 1.56, v = Self.voxel

        if part == .cabin {
            var shell = grid()
            // The floor with its lip, the back wall with a wainscot, a rail and the lamp, the sides, the ceiling.
            shell.box(V(-half, -0.07, back), V(half, 0, front), brown)
            shell.box(V(-half, -0.07, front - 2 * v), V(half, 0, front), darkCopper)
            shell.box(V(-half, 0, back), V(half, top, back + 2 * v), wall)
            shell.paint(panel) { p, _ in p.z < back + 3 * v && p.y > 0.02 && p.y < 0.56 && abs(p.x) < half - 0.08 }
            shell.box(V(-half + 0.06, 0.6, back + 2 * v), V(half - 0.06, 0.64, back + 4 * v), steel)
            shell.box(V(-0.26, 1.34, back + 2 * v), V(0.26, 1.42, back + 3 * v), .eye)
            for side in [-1.0, 1.0] {
                shell.box(V(side * half - (side > 0 ? 2 * v : 0), 0, back), V(side * half + (side < 0 ? 2 * v : 0), top, front), wall)
            }
            shell.box(V(-half, top - 2 * v, back), V(half, top, front), wall)
            put(shell, in: body)

            var frame = grid()
            // The posts and the lintel round the opening, a cream plate over it with the arrow in the mood's light.
            for side in [-1.0, 1.0] {
                frame.box(V(min(side * half, side * opening), 0, front - 2 * v), V(max(side * half, side * opening), top, front), copper)
                frame.paint(darkCopper) { p, isFront in isFront && abs(abs(p.x) - (half + opening) / 2) < v * 0.6 && p.y > 0.1 && p.y < lintel - 0.08 }
            }
            frame.box(V(-half, lintel, front - 2 * v), V(half, top, front), copper)
            frame.box(V(-0.2, lintel + 0.05, front - v), V(0.2, top - 0.05, front + v), cream, round: 0.02)
            frame.paint(.glow) { p, isFront in
                isFront && p.z > front && p.y > lintel + 0.08 && p.y < top - 0.08 && abs(p.x) <= (top - 0.08 - p.y) * 0.9
            }
            // The roof over all of it, and the block the cable runs through.
            frame.box(V(-half - 0.04, top, back - 0.02), V(half + 0.04, top + 0.08, front + 0.03), darkCopper, round: 0.02)
            frame.box(V(-0.1, top + 0.08, -Double(CompanionRide.depth) - 0.07), V(0.1, top + 0.18, -Double(CompanionRide.depth) + 0.07), steel, round: 0.02)
            put(frame, in: body)
        }

        // The folding doors: cream slats, a copper kick plate, a dark edge where they meet. Each leaf hangs on its
        // post and folds towards it.
        for side in [-1.0, 1.0] {
            var leaf = grid()
            let inner = side * 0.004, outer = side * opening
            leaf.box(V(min(inner, outer), 0, front - 4 * v), V(max(inner, outer), lintel, front - 2 * v), cream)
            leaf.paint(shade) { p, isFront in isFront && Int((abs(p.x) / v).rounded()) % 4 == 3 }
            leaf.paint(copper) { p, isFront in isFront && p.y < 0.16 }
            leaf.paint(darkCopper) { p, isFront in isFront && (abs(p.y - 0.16) < v * 0.6 || abs(p.x) < v * 1.2) }
            leaf.paint(brown) { p, isFront in isFront && abs(abs(p.x) - 0.07) < v * 0.6 && p.y > 0.7 && p.y < 0.92 }
            let node = SCNNode()
            put(leaf, in: hinge(node, in: body, at: SCNVector3(side * opening, 0, front - 3 * v)))
            leaves.append(node)
        }
    }

    /// The doors folded open by `doors` (0…1), the arrow lit in `tint`.
    func show(doors: CGFloat, tint: NSColor) {
        if shown?.doors != doors {
            for leaf in leaves { leaf.scale = SCNVector3(1 - 0.84 * doors, 1, 1) }
        }
        if shown?.tint != tint {
            glow.emission.contents = tint
            glow.diffuse.contents = tint.blended(withFraction: 0.75, of: .black) ?? tint
            glow.emission.intensity = 1
        }
        shown = (doors, tint)
    }
}

/// The cabin or its doors in a view of their own, drawn in the figures' big pixels.
struct ElevatorView: NSViewRepresentable {
    let part: ElevatorModel.Part
    let doors: CGFloat
    let tint: NSColor

    final class Coordinator {
        let model: ElevatorModel
        @MainActor init(_ part: ElevatorModel.Part) { model = ElevatorModel(part: part) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(part) }

    func makeNSView(context: Context) -> SCNView {
        let view = FigureSceneView(frame: .zero, options: nil)
        view.wantsLayer = true
        view.scene = context.coordinator.model.scene
        view.pointOfView = context.coordinator.model.camera
        view.backgroundColor = .clear
        view.antialiasingMode = .none
        view.pixelated = true
        view.rendersContinuously = false
        view.isPlaying = false
        view.preferredFramesPerSecond = 30
        view.allowsCameraControl = false
        context.coordinator.model.show(doors: doors, tint: tint)
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        context.coordinator.model.show(doors: doors, tint: tint)
    }
}

/// The elevator around Lumen while it rides: the whole cabin behind it (`part` `.cabin`, with the cable up out of the
/// window) or the doors in front of it once it is inside (`.doors`). Laid over the figure's box, its middle on the
/// box's middle.
struct CompanionRideView: View {
    let walk: CompanionWalkState
    let part: ElevatorModel.Part
    let side: CGFloat
    let tint: NSColor

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30)) { timeline in
            let ride = walk.isOver(at: timeline.date) ? nil : walk.moment(at: timeline.date).ride
            let shown = ride.map { part == .cabin || $0.behindDoors ? $0.shown : 0 } ?? 0
            ElevatorView(part: part, doors: CGFloat(ride?.doors ?? 0), tint: tint)
                .frame(width: side, height: side * ElevatorModel.tall)
                .background(alignment: .top) {
                    if part == .cabin { cable }
                }
                .offset(y: -CGFloat(ride?.drop ?? 1) * side * CompanionRide.height)
                .opacity(shown)
        }
        .frame(width: side, height: side * ElevatorModel.tall)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The cable: from the roof's block up out of the window, two pixels of steel and one of shade.
    private var cable: some View {
        let pixel = max(1, (side / 87).rounded())
        return HStack(spacing: 0) {
            Rectangle().fill(Color(nsColor: FigureModel.color("#8d8a86"))).frame(width: 2 * pixel)
            Rectangle().fill(Color(nsColor: FigureModel.color("#3a2c24"))).frame(width: pixel)
        }
        .frame(height: 900)
        .offset(y: side * ElevatorModel.cableTop - 900)
    }
}
