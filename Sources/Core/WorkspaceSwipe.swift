import Foundation

/// One precise trackpad gesture. Horizontal intent locks only after directional slop; momentum never starts a swipe.
struct WorkspaceSwipe: Equatable {
    enum Axis: Equatable { case undecided, horizontal, vertical }
    private(set) var axis = Axis.undecided
    private(set) var x = 0.0
    private(set) var y = 0.0
    private(set) var active = false
    mutating func begin() { self = WorkspaceSwipe(); active = true }
    mutating func change(dx: Double, dy: Double) {
        guard active, dx.isFinite, dy.isFinite else { return }
        x = min(2000, max(-2000, x + dx)); y = min(2000, max(-2000, y + dy))
        if axis == .undecided, max(abs(x), abs(y)) >= 10 {
            if abs(x) > abs(y) * 1.35 { axis = .horizontal }
            else if abs(y) > abs(x) * 1.15 { axis = .vertical }
        }
    }
    /// Negative horizontal scrolling moves to the next workspace. Edges do not wrap.
    func destination(index: Int, count: Int, width: Double) -> Int? {
        guard active, axis == .horizontal, count > 1, (0..<count).contains(index), width.isFinite, width > 0,
              abs(x) >= min(90, max(45, width * 0.25)) else { return nil }
        let target = index + (x < 0 ? 1 : -1)
        return (0..<count).contains(target) ? target : nil
    }
    func translation(index: Int, count: Int, width: Double) -> Double {
        guard active, axis == .horizontal, width.isFinite, width > 0 else { return 0 }
        let atEdge = (index == 0 && x > 0) || (index == count - 1 && x < 0)
        return atEdge ? x * 0.18 : min(width * 0.95, max(-width * 0.95, x))
    }
    mutating func cancel() { self = WorkspaceSwipe() }
}
