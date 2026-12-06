import AppKit

/// The pointer's moves for the windows that follow it anywhere on screen: Lumen and the notch island.
///
/// A global monitor for `.mouseMoved` makes the window server send the app every move of the mouse, wherever it is.
/// On 0.17.0-beta.24 that alone took about 5 % of a core while the person worked with the mouse. This asks where the
/// pointer is instead (`PointerPace`): 60 times a second while it moves near a watcher, 4 while it rests far away.
/// Clicks and drags still come from each watcher's own monitor — they are few.
@MainActor
final class PointerMoves {
    static let shared = PointerMoves()

    private struct Watcher {
        /// Whether the point is close enough to what the watcher shows to matter at once.
        let near: (CGPoint) -> Bool
        let moved: () -> Void
    }

    private var watchers: [UUID: Watcher] = [:]
    private var task: Task<Void, Never>?
    private var last: CGPoint?
    private var lastMove = Date.distantPast

    /// `moved` is called on the main actor after the pointer changed its place. Keep the id for `stop`.
    func watch(near: @escaping (CGPoint) -> Bool, moved: @escaping () -> Void) -> UUID {
        let id = UUID()
        watchers[id] = Watcher(near: near, moved: moved)
        if task == nil { start() }
        return id
    }

    func stop(_ id: UUID) {
        watchers[id] = nil
        guard watchers.isEmpty else { return }
        task?.cancel()
        task = nil
        last = nil
    }

    private func start() {
        task = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let point = NSEvent.mouseLocation
                let now = Date.now
                if point != last {
                    let first = last == nil
                    last = point
                    lastMove = now
                    if !first { for watcher in watchers.values { watcher.moved() } }
                }
                let near = watchers.values.contains { $0.near(point) }
                let wait = PointerPace.interval(sinceMove: now.timeIntervalSince(lastMove), near: near)
                // The slow turns may be put together with other timers; the fast ones are kept on time.
                try? await Task.sleep(for: .seconds(wait), tolerance: .seconds(wait >= 0.1 ? wait / 4 : 0))
            }
        }
    }
}
