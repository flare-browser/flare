import Foundation

/// Several sidebar rows chosen at once: ⌘-click toggles one, ⇧-click takes a range from the anchor, and a plain click
/// goes back to a single selection. The page shown never changes while choosing. Rules are the WebKit app's.
struct SidebarMultiSelection: Equatable {
    /// The chosen rows in sidebar order.
    private(set) var chosen: [UUID] = []
    /// The row ⇧-click ranges from: the last row added, or the last still chosen after one is removed.
    private(set) var anchor: UUID?

    var count: Int { chosen.count }
    func contains(_ id: UUID) -> Bool { chosen.contains(id) }

    /// A click on a row of `order` (the sidebar's rows, top to bottom) while `selected` is shown. Returns true when
    /// the click changed the multiple selection instead of selecting a page.
    mutating func click(_ id: UUID, order: [UUID], selected: UUID?, command: Bool, shift: Bool) -> Bool {
        guard order.contains(id) else { clear(); return false }
        if command {
            var set = Set(chosen.isEmpty ? [selected].compactMap { $0 }.filter(order.contains) : chosen)
            let removing = set.contains(id)
            if removing { set.remove(id) } else { set.insert(id) }
            chosen = order.filter(set.contains)
            anchor = removing ? chosen.last : id
            return true
        }
        if shift, let from = (anchor ?? selected).flatMap(order.firstIndex(of:)), let to = order.firstIndex(of: id) {
            chosen = Array(order[min(from, to)...max(from, to)])
            if anchor == nil { anchor = order[from] }
            return true
        }
        clear()
        return false
    }

    mutating func clear() {
        if !chosen.isEmpty { chosen = [] }
        anchor = nil
    }

    /// Drops rows that are no longer in the sidebar.
    mutating func prune(to order: [UUID]) {
        let kept = chosen.filter(order.contains)
        if kept != chosen { chosen = kept }
        if let anchor, !order.contains(anchor) { self.anchor = nil }
        if chosen.isEmpty { anchor = nil }
    }

    /// What a drag of `id` carries: every chosen row when it is one of several, in `order`, otherwise just itself.
    func dragGroup(for id: UUID, order: [UUID]) -> [UUID] {
        chosen.count > 1 && chosen.contains(id) ? order.filter(chosen.contains) : [id]
    }
}
