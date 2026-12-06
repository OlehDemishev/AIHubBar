import Foundation

/// How a 3D figure is drawn in a mood that lasts (`CompanionMood.rests`, SPEC-companion-life §11): it moves for a few
/// seconds, then holds still, and nothing is drawn while it is still. On beta.22 «Ретро» in a lasting mood was drawn
/// 30 times a second without end — a fifth of a core for a figure that stands.
enum FigureRhythm {
    /// One round: `moving` seconds of motion, the rest of `period` still.
    static let period: TimeInterval = 10
    static let moving: TimeInterval = 3

    /// The time the mood's pose is worked out from: the clock without the still stretches, so the motion goes on
    /// from where it stopped instead of jumping.
    static func played(_ time: TimeInterval) -> TimeInterval {
        let round = (time / period).rounded(.down)
        return round * moving + min(time - round * period, moving)
    }

    static func isStill(at time: TimeInterval) -> Bool {
        time - (time / period).rounded(.down) * period >= moving
    }

    /// Seconds until it starts or stops moving next.
    static func untilChange(at time: TimeInterval) -> TimeInterval {
        let phase = time - (time / period).rounded(.down) * period
        return phase < moving ? moving - phase : period - phase
    }
}
