import AppKit
import SwiftUI
import Foundation

// Top-strip and page-bar buttons answer the first click: the hosts take the click that makes their window key, the strip's hit
// region covers its buttons only, the Page Tools button takes a click anywhere on its plate, and its panel toggles cleanly.

@MainActor
func runFirstClickTests() {
    _ = NSApplication.shared
    let noAction: FlareSidebarAction = { _, _ in }
    let click = NSEvent.mouseEvent(with: .leftMouseDown, location: NSPoint(x: 5, y: 5), modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)

    // First mouse: both hosts and the shared panel host are taken as a normal click, key window or not.
    let strip = ChromiumTopStripHost(context: NSObject(), action: noAction)
    let sidebar = ChromiumSidebarHost(context: NSObject(), action: noAction)
    check(strip.acceptsFirstMouse(for: click), "the top strip takes the click that makes its window key")
    check(sidebar.acceptsFirstMouse(for: click), "the sidebar and page bar take the click that makes their window key")
    check(PanelHostingView(rootView: EmptyView()).acceptsFirstMouse(for: nil), "panels still take the first click")

    // Hit region: with the sidebar hidden the strip takes clicks on the strip band only; the page below falls through.
    let size = NSSize(width: 900, height: 600)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    let container = NSView(frame: NSRect(origin: .zero, size: size))
    window.contentView = container
    strip.frame = container.bounds
    container.addSubview(strip)
    strip.apply(sidebar: 0, fullScreen: false, covered: false)
    strip.layoutSubtreeIfNeeded()
    let band = ChromiumTopStripRule.height
    /// In the superview's (unflipped) coordinates.
    func spot(x: CGFloat, fromTop y: CGFloat) -> NSPoint { NSPoint(x: x, y: size.height - y) }
    check(strip.strip.mode == .collapsed, "a hidden sidebar gives the collapsed strip")
    let button = ChromiumTopStripRule.button, gap = ChromiumTopStripRule.spacing, pad = ChromiumTopStripRule.padding
    for (name, x) in [("page tools", size.width - pad - button - gap - button / 2), ("new split", size.width - pad - button / 2)] {
        check(strip.takesClick(atSuperviewPoint: spot(x: x, fromTop: band / 2)), "the strip's \(name) button is inside its hit region")
    }
    check(!strip.takesClick(atSuperviewPoint: spot(x: 450, fromTop: band + 80)), "the page below the strip falls through to Chromium")
    strip.apply(sidebar: 0, fullScreen: false, covered: true)
    check(!strip.takesClick(atSuperviewPoint: spot(x: 450, fromTop: band / 2)), "a covered strip takes no clicks")
    strip.apply(sidebar: 240, fullScreen: false, covered: false)
    check(!strip.takesClick(atSuperviewPoint: spot(x: 450, fromTop: band / 2)), "with the sidebar showing and no split the page bar's own host takes the click")

    // Page Tools panel: one click opens, the next closes (no reopen), and closing leaves no child window.
    let model = ChromiumSidebarModel(context: NSObject(), action: noAction)
    let panel = ChromiumAnchoredPanel()
    let anchor = NSView(frame: NSRect(x: 800, y: 560, width: 30, height: 28))
    container.addSubview(anchor)
    panel.anchor = anchor
    window.orderFront(nil)
    func toggle() { panel.toggle(edge: .top, theme: nil, scheme: .dark) { close in ChromiumPageToolsPopover(model: model, close: close) } }
    check(!panel.isOpen, "the panel starts closed")
    toggle()
    check(panel.isOpen, "one click opens Page Tools")
    toggle()
    check(!panel.isOpen, "the next click on the button closes it and does not reopen")
    toggle()
    check(panel.isOpen, "and the one after opens it again")
    panel.close()
    check(!panel.isOpen && (window.childWindows ?? []).isEmpty, "closing leaves no child window")

    window.close()
}
