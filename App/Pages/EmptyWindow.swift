import Foundation

/// A Flare window never closes because its last tab did. Chromium closes a window whose last tab closes and the engine cannot
/// change that, so native keeps one record-less placeholder tab alive behind the empty-state cover (the blank screen the
/// Create a Space panel uses). Closing the window itself, or quitting, still closes everything. No @State; macOS 13.
enum ChromiumEmptyWindow {
    /// Whether closing `closing` would leave a saved window with no page, so a placeholder must exist first.
    /// `live` is every page the window holds; `saved` is a normal (non-private, non-blank) Flare window.
    static func needsPlaceholder(live: [Int], closing: Set<Int>, saved: Bool, windowClosing: Bool, quitting: Bool) -> Bool {
        guard saved, !windowClosing, !quitting, !live.isEmpty else { return false }
        return live.allSatisfy { closing.contains($0) }
    }
    /// The window shows the empty state while only its placeholder remains (no page has a saved record).
    static func showsEmptyState(placeholders: Int, recordedPages: Int) -> Bool { placeholders > 0 && recordedPages == 0 }
    /// The placeholder is retired once the window has a real page again.
    static func retiresPlaceholder(placeholders: Int, recordedPages: Int) -> Bool { placeholders > 0 && recordedPages > 0 }
}

@_cdecl("FlareWindowNeedsPlaceholder")
public func flareWindowNeedsPlaceholder(_ live: UnsafePointer<Int32>?, _ liveCount: Int32, _ closing: UnsafePointer<Int32>?, _ closingCount: Int32,
                                        _ saved: Bool, _ windowClosing: Bool, _ quitting: Bool) -> Bool {
    let all = live.map { Array(UnsafeBufferPointer(start: $0, count: Int(max(0, liveCount)))).map(Int.init) } ?? []
    let ids = closing.map { Set(UnsafeBufferPointer(start: $0, count: Int(max(0, closingCount))).map(Int.init)) } ?? []
    return ChromiumEmptyWindow.needsPlaceholder(live: all, closing: ids, saved: saved, windowClosing: windowClosing, quitting: quitting)
}

@_cdecl("FlareEmptyWindowShows")
public func flareEmptyWindowShows(_ placeholders: Int32, _ recordedPages: Int32) -> Bool {
    ChromiumEmptyWindow.showsEmptyState(placeholders: Int(placeholders), recordedPages: Int(recordedPages))
}

@_cdecl("FlareEmptyWindowRetires")
public func flareEmptyWindowRetires(_ placeholders: Int32, _ recordedPages: Int32) -> Bool {
    ChromiumEmptyWindow.retiresPlaceholder(placeholders: Int(placeholders), recordedPages: Int(recordedPages))
}
