import SceneKit
import SwiftUI

/// Lumen's 3D figures — «Искра», «Бит», «Скаут», «Чип» — drawn by SceneKit in its box (SPEC-companion §6). `LumenView` gives it the mood and the time of each
/// frame from the same `TimelineView` as the other figures, so it draws only as often as they do and not at all while
/// the window is hidden; SceneKit draws a frame when the pose changes. It takes no clicks: they go to Lumen's gestures.
struct Figure3D: NSViewRepresentable {
    let figure: CompanionFigure
    let mood: CompanionMood
    let time: TimeInterval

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
        view.scene = context.coordinator.model.scene
        view.pointOfView = context.coordinator.model.camera
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling4X
        view.rendersContinuously = false
        view.isPlaying = false
        // SceneKit checks for a frame on its own display link; the poses come at most 30 times a second.
        view.preferredFramesPerSecond = 30
        view.allowsCameraControl = false
        context.coordinator.model.apply(FigurePose(mood: mood, time: time))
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
        }
        coordinator.model.apply(FigurePose(mood: mood, time: time))
    }
}

extension FigureModel {
    static func make(_ figure: CompanionFigure) -> FigureModel {
        switch figure {
        case .bit: BitModel()
        case .scout: ScoutModel()
        case .chip: ChipModel()
        case .glyph, .robot, .drop, .spark: SparkModel()
        }
    }
}

/// Clicks, drags and the right-click menu pass through to Lumen's own gestures. It also draws again when its window
/// comes back into sight, moves to another screen or changes size: SceneKit draws only on a change of the scene, and a
/// still pose («Уменьшить движение») would otherwise leave the box empty once the window's picture was let go.
private final class FigureSceneView: SCNView {
    /// Removed when the view leaves its window (`viewDidMoveToWindow` with no window).
    private var watch: NSObjectProtocol?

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
            headYaw = 0.25
            headPitch = -0.12
            glow = 0.9
        case .listening:
            headYaw = 0
            headPitch = -0.04
            roll = 0.08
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
            dx = 0.012 * wave(0.25)
        }
    }
}
