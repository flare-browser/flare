import Foundation

/// "3 of 12" in the find bar. WebKit moves between matches but does not count them, so Flare counts the page's visible
/// text separately and follows the moves itself. It is a best effort: matches inside frames or form fields are not
/// counted, and clicking elsewhere in the page is not seen.
struct FindPosition: Equatable {
    static let countLimit = 1000

    /// Matches counted in the page's visible text; nil before counting finishes.
    var count: Int?
    /// 1-based index of the highlighted match; 0 when none.
    var index = 0

    /// A new search highlighted the first match from the top of the selection.
    mutating func restart(count: Int?, found: Bool) {
        self.count = count
        index = found && (count ?? 0) > 0 ? 1 : 0
    }

    mutating func move(backwards: Bool, found: Bool) {
        guard found, let count, count > 0 else { index = 0; return }
        if index == 0 { index = backwards ? count : 1; return }
        index = backwards ? (index - 2 + count) % count + 1 : index % count + 1
    }

    /// The label, or nil when there is nothing meaningful to show.
    var label: String? {
        guard let count, count > 0, index > 0 else { return nil }
        return count >= Self.countLimit ? "\(index) of \(Self.countLimit)+" : "\(index) of \(count)"
    }
}
