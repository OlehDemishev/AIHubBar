import CoreGraphics
import Foundation

// The Dock's and the desktop's icons as places to sit (docs/specs/SPEC-companion-life.md §4.Г, §5, §6): where each is
// and whose it is, read through Accessibility by `CompanionIconReader` — only with that permission, and nothing else
// of the Dock or Finder is read. Plain values, tested.

/// One icon. AppKit's coordinates: y grows upwards.
struct CompanionIcon: Equatable, Sendable {
    enum Kind: Equatable, Sendable { case app, folder, other }

    var frame: CGRect
    var kind: Kind
    /// The app's bundle or the folder.
    var url: URL?
    var bundleID: String?
    var isRunning = false
}

enum CompanionIcons {
    /// Accessibility counts y from the top of the main screen.
    static func flipped(_ rect: CGRect, mainHeight: CGFloat) -> CGRect {
        CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    /// The Dock stands at a side of the screen: its icons are one above another.
    static func isVertical(_ icons: [CompanionIcon]) -> Bool {
        guard let first = icons.first, let last = icons.last, icons.count > 1 else { return false }
        return abs(last.frame.midY - first.frame.midY) > abs(last.frame.midX - first.frame.midX)
    }

    /// Where it sits on an icon, for a figure `side` wide whose box goes `sink` under its feet. On a Dock along the
    /// bottom and on the desktop — on the icon's top edge, in its middle. On a Dock at a side there is another icon
    /// right above, so it sits on the icon's inner corner instead: half over the icon, half over the desktop.
    static func seat(on icon: CGRect, vertical: Bool, screen: CGRect, side: CGFloat, sink: CGFloat) -> CGPoint {
        guard vertical else {
            let x = min(max(icon.midX - side / 2, screen.minX - side * 0.3), screen.maxX - side * 0.7)
            return CGPoint(x: x, y: icon.maxY - sink)
        }
        let left = icon.midX < screen.midX
        return CGPoint(x: (left ? icon.maxX : icon.minX) - side / 2, y: icon.midY - sink)
    }

    /// The apps' icons that stand together, to hop over: `count` neighbours (fewer when the Dock has fewer), `chance`
    /// (0…1) picking where the run starts.
    static func run(of icons: [CompanionIcon], count: Int, chance: Double) -> [CompanionIcon] {
        let apps = icons.filter { $0.kind == .app }
        guard apps.count > count else { return apps }
        let start = min(Int(Double(apps.count - count + 1) * min(max(chance, 0), 1)), apps.count - count)
        return Array(apps[start..<(start + count)])
    }

    /// The Dock's icon of one of these apps: the session's terminal, when it is not known which window is its (§5).
    static func icon(of bundleIDs: [String], in dock: [CompanionIcon]) -> CompanionIcon? {
        let found = dock.filter { icon in icon.kind == .app && icon.bundleID.map(bundleIDs.contains) == true }
        // Two of them in the Dock: it cannot tell which, and never guesses.
        return found.count == 1 ? found[0] : nil
    }

    /// The desktop's icon of the folder a session works in: that folder itself or one it is inside of (§4.Г).
    static func icon(of folder: URL, in desktop: [CompanionIcon]) -> CompanionIcon? {
        let path = folder.standardizedFileURL.path
        return desktop.first { icon in
            guard icon.kind == .folder, let own = icon.url?.standardizedFileURL.path, own.count > 1 else { return false }
            return path == own || path.hasPrefix(own.hasSuffix("/") ? own : own + "/")
        }
    }

    /// The pointer goes to the icons it covers (§7): it steps aside.
    static func crowds(_ pointer: CGPoint, seat: CGRect, icon: CGRect) -> Bool {
        seat.union(icon).insetBy(dx: -24, dy: -24).contains(pointer)
    }

    /// Under the menu bar beside AI Hub Bar's own item (§4.Г): hanging from the bar's lower edge, clear of the notch
    /// and of the screen's sides. `item` — the item's frame, `bottom` — the menu bar's lower edge.
    static func spot(by item: CGRect, bottom: CGFloat, screen: CGRect, side: CGFloat, drop: CGFloat) -> CGPoint {
        let x = min(max(item.midX - side / 2, screen.minX), screen.maxX - side)
        return CGPoint(x: x, y: bottom - side * drop)
    }

    /// Under the island (§4.Г): where it leaps to before it goes in. `notch` — the notch, or the pill under the menu bar.
    static func dive(into notch: CGRect, side: CGFloat) -> CGPoint {
        CGPoint(x: notch.midX - side / 2, y: notch.minY - side * 0.8)
    }
}

extension CompanionWalk {
    /// To a seat on an icon and on over `hops` more (§4.Г): along the floor to a step from it and a hop onto it — or,
    /// where the Dock stands at a side (`wall`: the x of the Dock's inner edge, and `toward` 1 when the icons are to
    /// its right, −1 to its left), up that edge — by a ladder or a grapnel's rope (`CompanionTool`), as to an icon up on
    /// the desktop — then a hop to each next icon. Those that fly go
    /// straight, «Пиксель» goes far in pixels.
    static func plan(from: CGPoint, toSeat seat: CGPoint, hops: [CGPoint] = [], floor: CGFloat, gait: CompanionGait,
                     wall: (x: CGFloat, toward: CGFloat)? = nil, side: CGFloat, reach: ClosedRange<CGFloat>) -> CompanionWalk {
        var legs: [Leg] = []
        let distance = hypot(seat.x - from.x, seat.y - from.y)
        if distance >= 1 {
            if gait == .fly {
                legs = plan(from: from, to: seat, floor: floor, gait: gait).legs
            } else if gait == .run, distance > scatterBeyond {
                legs = [Leg(kind: .scatter, from: from, to: seat, duration: 0.9)]
            } else {
                let direction: CGFloat = seat.x >= from.x ? 1 : -1
                // An icon up a Dock at a side is climbed by the Dock's edge; one up on the desktop — by a tool stood
                // under it; a low one is hopped onto.
                let climbs = seat.y - floor > side && (wall != nil || CompanionTool.pick(height: seat.y - floor, side: side) != nil)
                // At the wall it stands close to it, as at a window's side; under an icon up on the desktop; otherwise
                // a step short of the icon.
                let foot = if let wall, climbs {
                    CGPoint(x: wall.x - side * (wall.toward < 0 ? 0.38 : 0.62), y: floor)
                } else if climbs {
                    CGPoint(x: min(max(seat.x, reach.lowerBound), reach.upperBound), y: floor)
                } else {
                    CGPoint(x: min(max(seat.x - direction * leap, reach.lowerBound), reach.upperBound), y: floor)
                }
                legs = plan(from: from, to: foot, floor: floor, gait: gait).legs
                var here = foot
                if climbs {
                    let hands = CGPoint(x: foot.x, y: seat.y - side * 0.3)
                    legs += climb(from: foot, to: hands, toward: wall?.toward ?? 0, height: seat.y - floor, side: side)
                    here = hands
                }
                legs.append(Leg(kind: .air, from: here, to: seat, duration: airTime(from: here, to: seat, rise: 20), rise: 20))
            }
        }
        var here = seat
        for next in hops where hypot(next.x - here.x, next.y - here.y) >= 1 {
            legs.append(gait == .fly ? Leg(kind: .step, from: here, to: next, duration: 0.5)
                : Leg(kind: .air, from: here, to: next, duration: airTime(from: here, to: next, rise: 18), rise: 18))
            here = next
        }
        return CompanionWalk(gait: gait, legs: legs)
    }
}
