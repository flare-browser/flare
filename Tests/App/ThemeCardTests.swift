import AppKit
import SwiftUI
import Foundation

// The floating theme card beside the Create Space panel's theme row, the Library column's own
// landing, and the Downloads window taking the Space theme of the window that opened them. Windowless: no window,
// panel or Chromium is opened. The layout owner is private to LayoutBridge.swift, so the theme-source rule is checked in
// source (a text check, not a runtime one).

@MainActor
func runThemeCardTests() {
    themeCardPlacementTests()
    themeCardEscapeTests()
    landingTests()
    themeSourceTests()
}

@MainActor private func themeCardPlacementTests() {
    typealias P = ChromiumAnchoredPlacement
    typealias M = ChromiumNewSpaceThemeCardMetrics
    check(M.width == 207 && M.height == 296 && M.edge == .leading, "the card is 207 x 296 with the arrow on its left")
    let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
    let size = CGSize(width: M.width + P.arrowHeight, height: M.height)
    // The theme row sits in the sidebar at the window's left, the card goes right of it.
    let row = CGRect(x: 8, y: 400, width: 230, height: 37)
    let beside = P.place(anchor: row, size: size, edge: .leading, visible: screen)
    check(beside.frame.minX == row.maxX + P.gap && beside.frame.size == size, "the card stands to the right of the row")
    check(abs(beside.frame.midY - row.midY) < 0.01, "and is centred on it")
    let fromTop = beside.frame.maxY - row.midY
    check(abs(beside.arrowX - fromTop) < 0.01, "the arrow points at the row's centre, measured from the card's top")
    let low = row.offsetBy(dx: 0, dy: -380)
    let clamped = P.place(anchor: low, size: size, edge: .leading, visible: screen)
    check(clamped.frame.minY == P.margin, "near the screen's foot the card stays on screen")
    check(clamped.arrowX >= P.radius + P.arrowHalfWidth && clamped.arrowX <= size.height - P.radius - P.arrowHalfWidth && clamped.arrowX > fromTop,
          "its arrow slides down toward the row but stays clear of the rounded corners")
    let far = P.place(anchor: CGRect(x: 1300, y: 400, width: 230, height: 37), size: size, edge: .leading, visible: screen)
    check(far.frame.maxX <= screen.maxX - P.margin, "a card that does not fit to the right is pulled in")
    let top = P.place(anchor: CGRect(x: 400, y: 700, width: 30, height: 28), size: CGSize(width: 288, height: 400), edge: .top, visible: screen)
    check(top.frame.minX == 400 + 15 - 144, "the top and bottom placements are unchanged")

    let rect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
    let shape = ChromiumBubbleShape(edge: .leading, arrowX: 100).path(in: rect).boundingRect
    check(abs(shape.minX) < 0.01 && abs(shape.maxX - rect.maxX) < 0.01 && abs(shape.maxY - rect.maxY) < 0.01, "the leading bubble fills its frame, the arrow tip on the left edge")
}

@MainActor private func themeCardEscapeTests() {
    let suite = "flare.theme-card.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { check(false, "a scratch defaults suite opens"); return }
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ChromiumCustomThemeStore(defaults: defaults)
    let draft = ChromiumNewSpaceDraft(store: store)
    let panel = ChromiumAnchoredPanel()
    check(panel.escape == nil && !panel.isOpen, "an anchored panel has no Escape handler until a card sets one")
    // The card's rule: Escape consumed while the designer or a pending delete is open, else the card closes.
    let consumed: @MainActor (ChromiumNewSpaceDraft, TimeInterval) -> Bool = { $0.escape(now: Date(timeIntervalSinceNow: $1)) != .cancelPanel }
    draft.openCustom()
    check(draft.pickerOpen && consumed(draft, 1) && !draft.pickerOpen, "Escape in the open card collapses the designer and keeps the card")
    check(!consumed(draft, 2), "the next Escape closes the card")
    let id = UUID()
    draft.pendingDelete = id
    check(draft.escape(now: Date().addingTimeInterval(5)) == .collapsedPicker && draft.pendingDelete == nil, "a pending delete badge collapses first")
}

@MainActor private func landingTests() {
    let flag = Flag()
    flag.land(reduced: true)
    check(flag.on, "a drop lands at once")
    check(spin(timeout: 3) { !flag.on }, "and settles back after the landing hold")
    let source = (try? String(contentsOfFile: "App/Library/LibrarySpacesView.swift", encoding: .utf8)) ?? ""
    check(source.contains("landed.land(reduced: reduced)") && source.contains("@StateObject private var landed"), "the Library column's own drop plays the landing")
    let drag = (try? String(contentsOfFile: "App/Spaces/SpaceDragViews.swift", encoding: .utf8)) ?? ""
    check(drag.contains("landed.land(reduced: reduced)") && !drag.contains("private func land()"), "the list drops share the one landing")
}

@MainActor private func themeSourceTests() {
    let bridge = (try? String(contentsOfFile: "App/Bridge/LayoutBridge.swift", encoding: .utf8)) ?? ""
    check(bridge.contains("func theme(window id: UUID)"), "a window's Space theme has one owner")
    check(bridge.contains("layoutWindowID(window, count).flatMap { owner.theme(window: $0) }"), "Downloads takes the theme of the window that opened it")
    check(!bridge.contains("theme: isPrivate ? nil : owner.activeTheme) { action, record in"), "Downloads no longer reads the last active window's theme")
}
