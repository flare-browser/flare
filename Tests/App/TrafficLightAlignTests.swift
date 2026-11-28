import AppKit
import Foundation

// Traffic lights: centred on the strip's mid line while a normal window's strip carries them , with a ~14 pt gap before the
// sidebar toggle's glyph; the sidebar's row centre otherwise; AppKit's own placement in full screen.
@MainActor
func runTrafficLightAlignTests() {
    typealias Rule = ChromiumTopStripRule
    check(Rule.lightsCenter(mode: .collapsed, fullScreen: false) == Rule.height / 2, "collapsed: the buttons centre on the strip's mid line")
    check(Rule.lightsCenter(mode: .overBar, fullScreen: false) == Rule.sidebarRowCenter && Rule.lightsCenter(mode: .hidden, fullScreen: false) == Rule.sidebarRowCenter, "sidebar showing: the sidebar's row centre")
    check(Rule.sidebarRowCenter == 24, "the sidebar row centre matches GetTitlebarHeight (2 * (5 + 8 + 11) / 2)")
    check(Rule.lightsCenter(mode: .collapsed, fullScreen: true) == nil && Rule.lightsCenter(mode: .docked, fullScreen: true) == nil, "full screen leaves the buttons to AppKit")
    check(Rule.lightsEnd == Rule.lightsLeading + 2 * Rule.lightPitch + Rule.lightSize, "the green button ends 14 + 40 + 14 from the left")
    let glyphLeft = Rule.leadingStart(mode: .collapsed) + Rule.glyphInset
    check(glyphLeft - Rule.lightsEnd == 14, "14 pt between the green button and the sidebar toggle's glyph")
    check(Rule.leadingStart(mode: .collapsed) == Rule.trafficLights && Rule.leadingStart(mode: .reveal) == Rule.padding, "only the collapsed strip clears the buttons")
    check(Rule.lightPitch > Rule.lightSize, "the buttons do not overlap")
    let icon = Rule.height / 2
    check(icon - Rule.lightSize / 2 >= 0 && icon + Rule.lightSize / 2 <= Rule.height, "the buttons sit inside the strip, level with its icons")
    check(Rule.pageRect(mode: .collapsed, size: CGSize(width: 1280, height: 800), top: 0)!.minY >= icon + Rule.lightSize / 2, "the page card starts below the buttons")
}

/// The sidebar's peek card sits level with the page area under a full-width strip (not beside it).
@MainActor
func runPeekCardAlignTests() {
    typealias Rule = ChromiumTopStripRule
    let margin = ChromiumWindowMetrics.peekPadding
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: false, autoHide: false, band: 0) == Rule.height + margin, "a normal window's card starts below the collapsed strip with the side margin")
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: true, autoHide: false, band: 0) == Rule.height + margin, "a full-screen window already below the housing adds nothing")
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: true, autoHide: false, band: 32) == 32 + Rule.height + margin, "a window under the housing starts the card below the housing and strip")
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: true, autoHide: true, band: 32) == margin, "an auto-hidden strip leaves the card at the top margin")
    check(Rule.peekCardTop(sidebarHidden: false, fullScreen: false, autoHide: false, band: 0) == margin, "no strip, no offset")
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: true, autoHide: false, band: .nan) == Rule.height + margin, "a bad band is ignored")
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: true, autoHide: false, band: 0, developerBar: true) == Rule.height + DeveloperModeBarRule.height + margin, "the Developer Mode bar's row is cleared too")
    check(Rule.peekCardTop(sidebarHidden: true, fullScreen: true, autoHide: true, band: 0, developerBar: true) == margin, "an auto-hidden strip has no bar to clear")
    check(DeveloperModeBarRule.host(url: "http://localhost:3000/", enabled: true, dismissed: []) != nil, "a local page shows the bar")
    let strip = Rule.frame(mode: .docked, size: CGSize(width: 1280, height: 800), sidebar: 0, top: 0)
    check(strip?.minX == 0 && strip?.width == 1280, "the strip spans the whole width above the peek card")
}

/// The model owns the card's top: every reveal (real pointer or the test control) asks the window, so the card never starts under the strip.
@MainActor
func runPeekCardRevealTopTests() {
    let margin = ChromiumWindowMetrics.peekPadding, strip = ChromiumTopStripRule.height, bar = DeveloperModeBarRule.height
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    model.windowFrame = 0
    check(model.peekTop == margin, "before any reveal the card keeps the plain margin")
    var full = true
    model.peekTopSource = { model.peekTop(fullScreen: full, band: 0) }
    model.peekPointer(CGPoint(x: 2, y: 300))
    check(model.peek && model.peekTop == strip + margin, "a reveal at the edge starts the card below the strip, not at the margin")
    let page = ChromiumSidebarSnapshot.Page(id: 1, title: "Local", displayHost: "127.0.0.1", url: "http://127.0.0.1:8080/", loading: false, canSave: false, record: nil, workspace: nil)
    model.endPeek()
    model.snapshot = ChromiumSidebarSnapshot(pages: [page], selected: 1, isPrivate: false, workspaceLayout: ChromiumSidebarLayout(model: .fresh()))
    check(model.showsDeveloperBar, "a local page shows the Developer Mode bar")
    model.peekPointer(CGPoint(x: 2, y: 300))
    check(model.peekTop == strip + bar + margin, "with the Developer Mode bar the card starts below both rows")
    check(model.peekTop > ChromiumTopStripRule.frame(mode: .docked, size: CGSize(width: 1280, height: 800), sidebar: 0, top: 0)!.maxY + bar, "the card's top is clear of the strip and the bar's frames")
    full = false
    model.peekPointer(CGPoint(x: 100, y: 300))
    check(model.peekTop == strip + bar + margin, "a pointer inside the shown card refreshes the top too")
    model.endPeek()
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: ChromiumSidebarLayout(model: .fresh()))
    model.peekPointer(CGPoint(x: 2, y: 300))
    check(model.peekTop == strip + margin, "without the bar the card starts below the strip only")
}
