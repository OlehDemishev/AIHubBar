import SceneKit
import SwiftUI

/// Lumen's 3D figures — «Искра», «Бит», «Скаут», «Чип» — drawn by SceneKit in its box (SPEC-companion §6). `LumenView` gives it the mood and the time of each
/// frame from the same `TimelineView` as the other figures, so it draws only as often as they do and not at all while
/// the window is hidden; SceneKit draws a frame when the pose changes. It takes no clicks: they go to Lumen's gestures.
struct Figure3D: NSViewRepresentable {
    let figure: CompanionFigure
    let mood: CompanionMood
    let time: TimeInterval
    /// The action being played over the mood (SPEC-companion-life §3).
    var action: FigureActionState?
    /// Where the pointer is, -1…1 each way from its middle: its head follows it (§4.Д).
    var look: CGPoint = .zero
    /// The walk it is on and whether the pointer carries it (§4.Б, §4.Е).
    var walk: CompanionWalkState?
    var carried = false
    /// How it holds itself on a window (§4.В).
    var stance: CompanionStance = .standing
    /// The sign on «Ретро»'s screen (§4.З).
    var sign: FigureSignState?
    /// The mood lasts: its motion goes by `FigureRhythm`'s clock (§11).
    var rhythm = false

    /// The pose of one frame: the mood's, the head turned to the pointer, its own parts while it listens, the action.
    /// `rhythm` — the mood lasts and is drawn in stretches (`FigureRhythm`): its own motion and the way it sits or
    /// hangs go by the clock without the still stretches; an action, a walk and a sign keep the real time.
    static func pose(figure: CompanionFigure, mood: CompanionMood, time: TimeInterval, action: FigureActionState?,
                     look: CGPoint, walk: CompanionWalkState? = nil, carried: Bool = false,
                     stance: CompanionStance = .standing, sign: FigureSignState? = nil, rhythm: Bool = false) -> FigurePose {
        let calm = rhythm && time > 0 ? FigureRhythm.played(time) : time
        var pose = FigurePose(mood: mood, time: calm)
        // «Ретро» switches channels: its face goes dark under the sign.
        if let sign, figure == .retro, time > 0 {
            let amount = CGFloat(sign.amount(at: Date(timeIntervalSinceReferenceDate: time)))
            pose.sign = amount
            pose.eyeGlow *= 1 - amount
        }
        if mood != .sleeping {
            pose.headYaw += 0.4 * look.x
            pose.headPitch -= 0.18 * look.y
        }
        // Listening: «Ретро» straightens its antennas, «Пиксель» its headphones; «Официант»'s own part is its tray.
        if mood == .listening, figure != .waiter { pose.extra = 1 }
        guard time > 0 else { return pose }
        let now = Date(timeIntervalSinceReferenceDate: time)
        if carried { return FigureGait.carried(pose, time: time) }
        // Getting about (§4.Б): the stride instead of an action.
        if let walk, !walk.isOver(at: now) {
            return FigureGait.apply(to: pose, moment: walk.moment(at: now), gait: walk.walk.gait)
        }
        switch stance {
        case .standing:
            // An agent works and it has nowhere to go: it sits down where it stands, the laptop on its knees. When it
            // gets up to walk, the laptop is put away (a walk returns above).
            if mood == .working, figure.sitsToWork { pose = FigureGait.sitting(pose, time: calm, typing: true) }
        case .sitting: pose = FigureGait.sitting(pose, time: calm, typing: false)
        case .typing: pose = FigureGait.sitting(pose, time: calm, typing: true)
        case .hanging: pose = FigureGait.hanging(pose, time: calm)
        case .peeking(let fromLeft):
            // Its head leans out from behind the edge.
            pose.roll += fromLeft ? -0.14 : 0.14
            pose.headRoll += fromLeft ? -0.1 : 0.1
        }
        if let action { pose = action.action.apply(to: pose, at: action.elapsed(at: now)) }
        return pose
    }

    final class Coordinator {
        var figure: CompanionFigure
        var model: FigureModel
        @MainActor init(_ figure: CompanionFigure) {
            self.figure = figure
            model = FigureModel.make(figure)
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(figure) }

    func makeNSView(context: Context) -> SCNView {
        let view = FigureSceneView(frame: .zero, options: nil)
        view.wantsLayer = true
        view.scene = context.coordinator.model.scene
        view.pointOfView = context.coordinator.model.camera
        view.backgroundColor = .clear
        // The cubes are drawn small and scaled up without smoothing: sharp pixels at a fraction of the cost.
        view.antialiasingMode = figure.isVoxel ? .none : .multisampling4X
        view.pixelated = figure.isVoxel
        view.rendersContinuously = false
        view.isPlaying = false
        // SceneKit checks for a frame on its own display link; the poses come at most 30 times a second.
        view.preferredFramesPerSecond = 30
        view.allowsCameraControl = false
        (context.coordinator.model as? RetroModel)?.sign = sign?.text ?? ""
        context.coordinator.model.apply(Self.pose(figure: figure, mood: mood, time: time, action: action, look: look, walk: walk, carried: carried,
                                                  stance: stance, sign: sign, rhythm: rhythm))
        return view
    }

    func updateNSView(_ view: SCNView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.figure != figure {
            // Another figure chosen while it stands there: a scene of its own.
            coordinator.figure = figure
            coordinator.model = FigureModel.make(figure)
            view.scene = coordinator.model.scene
            view.pointOfView = coordinator.model.camera
            view.antialiasingMode = figure.isVoxel ? .none : .multisampling4X
            (view as? FigureSceneView)?.pixelated = figure.isVoxel
        }
        (coordinator.model as? RetroModel)?.sign = sign?.text ?? ""
        coordinator.model.apply(Self.pose(figure: figure, mood: mood, time: time, action: action, look: look, walk: walk, carried: carried,
                                          stance: stance, sign: sign, rhythm: rhythm))
    }
}

extension FigureModel {
    static func make(_ figure: CompanionFigure) -> FigureModel {
        switch figure {
        case .bit: BitModel()
        case .scout: ScoutModel()
        case .chip: ChipModel()
        case .retro: RetroModel()
        case .waiter: WaiterModel()
        case .pixel: PixelModel()
        case .glyph, .robot, .drop, .spark: SparkModel()
        }
    }
}

/// Clicks, drags and the right-click menu pass through to Lumen's own gestures. It also draws again when its window
/// comes back into sight, moves to another screen or changes size: SceneKit draws only on a change of the scene, and a
/// still pose («Уменьшить движение») would otherwise leave the box empty once the window's picture was let go.
final class FigureSceneView: SCNView {
    /// Removed when the view leaves its window (`viewDidMoveToWindow` with no window).
    private var watch: NSObjectProtocol?

    /// Drawn at one pixel a point and scaled up without smoothing (the voxel figures, SPEC-companion-life §2).
    var pixelated = false {
        didSet { if pixelated != oldValue { scaleLayer() } }
    }

    private func scaleLayer() {
        guard let layer else { return }
        let scale = pixelated ? 1 : (window?.backingScaleFactor ?? 2)
        if layer.contentsScale != scale { layer.contentsScale = scale }
        layer.magnificationFilter = pixelated ? .nearest : .linear
    }

    override func layout() {
        super.layout()
        scaleLayer()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let watch { NotificationCenter.default.removeObserver(watch) }
        watch = window.map { window in
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.redraw() }
            }
        }
        redraw()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        scaleLayer()
        redraw()
    }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        redraw()
    }

    private func redraw() {
        guard window?.occlusionState.contains(.visible) == true else { return }
        needsDisplay = true
    }
}

extension FigurePose {
    /// How a 3D figure shows a mood: its lights in the mood's colour, its eyes, head and hands, and how it hovers.
    init(mood: CompanionMood, time: TimeInterval) {
        func wave(_ period: Double, _ phase: Double = 0) -> CGFloat { CGFloat(sin((time / period + phase) * 2 * .pi)) }
        self.init(color: NSColor(hex: mood.state.tint.dark))
        hover = 0.05 + 0.025 * wave(3.2)
        headYaw = 0.18 * wave(9) + 0.06 * wave(2.7)
        headPitch = 0.03 * wave(4.4)
        roll = 0.015 * wave(5)
        handLift = 0.02 * wave(2.6, 0.3)
        // A blink every few seconds, as the other figures.
        let phase = time.truncatingRemainder(dividingBy: 4.2) / 4.2
        if phase > 0.94 && phase < 0.99 { eyeOpen = 0.12 }
        switch mood {
        case .sleeping:
            hover = 0.02 + 0.01 * wave(4)
            headYaw = 0
            headPitch = 0.2
            eyeOpen = 0.08
            handLift = -0.03
            glow = 0.25
        case .bored:
            headYaw = 0.35 * wave(6)
            eyeOpen = min(eyeOpen, 0.6)
            glow = 0.55
        case .hungry:
            hover = 0.01
            headPitch = 0.12
            eyeOpen = 0.45
            handLift = -0.025
            glow = 0.5
        case .eating:
            eyeOpen = 0.45
            headPitch = 0.05 * abs(wave(0.5))
            glow = 1.1
        case .happy:
            // A hop, as the other figures: up, down, rest.
            let p = time.truncatingRemainder(dividingBy: 1.3) / 1.3
            hover += p < 0.52 ? 0.16 * CGFloat(sin(p / 0.52 * .pi)) : 0
            eyeOpen = 0.45
            roll = 0.05 * wave(0.65)
            handLift = p < 0.52 ? 0.05 : 0
            glow = 1.3
        case .working:
            headPitch = 0.1
            headYaw = 0.08 * wave(3)
            handLift = 0.025 * wave(0.45)
        case .thinking:
            // Looks up and taps its chin (SPEC-companion-life §8).
            headYaw = 0.25
            headPitch = -0.12
            glow = 0.9
            rightSwing = 1.1
            rightRaise = 0.9 + 0.06 * max(0, wave(0.35))
        case .listening:
            // Leans in and nods now and then while the person speaks.
            headYaw = 0
            headPitch = -0.04 + 0.05 * max(0, wave(1.4))
            roll = 0.08
            lean = 0.06
            eyeOpen = max(eyeOpen, 1.1)
        case .speaking:
            let speech = (wave(0.26) + 1) / 2 * (0.55 + 0.45 * (wave(0.83, 0.2) + 1) / 2)
            eyeGlow = 0.7 + 0.6 * speech
            hover += 0.012 * abs(wave(0.7))
            headYaw = 0.05 * wave(3)
        case .calling:
            headYaw = 0
            roll = 0.12 * wave(1.1)
            eyeOpen = max(eyeOpen, 1.1)
            glow = 0.8 + 0.4 * (wave(1.4) + 1) / 2
        case .waiting:
            headYaw = 0
            handLift = 0.03 * max(0, wave(0.8))
            glow = 0.8 + 0.4 * (wave(1.4) + 1) / 2
        case .stuck:
            roll = -0.1 + 0.03 * wave(2.4)
            headYaw = -0.2
            eyeOpen = min(eyeOpen, 0.9)
        case .sweating:
            // A shiver now and then, swelling and dying away — not a tremble without end.
            let p = time.truncatingRemainder(dividingBy: 4)
            if p < 1 { dx = 0.012 * wave(0.25) * CGFloat(sin(p * .pi)) }
        }
    }
}
