import AppKit
import Foundation

// Per-pane addresses along the top of a split in the normal window while the toolbar is hidden.

@MainActor
func runSplitStripAddressTests() {
    typealias Rule = ChromiumTopStripRule
    let size = CGSize(width: 1280, height: 800)
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: false, splitActive: true, covered: false) == .overPage, "toolbar hidden plus a split: addresses over the page card")
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: false, splitActive: false, covered: false) == .hidden, "toolbar hidden without a split: nothing is drawn")
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: false, splitActive: true, covered: true) == .hidden, "the Create a Space cover hides it")
    check(Rule.mode(fullScreen: false, sidebar: 0, toolbarVisible: false, splitActive: true, covered: false) == .collapsed, "the sidebar-hidden window keeps its themed strip, with the pane addresses (PageCardFullscreenTests)")
    check(Rule.mode(fullScreen: true, sidebar: 0, toolbarVisible: false, splitActive: true, covered: false, autoHide: true) == .reveal, "full screen still reveals when auto-hide is set")
    check(Rule.mode(fullScreen: false, sidebar: 240, toolbarVisible: true, splitActive: true, covered: false) == .overBar, "toolbar shown keeps the bar strip")
    check(Rule.mode(fullScreen: false, sidebar: nil, toolbarVisible: false, splitActive: true, covered: false) == .hidden, "attached panel layout has none")
    check(Rule.frame(mode: .overPage, size: size, sidebar: 240, top: 0) == Rule.frame(mode: .overBar, size: size, sidebar: 240, top: 0), "the row sits where the bar would, at the card top")

    let bar = Rule.clearance(mode: .overBar), page = Rule.clearance(mode: .overPage), reveal = Rule.clearance(mode: .reveal)
    check(page.leading == Rule.padding && page.trailing == Rule.padding, "addresses only: no button clusters to clear")
    check(bar.leading == Rule.leadingWidth(showsToggle: false) && bar.trailing == Rule.trailingWidth, "the bar keeps its clusters")
    check(reveal.leading == Rule.leadingWidth(showsToggle: true), "reveal keeps the toggle")

    typealias Node = ChromiumStripPanes.Node
    let pair = [Node(browser: 0, axis: 0, children: [1, 2], weights: [1, 1]), Node(browser: 11, axis: 0, children: [], weights: []), Node(browser: 12, axis: 0, children: [], weights: [])]
    let panes = ChromiumStripPanes.top(nodes: pair)
    let slots = ChromiumStripPanes.slots(panes, width: 1000, leading: page.leading, trailing: page.trailing)
    check(slots.count == 2 && slots[0].x + slots[0].width <= slots[1].x, "two panes, two non-overlapping addresses")
    check(abs(slots[0].x + slots[0].width / 2 - 250) < 0.01 && abs(slots[1].x + slots[1].width / 2 - 750) < 0.01, "each address is centred over its pane")
    let narrow = ChromiumStripPanes.slots([ChromiumStripPane(page: 1, start: 0, width: 0.1), ChromiumStripPane(page: 2, start: 0.1, width: 0.9)], width: 1000, leading: page.leading, trailing: page.trailing)
    check(narrow.map(\.page) == [1, 2], "without buttons a narrow left pane still gets its address")
}
