import Foundation

/// How often `PointerMoves` asks where the pointer is: often while it moves near something that follows it, seldom
/// while it rests far away. Near, a rest is still asked 30 times a second — a click on Lumen right after a small move
/// has to find its window taking the mouse already.
enum PointerPace {
    /// The pointer counts as moving for this long after its last move.
    static let moving: TimeInterval = 1
    /// After this long at rest far away it is asked least often.
    static let resting: TimeInterval = 5

    static func interval(sinceMove: TimeInterval, near: Bool) -> TimeInterval {
        if near { return sinceMove < moving ? 1.0 / 60 : 1.0 / 30 }
        if sinceMove < moving { return 1.0 / 20 }
        return sinceMove < resting ? 1.0 / 10 : 1.0 / 4
    }
}

/// A value that is costly to read and changes slowly, read again only after `life` seconds.
struct Remembered<Value> {
    let life: TimeInterval
    private var value: Value?
    private var readAt: Date?

    init(life: TimeInterval) { self.life = life }

    mutating func value(now: Date, read: () -> Value) -> Value {
        if let value, let readAt, now.timeIntervalSince(readAt) < life, now >= readAt { return value }
        let fresh = read()
        value = fresh
        readAt = now
        return fresh
    }
}
