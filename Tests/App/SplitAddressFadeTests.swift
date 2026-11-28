import Foundation

// Narrow split-pane address fade, and the Quick Window launcher frame (source check; the panel is AppKit/CEF).
@MainActor
func runSplitAddressFadeTests() {
    typealias Rule = ChromiumTopStripRule
    check(Rule.fadesTrailing(split: true, width: 299) && !Rule.fadesTrailing(split: true, width: 300), "a split pane under 300 pt fades its address")
    check(!Rule.fadesTrailing(split: false, width: 120), "an unsplit address never fades")
    check(Rule.fadeLength > 0 && Rule.fadeLength < Rule.minPill, "the fade is shorter than the smallest address")
    let view = (try? String(contentsOfFile: "App/TopStrip/TopStripView.swift", encoding: .utf8)) ?? ""
    check(view.contains("fadesTrailing(split: split, width: width)") && view.contains(".mask(ChromiumTopStripFade(on: fade))") && view.contains("width: slot.width"), "the strip address masks its trailing edge using the slot width")
    let glyphLeft = Rule.leadingStart(mode: .collapsed) + Rule.glyphInset
    check(glyphLeft - Rule.lightsEnd >= 14, "collapsed traffic lights to sidebar toggle gap is at least 14 pt")
    let little = (try? String(contentsOfFile: "App/Host/QuickWindow.mm", encoding: .utf8)) ?? ""
    check(little.contains("kLauncherWidth = 560, kLauncherHeight = 420") && little.contains("NSMidX(screen) - size.width / 2"), "the launcher opens 560 x 420, centred on the main screen")
    check(little.contains("makeFirstResponder:window.address"), "the empty launcher focuses its address field on open")
}
