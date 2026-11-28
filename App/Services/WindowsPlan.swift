import Foundation

/// Rules for multiple windows. Pure: callers pass facts.
enum WindowsPlan {
    /// Summary of an open window for the Library / overview.
    struct WindowSummary: Identifiable, Equatable {
        var id: UUID
        var title: String
        var spaceName: String
        var tabCount: Int
        var isCurrent: Bool
    }

    /// Whether a page can move to a new window of its Space. CEF cannot re-parent a live browser, so the move opens the
    /// page's address in the new window and closes the old tab: a private page never leaves its window, a page with no
    /// web address has nothing to open, and the Space's last tab stays (Duplicate covers that case).
    static func canMoveToNewWindow(isPrivate: Bool, address: String?, pageCount: Int) -> Bool {
        !isPrivate && address != nil && pageCount > 1
    }

    /// Summarizes open windows for inspection and switching.
    static func summarize(windows: [(id: UUID, title: String, spaceName: String, tabCount: Int)], currentWindow: UUID?) -> [WindowSummary] {
        windows.map { WindowSummary(id: $0.id, title: $0.title, spaceName: $0.spaceName, tabCount: $0.tabCount, isCurrent: $0.id == currentWindow) }
    }
}
