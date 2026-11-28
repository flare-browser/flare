import Foundation

// Wider sidebar resize hit band, saved-theme keys without onKeyPress, and no system focus ring on the page card.
@MainActor
func runSidebarResizeBandTests() {
    typealias M = ChromiumWindowMetrics
    check(M.resizeHitWidth == 12, "the resize hit band is 12 pt")
    check(M.resizeHitInside == M.resizeHitWidth / 2 && M.resizeHitInside < 13, "the band is centred on the edge and its inner half clears the row close button")
    let band = M.resizeHitRect(sidebar: 260, height: 800)
    check(band == CGRect(x: 254, y: 0, width: 12, height: 800), "the band straddles the sidebar edge")
    check(band?.contains(CGPoint(x: 260, y: 400)) == true && band?.contains(CGPoint(x: 265, y: 400)) == true && band?.contains(CGPoint(x: 240, y: 400)) == false, "the band covers the edge and 6 pt either side only")
    check(M.resizeHitRect(sidebar: 0, height: 800) == nil, "no band while the sidebar is hidden")
    let view = (try? String(contentsOfFile: "App/Sidebar/SidebarView.swift", encoding: .utf8)) ?? ""
    check(view.contains(".offset(x:ChromiumWindowMetrics.resizeHitInside)") && view.contains("resizeHitRect(sidebar:CGFloat(sidebar)"), "the handle is offset onto the edge and the host passes clicks in the band")
    check(!view.contains(".focusable().flareFocusRing(radius:2)"), "the handle takes no focus, so no system focus plate paints a band over the sidebar")
    check(view.contains("NSCursor.resizeLeftRight"), "the resize cursor is kept")

    typealias K = ChromiumSavedThemeKeys
    check(K.action(keyCode: 124, index: 0, count: 7) == .focus(1) && K.action(keyCode: 123, index: 1, count: 7) == .focus(0), "left and right move one theme")
    check(K.action(keyCode: 125, index: 1, count: 7) == .focus(6) && K.action(keyCode: 126, index: 6, count: 7) == .focus(1), "up and down move a row of five")
    check(K.action(keyCode: 123, index: 0, count: 7) == .none && K.action(keyCode: 125, index: 3, count: 7) == .none, "arrows stop at the ends")
    check(K.action(keyCode: 36, index: 2, count: 7) == .apply(2) && K.action(keyCode: 76, index: 2, count: 7) == .apply(2) && K.action(keyCode: 49, index: 2, count: 7) == .apply(2), "Return, Enter and Space use the focused theme")
    check(K.action(keyCode: 36, index: nil, count: 7) == .none && K.action(keyCode: 0, index: 2, count: 7) == .none, "no focus or another key is not ours")
    let panel = (try? String(contentsOfFile: "App/Spaces/NewSpacePanel.swift", encoding: .utf8)) ?? ""
    check(!panel.contains(".onKeyPress(") && panel.contains("addLocalMonitorForEvents(matching: .keyDown)") && panel.contains(".focused(focus, equals: saved.id)"), "saved themes take keys through a monitor and focus state, not onKeyPress")

    let shell = (try? String(contentsOfFile: "App/Host/NativeShell.mm", encoding: .utf8)) ?? ""
    check(shell.contains("original.focusRingType = NSFocusRingTypeNone"), "the page's content view draws no focus ring")
}
