import AppKit

/// Tab-key order for Flare's own panels. The pure rules are here so they can be tested without a window.
///
/// Every panel is one hosting view in its own window, so its loop is the controls in reading order (top to bottom, left to
/// right) and wraps inside the window. The command bar and find bar sit over the page, where an unhandled Tab would move into
/// Chromium's view behind them; their text fields take Tab themselves and keep it inside the bar.
enum ChromiumKeyLoop {
    /// The next stop in a wrapping loop of `count` stops; nil when there is none. An unknown position enters at an end.
    static func step(from index: Int?, count: Int, backwards: Bool) -> Int? {
        guard count > 0 else { return nil }
        guard let index, (0..<count).contains(index) else { return backwards ? count - 1 : 0 }
        return (index + (backwards ? count - 1 : 1)) % count
    }

    enum PaletteTab: Equatable {
        /// Replace the typed text: a site-search keyword was typed, so Tab starts that search ("yt" becomes "yt ").
        case completeKeyword(String)
        /// Move the highlighted result.
        case select(Int)
        case none
    }

    /// What Tab does in the command bar. `first` is the top result's kind and id. A keyword-only site-search result has the id
    /// `site:<uuid>` (a result for typed text adds `:<query>`), the same rule the WebKit app's `completeKeyword` applies.
    static func paletteTab(query: String, first: (kind: String, id: String)?, selection: Int, count: Int, backwards: Bool) -> PaletteTab {
        if !backwards, !query.hasSuffix(" "), let first, first.kind == "siteSearch",
           first.id.hasPrefix("site:"), first.id.filter({ $0 == ":" }).count == 1 {
            return .completeKeyword(query.trimmingCharacters(in: .whitespacesAndNewlines) + " ")
        }
        guard let next = step(from: selection, count: count, backwards: backwards) else { return .none }
        return .select(next)
    }

    /// Whether Shift is held for the key being handled.
    @MainActor static var shiftIsDown: Bool { NSApp.currentEvent?.modifierFlags.contains(.shift) ?? false }

    /// Gives a panel window a loop that follows reading order and starts at its content, so Tab and Shift-Tab never wander to
    /// a view outside the panel.
    @MainActor static func configure(_ window: NSWindow) {
        window.autorecalculatesKeyViewLoop = true
        window.initialFirstResponder = window.contentView
    }
}
