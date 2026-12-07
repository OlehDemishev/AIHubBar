import CoreGraphics
import Foundation

/// The elevator (docs/specs/SPEC-companion-life.md §12, stage 7; Oleh, 2026-12-06): a long way along the floor is not
/// walked. A cabin comes down on its cable behind Lumen, its folding doors open, Lumen turns, steps in and turns back,
/// the doors close and the cabin leaves; where it goes another comes down, opens and lets it out. One moment of that,
/// as plain values worked out from the time: the cabin, its doors and the rider.
struct CompanionRide: Equatable, Sendable {
    /// The cabin: 1 — up out of sight, 0 — landed.
    var drop: Double
    /// How much of the cabin shows, 0…1: it fades in as it comes and out as it leaves.
    var shown: Double
    /// The doors: 0 — closed, 1 — folded open.
    var doors: Double
    /// The rider: 0 — in front of the cabin, 1 — inside it.
    var inside: Double
    /// Half-turns from facing us: 1 — its back to us, 2 — facing us again.
    var turn: Double
    /// Its legs go.
    var walking: Bool
    /// The rider is not drawn: behind closed doors.
    var hidden: Bool

    /// Inside, the doors are in front of it; outside, behind.
    var behindDoors: Bool { inside > 0.5 }

    /// How long getting in and getting out take.
    static let boarding: TimeInterval = 3.4
    static let alighting: TimeInterval = 2.8
    /// How deep the cabin stands behind the rider, in the figure's units, and how far above its landing it starts,
    /// in the figure's sides.
    static let depth: CGFloat = 0.62
    static let height: CGFloat = 1.15

    /// Getting in, `t` seconds in: the cabin comes (0–0.8), the doors open (–1.15), it turns its back (–1.45), steps
    /// in (–2.05), turns to us (–2.35), the doors close (–2.7), the cabin leaves (–3.4).
    static func boarding(at t: TimeInterval) -> CompanionRide {
        let leaving = ramp(t, 2.7, 3.4)
        return CompanionRide(drop: t < 2.7 ? 1 - easeOut(ramp(t, 0, 0.8)) : leaving * leaving,
                             shown: min(ramp(t, 0, 0.35), 1 - ramp(t, 3.0, 3.4)),
                             doors: smooth(ramp(t, 0.8, 1.15)) - smooth(ramp(t, 2.35, 2.7)),
                             inside: smooth(ramp(t, 1.45, 2.05)),
                             turn: smooth(ramp(t, 1.15, 1.45)) + smooth(ramp(t, 2.05, 2.35)),
                             walking: t >= 1.45 && t < 2.05,
                             hidden: t >= 2.7)
    }

    /// Getting out: the cabin comes with it inside (0–0.8), the doors open (–1.15), it steps out (–1.75), the doors
    /// close (–2.1), the cabin leaves (–2.8).
    static func alighting(at t: TimeInterval) -> CompanionRide {
        let leaving = ramp(t, 2.1, 2.8)
        return CompanionRide(drop: t < 2.1 ? 1 - easeOut(ramp(t, 0, 0.8)) : leaving * leaving,
                             shown: min(ramp(t, 0, 0.35), 1 - ramp(t, 2.4, 2.8)),
                             doors: smooth(ramp(t, 0.8, 1.15)) - smooth(ramp(t, 1.75, 2.1)),
                             inside: 1 - smooth(ramp(t, 1.15, 1.75)),
                             turn: 0,
                             walking: t >= 1.15 && t < 1.75,
                             hidden: t < 0.8)
    }

    /// 0 before `from`, 1 after `to`, even between.
    static func ramp(_ t: Double, _ from: Double, _ to: Double) -> Double {
        min(max((t - from) / (to - from), 0), 1)
    }

    private static func smooth(_ k: Double) -> Double { k * k * (3 - 2 * k) }
    /// Fast at first, settling: a cabin that comes to rest.
    private static func easeOut(_ k: Double) -> Double { 1 - pow(1 - k, 3) }
}
