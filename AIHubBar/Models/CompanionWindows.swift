import CoreGraphics
import Foundation

// Other apps' windows as places to stand (docs/specs/SPEC-companion-life.md §4.В, §6): their frames only — read from
// the system's window list, which needs no permission — never their pictures or titles. Plain values, tested; the list
// is read by `CompanionWindowReader`.

/// One window on the screen, as much of it as Lumen needs. AppKit's coordinates: y grows upwards.
struct CompanionWindow: Equatable, Sendable {
    var id: UInt32
    var pid: Int32
    var frame: CGRect
}

/// A stretch of a window's top edge where Lumen can stand: nothing in front covers it and there is room above.
struct CompanionPerch: Equatable, Sendable {
    var window: UInt32
    /// The top edge: where its feet are.
    var y: CGFloat
    /// The origins it may have along the edge.
    var x: ClosedRange<CGFloat>
    /// The window's own sides, for climbing.
    var left: CGFloat
    var right: CGFloat

    func contains(_ origin: CGPoint) -> Bool {
        abs(origin.y - y) < 1 && x.contains(origin.x)
    }
}

/// The terminals (`TERM_PROGRAM`, as the hooks report it) of this Mac's sessions that ask for a permission, wait for an
/// answer and work — where Lumen goes when something happens (§5).
struct CompanionSessionPrograms: Equatable, Sendable {
    var asking: [String] = []
    var waiting: [String] = []
    var working: [String] = []
    /// The folders the working sessions are in: Lumen sits on such a folder on the desktop (§4.Г).
    var workingFolders: [URL] = []
}

/// How Lumen holds itself where it stands.
enum CompanionStance: Equatable, Sendable {
    case standing
    /// On a window's top edge, its legs over it.
    case sitting
    /// The same, its hands tapping as on a laptop: the agent works.
    case typing
    /// Under a window's bottom edge, by its hands.
    case hanging
    /// Half behind a window's side: the part of its box from that side inwards is not drawn. `fromLeft` — the window
    /// is to its left.
    case peeking(fromLeft: Bool)
}

enum CompanionWindows {
    /// The least a window must be to count (§6).
    static let least = CGSize(width: 200, height: 120)

    /// A window as the system lists it: Quartz coordinates (y from the top of the main screen).
    struct Listed: Equatable, Sendable {
        var id: UInt32
        var pid: Int32
        var layer: Int
        var alpha: Double
        var bounds: CGRect
    }

    /// The windows that count, front first as listed: ordinary ones (layer 0), seen, large enough, not this app's own
    /// and not filling a whole screen. `mainHeight` — the main screen's height, to turn Quartz's y over.
    static func counted(_ listed: [Listed], own: Int32, screens: [CGRect], mainHeight: CGFloat) -> [CompanionWindow] {
        listed.compactMap { window in
            guard window.layer == 0, window.alpha > 0.05, window.pid != own,
                  window.bounds.width >= least.width, window.bounds.height >= least.height else { return nil }
            let frame = CGRect(x: window.bounds.minX, y: mainHeight - window.bounds.maxY,
                               width: window.bounds.width, height: window.bounds.height)
            // Full-screen: it has a screen to itself, there is nothing to stand on.
            if screens.contains(where: { abs($0.width - frame.width) < 2 && abs($0.height - frame.height) < 2 && abs($0.minX - frame.minX) < 2 }) {
                return nil
            }
            return CompanionWindow(id: window.id, pid: window.pid, frame: frame)
        }
    }

    /// Where it can stand on the windows' top edges inside `visible`, for a figure `side` wide and tall: each edge
    /// without the parts a window in front covers, and only with room for the figure above it. `sink` — how far under
    /// the edge its box goes for its feet to be on the edge.
    static func perches(_ windows: [CompanionWindow], visible: CGRect, side: CGFloat, sink: CGFloat = 0) -> [CompanionPerch] {
        var result: [CompanionPerch] = []
        for (index, window) in windows.enumerated() {
            let y = window.frame.maxY
            // Not on the floor itself, and with the whole figure under the menu bar.
            guard y > visible.minY + side * 0.5, y + side <= visible.maxY + 1 else { continue }
            var free: [ClosedRange<CGFloat>] = []
            let lower = max(window.frame.minX, visible.minX), upper = min(window.frame.maxX, visible.maxX)
            if upper - lower >= side { free = [lower...upper] }
            // What stands in front of where the figure would be: from the edge up to its head.
            for front in windows[..<index] where front.frame.minY < y + side * 0.8 && front.frame.maxY > y - 2 {
                free = free.flatMap { cut($0, by: front.frame.minX...front.frame.maxX) }
            }
            for stretch in free where stretch.upperBound - stretch.lowerBound >= side {
                result.append(CompanionPerch(window: window.id, y: y - sink, x: stretch.lowerBound...(stretch.upperBound - side),
                                             left: window.frame.minX, right: window.frame.maxX))
            }
        }
        return result
    }

    /// `range` without `hole`: nothing, one piece or two.
    static func cut(_ range: ClosedRange<CGFloat>, by hole: ClosedRange<CGFloat>) -> [ClosedRange<CGFloat>] {
        guard hole.lowerBound < range.upperBound, hole.upperBound > range.lowerBound else { return [range] }
        var parts: [ClosedRange<CGFloat>] = []
        if hole.lowerBound > range.lowerBound { parts.append(range.lowerBound...hole.lowerBound) }
        if hole.upperBound < range.upperBound { parts.append(hole.upperBound...range.upperBound) }
        return parts
    }

    /// Where it can hang under `window`'s bottom edge by its hands: room for it between the edge and the floor, on the
    /// screen, and nothing in front. Nil when there is no such spot. `chance` (0…1) picks along the edge.
    static func hangSpot(under window: CompanionWindow, in windows: [CompanionWindow], visible: CGRect, side: CGFloat, chance: Double) -> CGPoint? {
        let y = window.frame.minY - side * hangDrop
        guard y >= visible.minY + side * 0.35 else { return nil }
        let lower = max(window.frame.minX, visible.minX), upper = min(window.frame.maxX, visible.maxX) - side
        guard upper >= lower else { return nil }
        let x = lower + (upper - lower) * CGFloat(min(max(chance, 0), 1))
        let box = CGRect(x: x, y: y, width: side, height: side)
        guard let index = windows.firstIndex(of: window), !windows[..<index].contains(where: { $0.frame.intersects(box) }) else { return nil }
        return CGPoint(x: x, y: y)
    }

    /// How far under the edge its origin is while it hangs, in its own sizes: its raised hands reach the edge.
    static let hangDrop: CGFloat = 0.86

    /// Where it can peek from behind `window`'s side on the floor: the window comes down to the floor and stands
    /// taller than the figure there, the spot is on the screen and nothing in front covers it. `fromLeft` — the window
    /// is to its left (it peeks out to the right).
    static func peekSpot(by window: CompanionWindow, in windows: [CompanionWindow], visible: CGRect, side: CGFloat)
        -> (origin: CGPoint, fromLeft: Bool)? {
        guard window.frame.minY <= visible.minY + side * 0.2, window.frame.maxY >= visible.minY + side else { return nil }
        guard let index = windows.firstIndex(of: window) else { return nil }
        let spots = [(CGPoint(x: window.frame.maxX - side / 2, y: visible.minY), true),
                     (CGPoint(x: window.frame.minX - side / 2, y: visible.minY), false)]
        for (origin, fromLeft) in spots {
            let box = CGRect(origin: origin, size: CGSize(width: side, height: side))
            guard box.minX >= visible.minX, box.maxX <= visible.maxX,
                  !windows[..<index].contains(where: { $0.frame.intersects(box) }) else { continue }
            return (origin, fromLeft)
        }
        return nil
    }

    /// Let go of at `origin` (§12, stage 9): the edge it was put on — its feet within a third of its size of the edge,
    /// its middle over the stretch it can stand on; the nearest of several — and where it sits on it.
    static func put(at origin: CGPoint, on perches: [CompanionPerch], side: CGFloat) -> (perch: CompanionPerch, origin: CGPoint)? {
        let near = perches.filter { perch in
            abs(origin.y - perch.y) <= side / 3 && origin.x >= perch.x.lowerBound - side / 2 && origin.x <= perch.x.upperBound + side / 2
        }
        guard let perch = near.min(by: { abs(origin.y - $0.y) < abs(origin.y - $1.y) }) else { return nil }
        return (perch, CGPoint(x: min(max(origin.x, perch.x.lowerBound), perch.x.upperBound), y: perch.y))
    }

    /// The perch under `origin`, when it still stands on one.
    static func perch(under origin: CGPoint, in perches: [CompanionPerch]) -> CompanionPerch? {
        perches.first { $0.contains(origin) }
    }

    /// The perch on `window` nearest to `x`, and the origin on it nearest to `x`.
    static func spot(on window: UInt32, near x: CGFloat, in perches: [CompanionPerch]) -> (perch: CompanionPerch, origin: CGPoint)? {
        let own = perches.filter { $0.window == window }
        guard let perch = own.min(by: { distance(x, $0.x) < distance(x, $1.x) }) else { return nil }
        return (perch, CGPoint(x: min(max(x, perch.x.lowerBound), perch.x.upperBound), y: perch.y))
    }

    private static func distance(_ x: CGFloat, _ range: ClosedRange<CGFloat>) -> CGFloat {
        max(range.lowerBound - x, 0, x - range.upperBound)
    }

    /// The frontmost counted window of the app with `pid`: where its session is, as far as Lumen can tell (§5).
    static func front(of pid: Int32, in windows: [CompanionWindow]) -> CompanionWindow? {
        windows.first { $0.pid == pid }
    }

    /// The apps a session's terminal may be, by the `TERM_PROGRAM` its hooks reported (§5). Empty — not known: Lumen
    /// then knocks on the glass where it stands and never guesses.
    static func bundleIDs(termProgram: String?) -> [String] {
        switch termProgram?.lowercased() {
        case "apple_terminal": ["com.apple.Terminal"]
        case "iterm.app": ["com.googlecode.iterm2"]
        case "ghostty": ["com.mitchellh.ghostty"]
        case "warpterminal": ["dev.warp.Warp-Stable", "dev.warp.Warp"]
        case "wezterm": ["com.github.wez.wezterm"]
        case "kitty": ["net.kovidgoyal.kitty"]
        case "hyper": ["co.zeit.hyper"]
        case "zed": ["dev.zed.Zed"]
        case "claude-desktop": ["com.anthropic.claudefordesktop"]
        // VS Code and the editors made from it all say «vscode»: whichever of them is running, if only one is.
        case "vscode": ["com.microsoft.VSCode", "com.todesktop.230313mzl4w4u92", "com.exafunction.windsurf", "com.microsoft.VSCodeInsiders"]
        default: []
        }
    }
}
