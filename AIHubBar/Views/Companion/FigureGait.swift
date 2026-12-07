import CoreGraphics
import Foundation

/// How the skeleton moves while it gets about (docs/specs/SPEC-companion-life.md §4.Б, §4.Е): a pose over the mood's for
/// each moment of a walk — «Ретро» waddles, «Пиксель» and the white robots run, «Официант» and «Искра» fly — and for
/// being carried. Worked out from the walk's own time, as the actions are.
enum FigureGait {
    /// How far it turns towards where it goes.
    static func turn(_ gait: CompanionGait) -> CGFloat {
        switch gait {
        case .waddle: 0.55
        case .run: 0.8
        case .fly: 0.5
        case .hop: 0
        }
    }

    static func apply(to pose: FigurePose, moment: CompanionWalk.Moment, gait: CompanionGait) -> FigurePose {
        var p = pose
        switch moment.kind {
        case .scatter:
            // In pixels: the view draws them; the figure itself stands still.
            return p
        case .air:
            p.bodyYaw += turn(gait) * moment.facing
            p.leftRaise += 1.5
            p.rightRaise += 1.5
            p.leftBend += 0.35
            p.rightBend += 0.35
            p.leftLeg += 0.35
            p.rightLeg -= 0.2
            p.squash *= 1.05
            p.eyeOpen = max(p.eyeOpen, 1.1)
            if moment.tumbles {
                // A fall (§4.В): over once round its middle, arms and legs flying.
                let angle = CGFloat(moment.progress) * 2 * .pi, middle: CGFloat = 0.5
                p.lean -= angle
                p.jump += middle * (1 - cos(angle))
                p.dz += middle * sin(angle)
                p.leftRaise += 0.6
                p.rightRaise += 0.6
            }
        case .board, .alight:
            guard let ride = moment.ride else { return p }
            // Into the cabin behind it and out: a turn, a few steps into the depth, a turn back.
            p.bodyYaw += CGFloat(ride.turn) * .pi
            p.dz -= CGFloat(ride.inside) * CompanionRide.depth
            if ride.walking {
                let stride = CGFloat(sin(moment.time * gait.cadence * 2 * .pi))
                p.leftLeg += 0.4 * stride
                p.rightLeg -= 0.4 * stride
                p.roll += 0.08 * stride
                p.leftSwing -= 0.25 * stride
                p.rightSwing += 0.25 * stride
                p.jump += 0.012 * abs(stride)
            } else if ride.inside == 0, ride.turn == 0 {
                // Waiting for the cabin, it looks up at it over its shoulder; when it has gone, after it.
                p.headPitch -= 0.3 * CGFloat(ride.drop * ride.shown)
                p.headYaw += 0.35 * CGFloat(ride.drop * ride.shown)
            }
        case .setUp:
            p = ready(p, tool: moment.tool, time: moment.time, toward: moment.facing)
        case .climb:
            // Turned to the wall, or its back to us where the tool stands in front of a window.
            p.bodyYaw += wallYaw(moment.facing)
            switch moment.tool {
            case .ladder:
                // Rung by rung: a hand and the other foot together, unhurried.
                let step = CGFloat(sin(moment.time * 1.7 * 2 * .pi))
                p = reach(p, left: 0.45 + 0.4 * step, right: 0.45 - 0.4 * step, toward: moment.facing)
                p.leftLeg -= 0.55 * step
                p.rightLeg += 0.55 * step
                p.roll += 0.05 * step
                p.jump += 0.01 * abs(step)
            case .grapnel:
                // Up the rope: both hands over its head, one above the other in turn, the legs round the rope.
                let pull = CGFloat(sin(moment.time * 2.0 * 2 * .pi))
                p = reach(p, left: 0.85 + 0.15 * pull, right: 0.85 - 0.15 * pull, toward: moment.facing)
                p.leftLeg += 0.3 + 0.2 * abs(pull)
                p.rightLeg += 0.3 + 0.2 * abs(pull)
                p.roll += 0.06 * CGFloat(sin(moment.time * 1.3 * 2 * .pi))
                p.squash *= 1 - 0.03 * abs(pull)
            case nil:
                // A low edge, by the hands alone: hand over hand, the legs pushing in turn.
                // Each reach: one arm goes up straight and takes hold, the other bends and pulls the body up to it.
                let reach = CGFloat(sin(moment.time * 2.2 * 2 * .pi))
                p = self.reach(p, left: 0.55 + 0.45 * reach, right: 0.55 - 0.45 * reach, toward: moment.facing)
                p.leftLeg -= 0.55 * reach
                p.rightLeg += 0.55 * reach
                p.roll += 0.07 * reach
                p.jump += 0.02 * abs(reach)
                p.lean += 0.08
                p.headPitch -= 0.2
            }
        case .mantle:
            p = mantle(p, progress: moment.progress, toward: moment.facing, gait: gait, down: moment.descends)
        case .step:
            // Into the stride over the first fifth of a second, so it does not snap.
            let w = CGFloat(FigureAction.smooth(moment.time / 0.2))
            let stride = CGFloat(sin(moment.time * gait.cadence * 2 * .pi))
            p.bodyYaw += turn(gait) * moment.facing * w
            switch gait {
            case .waddle:
                p.leftLeg += 0.4 * stride * w
                p.rightLeg -= 0.4 * stride * w
                p.roll += 0.1 * stride * w
                p.leftSwing -= 0.25 * stride * w
                p.rightSwing += 0.25 * stride * w
                // The arm that comes forward bends a little, as an arm does.
                p.leftBend += (0.3 - 0.25 * stride) * w
                p.rightBend += (0.3 + 0.25 * stride) * w
                p.jump += 0.012 * abs(stride) * w
            case .run:
                p.leftBend += 1.1 * w
                p.rightBend += 1.1 * w
                p.leftLeg += 0.85 * stride * w
                p.rightLeg -= 0.85 * stride * w
                p.leftSwing -= 0.9 * stride * w
                p.rightSwing += 0.9 * stride * w
                p.lean += 0.14 * w
                p.jump += 0.035 * abs(stride) * w
            case .fly:
                p.lean += 0.2 * abs(moment.facing) * w
                p.leftLeg -= 0.3 * w
                p.rightLeg -= 0.3 * w
                p.jump += (0.05 + 0.02 * stride) * w
            case .hop:
                break
            }
            // Just landed: a squash.
            if let landed = moment.landed, landed < 0.18 {
                p.squash *= 1 - 0.14 * CGFloat(sin(landed / 0.18 * .pi))
            }
        }
        return p
    }

    /// Its hands on what it climbs, each `left` / `right` 0…1 up its reach. Seen from the side the arms go forward to
    /// the wall — the upper arm out before it, the forearm up, so they clear its wide head; the hand that reaches is
    /// straighter and higher, the one that pulls is bent and lower. With its back to us they go out and up round
    /// the head instead.
    static func reach(_ pose: FigurePose, left: CGFloat, right: CGFloat, toward: CGFloat) -> FigurePose {
        var p = pose
        if toward == 0 {
            p.leftRaise += 1.75 + 0.7 * left
            p.rightRaise += 1.75 + 0.7 * right
            p.leftBend += 0.9 * (1 - left)
            p.rightBend += 0.9 * (1 - right)
        } else {
            p.leftSwing += 1.1 + 0.9 * left
            p.rightSwing += 1.1 + 0.9 * right
            p.leftBend += 1.25 - 0.75 * left
            p.rightBend += 1.25 - 0.75 * right
            p.leftRaise += 0.18
            p.rightRaise += 0.18
        }
        return p
    }

    /// Over a window's corner (§4.В): hanging by its hands under the edge it pulls itself up until its arms push
    /// down on the edge, throws a leg over, leans onto the top and stands up, turning from the wall to the way it
    /// goes. `down` — the same backwards: it kneels at the edge, lets its legs over and comes down onto its arms.
    static func mantle(_ pose: FigurePose, progress: Double, toward: CGFloat, gait: CompanionGait, down: Bool) -> FigurePose {
        var p = pose
        let k = CGFloat(down ? 1 - progress : progress)
        // The pull: arms straight over its head → bent, hands at the chest.
        let pull = CGFloat(FigureAction.smooth(Double(k) / CompanionWalk.mantlePull))
        // Over the edge: the leg up, the lean, then standing.
        let over = CGFloat(FigureAction.smooth(Double(k - CGFloat(CompanionWalk.mantlePull)) / (1 - CompanionWalk.mantlePull)))
        let up = sin(over * .pi)
        // From the wall to the way it walks on.
        let wall = wallYaw(toward), along = turn(gait) * (toward == 0 ? 0 : toward)
        p.bodyYaw += wall + (along - wall) * over
        // The hands stay on the edge in front of it: over its head while it hangs, at its chest when it has pulled
        // itself up, by its sides when it stands.
        if toward == 0 {
            // Its back to us: the arms out and up round its head, the elbows out as it pushes itself over.
            let raise = 2.45 - 1.25 * pull - 1.0 * over
            p.leftRaise += raise
            p.rightRaise += raise
            p.leftBend += 1.5 * pull * (1 - over)
            p.rightBend += 1.5 * pull * (1 - over)
        } else {
            // From the side: the hands on the edge before it — high while it hangs, at its chest when it is up.
            let swing = 2.0 - 1.1 * pull - 0.7 * over
            p.leftSwing += swing
            p.rightSwing += swing
            let bend = (0.5 + 0.9 * pull) * (1 - over)
            p.leftBend += bend
            p.rightBend += bend
            p.leftRaise += 0.18 * (1 - over)
            p.rightRaise += 0.18 * (1 - over)
        }
        // Hanging, the legs kick for a hold; then the one on the wall's side goes over first.
        let kick = CGFloat(sin(Double(k) * 9)) * (1 - pull)
        p.leftLeg += 0.3 * kick + (toward <= 0 ? 1.25 : 0.35) * up
        p.rightLeg += -0.3 * kick + (toward <= 0 ? 0.35 : 1.25) * up
        p.lean += 0.12 * pull * (1 - over) + 0.4 * up
        p.squash *= 1 - 0.08 * up
        p.headPitch -= 0.3 * (1 - pull)
        return p
    }

    /// How far it turns to climb: to the wall at its side, or right round where what it climbs stands in front.
    static func wallYaw(_ toward: CGFloat) -> CGFloat { toward == 0 ? .pi : 1.25 * toward }

    /// Getting a tool ready (§12, stage 8), `time` seconds in. The ladder: it turns to the wall and pushes the ladder
    /// up with both hands. The grapnel: it looks up and whirls the hook over its head with the hand on the wall's
    /// side, throws it, then turns to the rope and tugs it twice.
    static func ready(_ pose: FigurePose, tool: CompanionTool?, time: TimeInterval, toward: CGFloat) -> FigurePose {
        var p = pose
        guard let tool else { return p }
        let prop = CompanionProp(tool: tool, foot: .zero, height: 0, toward: toward, readyFor: time)
        switch tool {
        case .ladder:
            let turned = CGFloat(FigureAction.smooth(time / 0.25))
            let up = CGFloat(prop.up)
            p.bodyYaw += wallYaw(toward) * turned
            p.leftRaise += (0.7 + 1.3 * up) * turned
            p.rightRaise += (0.7 + 1.3 * up) * turned
            p.leftSwing += 0.5 * turned
            p.rightSwing += 0.5 * turned
            p.headPitch -= 0.25 * up
            // The ladder is up: a small settle.
            let settle = CGFloat(CompanionRide.ramp(time, 0.85, tool.setUp))
            p.squash *= 1 - 0.05 * sin(settle * .pi)
        case .grapnel:
            // The hand on the wall's side: the viewer's right unless the wall is to the left.
            let right = toward >= 0
            let caught = CGFloat(FigureAction.smooth((time - CompanionProp.landed) / 0.25))
            p.headPitch -= 0.3 * (1 - caught)
            p.bodyYaw += wallYaw(toward) * caught
            var arm: CGFloat = 2.3, swing: CGFloat = 0
            if let whirl = prop.whirl {
                swing = 0.45 * CGFloat(sin(whirl * 2 * .pi))
                arm += 0.25 * CGFloat(cos(whirl * 2 * .pi))
                p.lean -= 0.06
                p.roll += (right ? -1 : 1) * 0.04 * CGFloat(sin(whirl * 2 * .pi))
            } else {
                // The throw: the arm goes right up after the hook, the body stretches after it.
                let flight = CGFloat(prop.up)
                arm += 0.7 * flight
                p.squash *= 1 + 0.06 * sin(flight * .pi)
                p.jump += 0.03 * sin(flight * .pi)
            }
            if right {
                p.rightRaise += arm
                p.rightSwing += swing
                p.leftRaise += 2.4 * caught
            } else {
                p.leftRaise += arm
                p.leftSwing += swing
                p.rightRaise += 2.4 * caught
            }
            // The tugs: down on the rope with its weight.
            p.squash *= 1 - 0.05 * abs(CGFloat(prop.tug))
        }
        return p
    }

    /// Sitting on a window's top edge (§4.В, §5): its legs hang over the edge and swing; `typing` — its hands tap as on
    /// a laptop while the agent works.
    static func sitting(_ pose: FigurePose, time: TimeInterval, typing: Bool) -> FigurePose {
        var p = pose
        let swing = CGFloat(sin(time * 2.4))
        p.sit = 1
        p.leftLeg += 0.22 * swing
        p.rightLeg -= 0.22 * swing
        if typing {
            let tap = CGFloat(sin(time * 13))
            // The upper arms a little forward, the forearms over the keys, the fingers tapping in turn.
            p.leftSwing += 0.5 + 0.06 * tap
            p.rightSwing += 0.5 - 0.06 * tap
            p.leftBend += 0.95 + 0.14 * tap
            p.rightBend += 0.95 - 0.14 * tap
            p.leftRaise += 0.02
            p.rightRaise += 0.02
            p.headPitch += 0.22
            p.laptop = 1
        }
        return p
    }

    /// Hanging under a window's bottom edge by its hands (§4.В), swinging.
    static func hanging(_ pose: FigurePose, time: TimeInterval) -> FigurePose {
        var p = pose
        let swing = CGFloat(sin(time * 2.6))
        p.leftRaise += 2.4
        p.rightRaise += 2.4
        p.roll += 0.12 * swing
        p.leftLeg += 0.25 * swing
        p.rightLeg += 0.25 * swing
        return p
    }

    /// Carried by the pointer (§4.Е): it hangs with its arms up and swings its legs.
    static func carried(_ pose: FigurePose, time: TimeInterval) -> FigurePose {
        var p = pose
        let swing = CGFloat(sin(time * 5))
        p.leftRaise += 2.1
        p.rightRaise += 2.1
        p.leftBend += 0.3 + 0.2 * swing
        p.rightBend += 0.3 - 0.2 * swing
        p.leftLeg += 0.4 * swing
        p.rightLeg -= 0.4 * swing
        p.roll += 0.04 * swing
        p.eyeOpen = max(p.eyeOpen, 1.1)
        return p
    }
}
