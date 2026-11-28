import AppKit
import Foundation

// The page card and full-screen strip: with the sidebar hidden Flare keeps the Space's chrome around the page instead
// of running the page edge to edge under the traffic lights. Windowless rules only; the views host and the strip's drawing
// are not exercised here.

@MainActor
func runPageCardFullscreenTests() {
    typealias Rule = ChromiumTopStripRule
    // Modes: the strip stays whenever the sidebar is hidden; auto-hide is opt-in and full screen only.
    check(Rule.mode(fullScreen: true, sidebar: 0, toolbarVisible: true, splitActive: false, covered: false) == .docked, "full screen with the sidebar hidden keeps the strip by default ")
    check(Rule.mode(fullScreen: true, sidebar: 0, toolbarVisible: true, splitActive: false, covered: false, autoHide: true) == .reveal, "auto-hide reveals the strip at the top edge")
    check(Rule.mode(fullScreen: false, sidebar: 0, toolbarVisible: false, splitActive: false, covered: false, autoHide: true) == .collapsed, "a normal window with the sidebar hidden keeps the strip whatever the toolbar and auto-hide settings")
    check(Rule.mode(fullScreen: true, sidebar: 242, toolbarVisible: true, splitActive: false, covered: false) == .hidden, "full screen with the sidebar showing keeps Flare's own bar")
    check(Rule.mode(fullScreen: false, sidebar: 0, toolbarVisible: true, splitActive: false, covered: true) == .hidden, "the Create a Space cover hides the collapsed strip")
    check(ChromiumTopStripMode.docked.persistent && ChromiumTopStripMode.collapsed.persistent && !ChromiumTopStripMode.reveal.persistent, "docked and collapsed are always on screen")
    check([ChromiumTopStripMode.reveal, .docked, .collapsed].allSatisfy(\.showsToggle) && !ChromiumTopStripMode.overBar.showsToggle, "the sidebar toggle shows whenever the sidebar is hidden")

    // Page insets: what the page keeps from the window (the producer of ViewsHost's layout).
    let collapsed = Rule.pageInsets(fullScreen: false, sidebar: 0, autoHide: false, top: 0)
    check(collapsed?.top == Rule.height && collapsed?.side == ChromiumWindowMetrics.inset, "a normal window's page sits below the strip with a 5 pt inset on three sides, not edge to edge")
    let docked = Rule.pageInsets(fullScreen: true, sidebar: 0, autoHide: false, top: 0)
    check(docked?.top == Rule.height && docked?.side == 0, "full screen: the page sits edge to edge directly below the 32 pt strip")
    check(Rule.pageInsets(fullScreen: true, sidebar: 0, autoHide: false, top: 24)?.top == 24 + Rule.height, "the strip clears the band under a notch or sliding menu bar")
    check(Rule.pageInsets(fullScreen: true, sidebar: 0, autoHide: true, top: 24)?.top == 0, "an auto-hiding strip leaves the page the whole window")
    check(Rule.pageInsets(fullScreen: true, sidebar: 242, autoHide: false, top: 0) == nil && Rule.pageInsets(fullScreen: false, sidebar: nil, autoHide: false, top: 0) == nil, "with the sidebar showing (or no layout) Flare's own frame lays the page out")
    check(Rule.pageInsets(fullScreen: true, sidebar: 0, autoHide: false, top: .nan)?.top == Rule.height, "a bad band counts as none")

    // Page rect and radius.
    let size = CGSize(width: 1280, height: 800)
    check(Rule.pageRect(mode: .collapsed, size: size, top: 0) == CGRect(x: 5, y: 32, width: 1270, height: 763), "the collapsed page card: 5 pt from the sides and bottom, below the strip")
    check(Rule.pageRect(mode: .docked, size: size, top: 0) == CGRect(x: 0, y: 32, width: 1280, height: 768), "the docked page fills the window below the strip")
    check(Rule.pageRect(mode: .reveal, size: size, top: 0) == nil && Rule.pageRect(mode: .overBar, size: size, top: 0) == nil, "reveal and split modes leave the page layout alone")
    check(Rule.pageRadius(mode: .collapsed) == ChromiumWindowMetrics.cornerRadius && Rule.pageRadius(mode: .docked) == 0, "the card is rounded in a window and square in full screen")
    check(Rule.pageRect(mode: .collapsed, size: size, top: 0) == Rule.pageInsets(fullScreen: false, sidebar: 0, autoHide: false, top: 0).map { CGRect(x: $0.side, y: $0.top, width: 1280 - 2 * $0.side, height: 800 - $0.top - $0.side) }, "the drawn card and the laid-out page share one rule")

    // Frames.
    check(Rule.frame(mode: .collapsed, size: size, sidebar: 0, top: 0) == CGRect(x: 0, y: 0, width: 1280, height: Rule.height), "the collapsed strip spans the window top, under the traffic lights")
    check(Rule.frame(mode: .docked, size: size, sidebar: 0, top: 24) == CGRect(x: 0, y: 0, width: 1280, height: 24 + Rule.height), "the docked strip's theme fill reaches the window top, not black")

    // Safe area (camera housing): a window reaching under it starts the strip below it; one already below does not.
    check(Rule.revealTop(windowTop: 900, screenTop: 900, menuBarHeight: 0, safeTop: 32) == 32, "a window under the housing keeps the strip below it")
    check(Rule.revealTop(windowTop: 868, screenTop: 900, menuBarHeight: 0, safeTop: 32) == 0, "macOS full screen already sits below the housing")
    check(Rule.revealTop(windowTop: 900, screenTop: 900, menuBarHeight: 24, safeTop: .nan) == 24, "a bad safe area is ignored")

    // Leading clearance: the traffic lights, then the toggle and navigation buttons.
    check(Rule.leadingStart(mode: .collapsed) == Rule.trafficLights && Rule.leadingStart(mode: .docked) == Rule.padding, "only a normal window's strip clears the traffic lights")
    check(Rule.clearance(mode: .collapsed).leading == Rule.trafficLights + 4 * Rule.button + 3 * Rule.spacing + 6, "the collapsed address stays clear of the buttons")
    check(Rule.clearance(mode: .docked).leading == Rule.leadingWidth(showsToggle: true), "the docked clearance is the reveal clearance")
    let slots = ChromiumStripPanes.slots([ChromiumStripPane(page: 1, start: 0, width: 1)], width: 1280, leading: Rule.clearance(mode: .docked).leading, trailing: Rule.clearance(mode: .docked).trailing)
    check(slots.count == 1 && abs(slots[0].x + slots[0].width / 2 - 640) < 0.01, "the full-screen address is centred ")
}

// The window metrics, hole and overlays follow the strip's chrome (find overlay, toasts, hit-testing, developer bar).
@MainActor
func runPageCardOverlayTests() {
    typealias M = ChromiumWindowMetrics
    let size = CGSize(width: 1280, height: 800)
    let collapsed = ChromiumTopStripRule.pageInsets(fullScreen: false, sidebar: 0, autoHide: false, top: 0)
    let docked = ChromiumTopStripRule.pageInsets(fullScreen: true, sidebar: 0, autoHide: false, top: 0)
    check(M.page(size: size, sidebar: 0, hidden: collapsed) == ChromiumTopStripRule.pageRect(mode: .collapsed, size: size, top: 0), "overlays and the strip agree on the collapsed card")
    check(M.page(size: size, sidebar: 0, immersive: true, hidden: docked) == ChromiumTopStripRule.pageRect(mode: .docked, size: size, top: 0), "overlays and the strip agree on the docked page")
    check(M.card(size: size, sidebar: 0, hidden: collapsed) == M.page(size: size, sidebar: 0, hidden: collapsed), "the hidden-sidebar card is the page")
    check(M.page(size: size, sidebar: 0) == CGRect(origin: .zero, size: size), "without strip chrome the page is the whole window")
    check(M.page(size: size, sidebar: 242, hidden: collapsed) == M.page(size: size, sidebar: 242), "a showing sidebar ignores the hidden-sidebar chrome")
    check(M.hiddenRect(size: CGSize(width: 4, height: 20), hidden: (top: 32, side: 5)).height == 0, "a window smaller than the chrome leaves an empty, never negative, page")
    check(DeveloperModeBarRule.frame(size: size, sidebar: 0, toolbarVisible: true, immersive: false, hidden: collapsed)?.minY == 32, "the developer bar starts below the collapsed strip")
}
