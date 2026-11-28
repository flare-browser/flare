import AppKit
import Foundation

// UI tests. Windowless: the strip's mode, reveal and geometry rules, the split pane addresses, and the
// sidebar toggle keys.

@MainActor
func runTopStripTests() {
    typealias Rule = ChromiumTopStripRule
    // Mode.
    check(Rule.mode(fullScreen: true, sidebar: 0, toolbarVisible: true, splitActive: false, covered: false, autoHide: true) == .reveal, "full screen with the sidebar hidden reveals the strip when it auto-hides")
    check(Rule.mode(fullScreen: true, sidebar: 0, toolbarVisible: false, splitActive: true, covered: false, autoHide: true) == .reveal, "full screen reveal ignores the toolbar setting")
    check(Rule.mode(fullScreen: true, sidebar: 240, toolbarVisible: true, splitActive: false, covered: false) == .hidden, "full screen with the sidebar showing keeps the page bar")
    check(Rule.mode(fullScreen: false, sidebar: 0, toolbarVisible: true, splitActive: true, covered: false) == .collapsed, "a collapsed window keeps the themed strip (PageCardFullscreenTests)")
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: true, splitActive: true, covered: false) == .overBar, "a split with the toolbar shown gets per-pane addresses over the bar")
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: false, splitActive: true, covered: false) == .overPage, "with the toolbar hidden a split still gets per-pane addresses")
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: true, splitActive: false, covered: false) == .hidden, "no split leaves Flare's page bar alone")
    check(Rule.mode(fullScreen: true, sidebar: 0, toolbarVisible: true, splitActive: false, covered: true, autoHide: true) == .hidden, "the Create a Space cover hides the strip")
    check(Rule.mode(fullScreen: true, sidebar: nil, toolbarVisible: true, splitActive: false, covered: false) == .hidden, "the attached panel layout has no strip")

    // Menu bar offset and reveal.
    check(Rule.revealTop(windowTop: 900, screenTop: 900, menuBarHeight: 24) == 24, "with no notch the strip sits below the sliding menu bar")
    check(Rule.revealTop(windowTop: 868, screenTop: 900, menuBarHeight: 24) == 0, "below a notch band the strip starts at the window top")
    check(Rule.revealTop(windowTop: 880, screenTop: 900, menuBarHeight: 0, safeTop: 32) == 12, "a window only partly below the housing keeps just the rest")
    check(Rule.revealTop(windowTop: 868, screenTop: 900, menuBarHeight: 24, safeTop: 32) == 0, "the housing is not counted twice, nor the menu bar")
    check(Rule.revealTop(windowTop: .nan, screenTop: 900, menuBarHeight: 24) == 0, "a bad frame gives no offset")
    check(Rule.wantsReveal(CGPoint(x: 400, y: 0), shown: false, top: 0), "the top edge reveals")
    check(Rule.wantsReveal(CGPoint(x: 400, y: -12), shown: false, top: 0), "the pointer above the window (menu bar band) reveals")
    check(!Rule.wantsReveal(CGPoint(x: 400, y: 20), shown: false, top: 0), "below the edge nothing reveals")
    check(Rule.wantsReveal(CGPoint(x: 400, y: 30), shown: true, top: 0), "a shown strip stays while the pointer is on it")
    check(!Rule.wantsReveal(CGPoint(x: 400, y: 60), shown: true, top: 0), "leaving the strip hides it")
    check(Rule.wantsReveal(CGPoint(x: 400, y: 50), shown: true, top: 24), "the offset strip stays while the pointer is on it")
    check(!Rule.wantsReveal(CGPoint(x: 2, y: 0), shown: false, top: 0), "the left edge belongs to the sidebar peek")
    check(!Rule.wantsReveal(CGPoint(x: CGFloat.nan, y: 0), shown: false, top: 0), "a bad pointer reveals nothing")

    // Frames.
    let size = CGSize(width: 1280, height: 800)
    check(Rule.frame(mode: .reveal, size: size, sidebar: 0, top: 0) == CGRect(x: 0, y: 0, width: 1280, height: Rule.height), "the revealed strip spans the window top")
    check(Rule.frame(mode: .reveal, size: size, sidebar: 0, top: 24) == CGRect(x: 0, y: 0, width: 1280, height: 24 + Rule.height), "the band under the menu bar takes the theme, not the page")
    let card = ChromiumWindowMetrics.card(size: size, sidebar: 240)
    check(Rule.frame(mode: .overBar, size: size, sidebar: 240, top: 0) == CGRect(x: card.minX, y: card.minY, width: card.width, height: ChromiumWindowMetrics.barHeight), "over the bar the strip covers exactly the page bar")
    check(Rule.frame(mode: .hidden, size: size, sidebar: 240, top: 0) == nil, "hidden has no frame")
    check(Rule.symbol(.secure, empty: false) == "link" && Rule.symbol(.insecure, empty: false) == "exclamationmark.triangle.fill" && Rule.symbol(.secure, empty: true) == "magnifyingglass", "address marks: link, warning, search")

    // Panes from the engine's tree. Node 0 is the root; axis 0 side by side, 1 stacked.
    typealias Node = ChromiumStripPanes.Node
    let pair = [Node(browser: 0, axis: 0, children: [1, 2], weights: [1, 1]), Node(browser: 11, axis: 0, children: [], weights: []), Node(browser: 12, axis: 0, children: [], weights: [])]
    check(ChromiumStripPanes.top(nodes: pair) == [ChromiumStripPane(page: 11, start: 0, width: 0.5), ChromiumStripPane(page: 12, start: 0.5, width: 0.5)], "two side-by-side panes split the top")
    let weighted = [Node(browser: 0, axis: 0, children: [1, 2], weights: [3, 1])] + pair.dropFirst()
    check(ChromiumStripPanes.top(nodes: weighted).map(\.width) == [0.75, 0.25], "weights set each pane's share")
    let nested = [Node(browser: 0, axis: 0, children: [1, 2], weights: [1, 1]), Node(browser: 11, axis: 0, children: [], weights: []),
                  Node(browser: 0, axis: 1, children: [3, 4], weights: [1, 1]), Node(browser: 13, axis: 0, children: [], weights: []), Node(browser: 14, axis: 0, children: [], weights: [])]
    check(ChromiumStripPanes.top(nodes: nested).map(\.page) == [11, 13], "only the top pane of a stack reaches the strip")
    let stacked = [Node(browser: 0, axis: 1, children: [1, 2], weights: [1, 1])] + pair.dropFirst()
    check(ChromiumStripPanes.top(nodes: stacked).isEmpty, "a plain stack has one top pane, so no per-pane addresses")
    let cycle = [Node(browser: 0, axis: 0, children: [0, 1], weights: [1, 1]), Node(browser: 11, axis: 0, children: [], weights: [])]
    check(ChromiumStripPanes.top(nodes: cycle).isEmpty, "a cyclic tree gives nothing")
    let badIndex = [Node(browser: 0, axis: 0, children: [1, 9], weights: [1, 1]), Node(browser: 11, axis: 0, children: [], weights: [])]
    check(ChromiumStripPanes.top(nodes: badIndex).isEmpty, "a missing child gives nothing")
    let badWeights = [Node(browser: 0, axis: 0, children: [1, 2], weights: [.nan, -1])] + pair.dropFirst()
    check(ChromiumStripPanes.top(nodes: badWeights).map(\.width) == [0.5, 0.5], "bad weights fall back to equal shares")

    // Fallback from the saved split group.
    let a = UUID(), b = UUID(), c = UUID()
    let pages = [ChromiumSidebarSnapshot.Page(id: 5, title: "A", displayHost: "a.test", loading: false, canSave: true, record: a, workspace: nil),
                 ChromiumSidebarSnapshot.Page(id: 6, title: "B", displayHost: "b.test", loading: false, canSave: true, record: b, workspace: nil)]
    check(ChromiumStripPanes.fallback(group: [a, b], pages: pages).map(\.page) == [5, 6], "the saved split's live pages, in pane order")
    check(ChromiumStripPanes.fallback(group: [a, c], pages: pages).isEmpty, "a split with one live page has no pane addresses")

    // Slots.
    let leading = Rule.leadingWidth(showsToggle: true), trailing = Rule.trailingWidth
    let single = ChromiumStripPanes.slots([ChromiumStripPane(page: 1, start: 0, width: 1)], width: 1280, leading: leading, trailing: trailing)
    check(single.count == 1 && single[0].width == Rule.maxPill && abs(single[0].x + single[0].width / 2 - 640) < 0.01, "one address is centred on the strip at its widest")
    let two = ChromiumStripPanes.slots(ChromiumStripPanes.top(nodes: pair), width: 1280, leading: leading, trailing: trailing)
    check(two.count == 2 && two[0].x + two[0].width <= two[1].x, "pane addresses never overlap")
    check(two.allSatisfy { $0.x >= leading && $0.x + $0.width <= 1280 - trailing }, "pane addresses stay clear of the buttons")
    check(abs(two[1].x + two[1].width / 2 - 960) < 0.01, "the right pane's address is centred over it")
    let narrow = ChromiumStripPanes.slots([ChromiumStripPane(page: 1, start: 0, width: 0.12), ChromiumStripPane(page: 2, start: 0.12, width: 0.88)], width: 1000, leading: leading, trailing: trailing)
    check(narrow.map(\.page) == [2], "a pane too narrow beside the buttons gets no address")
    let shifted = ChromiumStripPanes.slots([ChromiumStripPane(page: 1, start: 0, width: 0.3), ChromiumStripPane(page: 2, start: 0.3, width: 0.7)], width: 1000, leading: leading, trailing: trailing)
    check(shifted.first?.page == 1 && (shifted.first.map { $0.x >= leading && $0.width >= Rule.minPill } ?? false), "a pane next to the buttons keeps an address beside them")
    check(ChromiumStripPanes.slots(ChromiumStripPanes.top(nodes: pair), width: .nan, leading: leading, trailing: trailing).isEmpty, "a bad width places nothing")

    // Sidebar toggle keys.
    typealias Keys = ChromiumSidebarShortcut
    let cmd: NSEvent.ModifierFlags = [.command], ctrl: NSEvent.ModifierFlags = [.control]
    check(Keys.toggles(key: "s", modifiers: cmd, isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "⌘S toggles")
    check(Keys.toggles(key: "s", modifiers: ctrl, isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "⌃S toggles")
    check(!Keys.toggles(key: "s", modifiers: ctrl, isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: true), "⌃S is left to another item that claims it")
    check(!Keys.toggles(key: "S", modifiers: [.command, .shift], isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "⇧⌘S stays Save Page As")
    check(!Keys.toggles(key: "s", modifiers: cmd, isRepeat: true, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "a held key does not flicker the sidebar")
    check(!Keys.toggles(key: "s", modifiers: [.command, .option], isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "⌥⌘S is not the toggle")
    check(!Keys.toggles(key: "s", modifiers: [], isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "plain S is typing")
    check(Keys.toggles(key: "e", modifiers: [.command, .shift], isRepeat: false, bindingKey: "E", bindingModifiers: cmd, alternateClaimed: false), "a rebound key (uppercase means Shift) toggles")
    check(!Keys.toggles(key: "s", modifiers: cmd, isRepeat: false, bindingKey: "e", bindingModifiers: cmd, alternateClaimed: false), "after rebinding, ⌘S no longer toggles")
    check(Keys.toggles(key: "s", modifiers: ctrl, isRepeat: false, bindingKey: "", bindingModifiers: [], alternateClaimed: false), "with no binding ⌃S still toggles")
    check(Keys.toggles(key: "s", modifiers: [.command, .capsLock, .numericPad], isRepeat: false, bindingKey: "s", bindingModifiers: cmd, alternateClaimed: false), "Caps Lock does not change the key")
    check("s".withCString { s in FlareSidebarShortcutTogglesForTest(s, cmd) }, "the C entry point agrees")
}

private func FlareSidebarShortcutTogglesForTest(_ key: UnsafePointer<CChar>, _ flags: NSEvent.ModifierFlags) -> Bool {
    "s".withCString { binding in flareSidebarShortcutToggles(key, flags.rawValue, false, binding, NSEvent.ModifierFlags.command.rawValue, false) }
}
