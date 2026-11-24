import Combine
import Foundation

/// What a swipe needs to know about the Space strip at one instant. The owner reads it fresh for every step,
/// so a Space switched, inserted or removed elsewhere is seen before anything is shown or committed.
struct WorkspaceSwipeContext: Equatable {
    /// Stable identity of the Space the gesture started on.
    var space: UUID
    var index: Int
    var count: Int
    /// Width of one page; it sets the commit threshold and the drag limit.
    var width: Double
}

/// Engine-independent owner of one sidebar Space swipe. Gesture semantics live in `WorkspaceSwipe`; this adds
/// origin identity, presentation values and a single commit. Hosts supply `context` and `commit`.
@MainActor
class WorkspaceSwipeModel: ObservableObject {
    @Published private(set) var swipe = WorkspaceSwipe()
    /// The Space the active gesture started on. A different current Space makes the gesture stale.
    private(set) var origin: UUID?
    /// Nil means the strip is unknown or unavailable; an active gesture is then cancelled, never committed.
    var context: () -> WorkspaceSwipeContext?
    /// Receives the target index and the fresh context it was computed from, at most once per gesture.
    var commit: (Int, WorkspaceSwipeContext) -> Void

    init(context: @escaping () -> WorkspaceSwipeContext? = { nil },
         commit: @escaping (Int, WorkspaceSwipeContext) -> Void = { _, _ in }) {
        self.context = context
        self.commit = commit
    }

    var isHorizontal: Bool { swipe.active && swipe.axis == .horizontal }
    /// Horizontal page displacement, or 0 when the gesture no longer belongs to the current Space.
    var translation: Double {
        guard let current = live() else { return 0 }
        return swipe.translation(index: current.index, count: current.count, width: current.width)
    }
    /// Fractional index for a selection highlight that follows the finger.
    var highlightedIndex: Double {
        guard let current = context(), current.count > 0 else { return 0 }
        let shift = current.width > 0 && current.space == origin
            ? swipe.translation(index: current.index, count: current.count, width: current.width) / current.width : 0
        return min(Double(current.count - 1), max(0, Double(current.index) - shift))
    }

    func begin() { origin = context()?.space; swipe.begin() }
    /// Returns whether the gesture has locked horizontally, i.e. whether the host should consume the event.
    @discardableResult func change(dx: Double, dy: Double) -> Bool {
        guard live() != nil else { cancel(); return false }
        swipe.change(dx: dx, dy: dy)
        return isHorizontal
    }
    func end(cancelled: Bool = false) {
        let current = cancelled ? nil : live()
        let target = current.flatMap { swipe.destination(index: $0.index, count: $0.count, width: $0.width) }
        cancel()
        if let target, let current { commit(target, current) }
    }
    func cancel() { swipe.cancel(); origin = nil }

    private func live() -> WorkspaceSwipeContext? {
        guard let origin, let current = context(), current.space == origin else { return nil }
        return current
    }
}
