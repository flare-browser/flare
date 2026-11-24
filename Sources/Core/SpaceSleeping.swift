import Foundation

/// How long a Space can sit unused before its live pages are discarded ("Space pausing"). The tab rows stay and
/// each page loads again when chosen. Global; separate from Auto-Archive, which removes the rows.
enum SpaceSleepInterval: String, Codable, CaseIterable, Equatable {
    case never, minutes30, hour1, hours4

    var seconds: TimeInterval? {
        switch self {
        case .never: return nil
        case .minutes30: return 30 * 60
        case .hour1: return 3600
        case .hours4: return 4 * 3600
        }
    }

    var displayName: String {
        switch self {
        case .never: return "Never"
        case .minutes30: return "After 30 minutes"
        case .hour1: return "After 1 hour"
        case .hours4: return "After 4 hours"
        }
    }
}

/// One live page as the Space-sleep rule sees it.
struct SpaceSleepPage: Equatable {
    var record: UUID
    /// The Space the page belongs to; nil for Favorites (shared by every Space) and anything unplaced. Those neither sleep
    /// nor keep a Space awake.
    var space: UUID?
    /// Seconds since the page was last on screen.
    var idle: TimeInterval
    /// On screen, loading or being opened.
    var busy: Bool
    var playing: Bool
    var inSplit: Bool
    /// The page has something to come back to (the existing unload rules for blank, pinned and archived records).
    var restorable: Bool
}

enum ChromiumSpaceSleep {
    /// The records whose pages to discard: those of a Space with no page used within `interval`, unless it is on screen in a
    /// window. A Space with a page that is loading, on screen or playing media stays awake whole; a page in a split, or
    /// with nothing to come back to, is never discarded.
    static func sleeping(pages: [SpaceSleepPage], visibleSpaces: Set<UUID>, interval: SpaceSleepInterval) -> Set<UUID> {
        guard let seconds = interval.seconds else { return [] }
        let bySpace = Dictionary(grouping: pages.filter { $0.space != nil }, by: { $0.space! })
        var asleep = Set<UUID>()
        for (space, members) in bySpace where !visibleSpaces.contains(space) {
            let awake = members.contains { $0.busy || $0.playing || !$0.idle.isFinite || $0.idle < seconds }
            if awake { continue }
            for page in members where !page.inSplit && page.restorable { asleep.insert(page.record) }
        }
        return asleep
    }
}
