import Foundation
import AppKit

// Windowless. Nothing here opens Chromium, the network, the user's
// clipboard or a share sheet, and everything persisted lives under `root`.

@MainActor
func runToastPeekHintTests(root: URL) {
    runFailureToastTests()
    runPeekTests()
    runShortcutHintTests()
    runNeighbourIconTests(root: root)
    runRowMuteTests(root: root)
    runPageIconTests(root: root)
}

// A failed feedback message reaches the sidebar as a failure toast, so Flare's failure cue is the one that plays.
@MainActor
private func runFailureToastTests() {
    let box = NSObject()
    let view = Unmanaged.passUnretained(box).toOpaque()
    guard let host = flareSidebarCreate(view, { _, _ in }) else { check(false, "the sidebar host is created for the failure toast check"); return }
    defer { Unmanaged<NSView>.fromOpaque(host).release() }
    var layout = ChromiumSidebarLayout(model: .fresh())
    layout.soundEffects = true
    let snapshot: [String: Any] = ["pages": [], "selected": 0, "isPrivate": false,
                                   "workspaceLayout": (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(layout))) ?? [:]]
    let data = try! JSONSerialization.data(withJSONObject: snapshot)
    check(data.withUnsafeBytes { flareSidebarUpdate(host, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }, "a sidebar snapshot with sound effects on is accepted")
    func show(_ text: String, failed: Bool) -> Bool {
        let bytes = Array(text.utf8)
        return bytes.withUnsafeBufferPointer { flareSidebarShowFeedback(host, $0.baseAddress, bytes.count, failed) }
    }
    check(show("Created a folder", failed: false) && show("Instant Links needs searches", failed: true), "success and failure toasts are both shown")
    if SoundEffects.systemAllowsInterfaceSounds {
        check(Array(SoundEffects.played.suffix(2)) == [.success, .failure], "a failure toast plays the failure cue and a success toast the success cue")
    } else {
        print("note: macOS interface sounds are off here, so the cue order was not checked")
    }
}

// The hover-edge reveal rule. The view and the native pointer wiring need a window and are checked in the runtime suite.
@MainActor
private func runPeekTests() {
    typealias M = ChromiumWindowMetrics
    check(M.peekWants(CGPoint(x: 2, y: 200), shown: false, width: 240), "the pointer at the left edge reveals the hidden sidebar")
    check(!M.peekWants(CGPoint(x: 40, y: 200), shown: false, width: 240) && !M.peekWants(CGPoint(x: 7, y: 200), shown: false, width: 240), "the pointer beyond the edge strip does not")
    check(M.peekWants(CGPoint(x: 240, y: 700), shown: true, width: 240) && !M.peekWants(CGPoint(x: 260, y: 700), shown: true, width: 240), "a revealed sidebar keeps the pointer through its width and padding only")
    check(!M.peekWants(CGPoint(x: CGFloat.nan, y: 0), shown: false, width: 240) && !M.peekWants(CGPoint(x: 1, y: -3), shown: false, width: 240), "invalid or out-of-window positions never reveal it")
    check(M.peekRegion(width: 300).width == 312, "the revealed region follows the saved width")
}

// The command bar's hint is the menu item's current binding. A private registry and menu stand in for the shell's.
private final class HintMenuTarget: NSObject { @objc func command(_ sender: Any?) {}; @objc func toggleSidebar(_ sender: Any?) {} }

@MainActor
private func runShortcutHintTests() {
    let target = HintMenuTarget()
    let menu = NSMenu(), view = NSMenu(title: "View")
    let reload = NSMenuItem(title: "Reload", action: NSSelectorFromString("command:"), keyEquivalent: "r")
    reload.representedObject = "IDC_RELOAD"; reload.target = target; reload.keyEquivalentModifierMask = [.command]
    let toggle = NSMenuItem(title: "Toggle Sidebar", action: NSSelectorFromString("toggleSidebar:"), keyEquivalent: "s")
    toggle.target = target; toggle.keyEquivalentModifierMask = [.command]
    view.addItem(reload); view.addItem(toggle)
    let top = NSMenuItem(title: "View", action: nil, keyEquivalent: ""); top.submenu = view; menu.addItem(top)
    let registry = ShortcutRegistry()
    registry.identify = ChromiumShortcuts.identity
    registry.capture(menu, skippingMenus: [])
    registry.apply([:])
    typealias Step = ChromiumPaletteItem.Step
    let reloadStep = Step(operation: "command", command: "IDC_RELOAD"), toggleStep = Step(operation: "toggle")
    func hint(_ step: Step, supplied: String? = nil) -> String? { ChromiumShortcuts.hint(for: step, supplied: supplied, in: registry) }
    check(hint(reloadStep) == "⌘R" && hint(toggleStep) == "⌘S", "a command's hint is its menu item's default binding")
    registry.apply(["IDC_RELOAD": KeyBinding(key: "j", command: true, shift: false, option: true, control: false)])
    check(hint(reloadStep) == "⌥⌘J" && hint(toggleStep) == "⌘S", "an edited shortcut shows in the hint and leaves other commands alone")
    registry.apply(["IDC_RELOAD": .none])
    check(hint(reloadStep, supplied: "⌘R") == nil, "a removed shortcut has no hint, even when the layout supplied one")
    registry.apply([:])
    check(hint(reloadStep) == "⌘R", "restoring defaults restores the hint")
    check(hint(Step(operation: "navigate", name: "https://example.com"), supplied: "Tab") == "Tab" && hint(Step(operation: "command", command: "IDC_UNKNOWN"), supplied: "⌃⌘D") == "⌃⌘D",
          "steps without a registered menu command keep the supplied hint")
}

// A neighbouring Space's preview keeps each page's origin (for its site icon) but never its address.
@MainActor
private func runNeighbourIconTests(root: URL) {
    let owner = Bridge(root.appendingPathComponent("neighbour-icons", isDirectory: true))
    let window = UUID()
    _ = owner.request("openWindow", window)
    _ = owner.request("createTab", window, ["url": "https://user:secret@Example.com:8443/private/path?q=1#frag", "title": "Secret page"])
    _ = owner.request("createTab", window, ["url": "not a web address", "title": "Local"])
    let space = model(owner.request("snapshot", window)).currentWorkspace
    let preview = ChromiumSpacePreview(space)
    check(preview.tabs.first { $0.title == "Secret page" }?.origin == "https://example.com:8443", "a preview row keeps only the page's origin")
    check(preview.tabs.first { $0.title == "Local" }?.origin == nil, "a row with no web origin has none")
    let encoded = String(decoding: try! JSONEncoder().encode(preview), as: UTF8.self)
    check(!encoded.contains("private/path") && !encoded.contains("secret@") && !encoded.contains("frag"), "the preview carries no path, query, fragment or credentials")
    let old = try? JSONDecoder().decode(ChromiumSpacePreview.Row.self, from: Data(#"{"id":"\#(UUID().uuidString)","title":"t","depth":0,"folder":false,"collapsed":false}"#.utf8))
    check(old != nil && old?.origin == nil, "a row without an origin still decodes")
}

// Which rows offer a mute button comes from the media tracker's reports, through the layout bridge the shell calls.
@MainActor
private func runRowMuteTests(root: URL) {
    let owner = Bridge(root.appendingPathComponent("row-mute", isDirectory: true))
    let window = UUID()
    func report(_ browser: Int, playing: Bool) {
        let body: [String: Any] = ["flareMedia": true, "playing": playing, "hasMedia": true, "hasVideo": false, "muted": false]
        _ = owner.request("mediaReport", window, ["browser": browser, "name": String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)])
    }
    func playing(_ browsers: [Int]) -> [Int] {
        // The shell asks with no visible page so the focused page's own row can mute too.
        owner.request("mediaPlayer", window, ["browsers": browsers, "visibleBrowsers": []])["playingBrowsers"] as? [Int] ?? []
    }
    check(playing([1, 2, 3]).isEmpty, "with nothing reported no row offers mute")
    report(2, playing: true); report(3, playing: false)
    check(playing([1, 2, 3]) == [2], "only a page whose media is playing offers mute")
    check(playing([1, 3]).isEmpty, "a page outside the window's pages never does")
    report(2, playing: false)
    check(playing([1, 2, 3]).isEmpty, "paused media drops the button (a muted page keeps it through its own muted state)")
    _ = owner.request("mediaForget", window, ["browser": 2])
    report(1, playing: true)
    check(playing([1, 2]) == [1], "the page on screen offers mute as well, as in the WebKit app")
}

// Change Icon for a pinned page or Favorite, through the shared model.
@MainActor
private func runPageIconTests(root: URL) {
    let dir = root.appendingPathComponent("page-icons", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    _ = owner!.request("openWindow", window)
    let pinned = id(owner!.request("createTab", window, ["url": "https://example.com/pinned"]))
    let plain = id(owner!.request("createTab", window, ["url": "https://example.com/plain"]))
    _ = owner!.request("pin", window, ["id": pinned.uuidString, "url": "https://example.com/pinned"])
    func icon(_ page: UUID) -> String? { model(owner!.request("snapshot", window)).savedPage(page)?.customIcon }
    check(ok(owner!.request("setPageIcon", window, ["id": pinned.uuidString, "name": "🔥"])) && icon(pinned) == "🔥", "a pinned page takes an emoji icon")
    check(code(owner!.request("setPageIcon", window, ["id": pinned.uuidString, "name": "ab"])) != nil && icon(pinned) == "🔥", "more than one character is refused and changes nothing")
    check(code(owner!.request("setPageIcon", window, ["id": plain.uuidString, "name": "🔥"])) != nil, "an ordinary tab has no custom icon")
    owner = nil; owner = Bridge(dir)
    _ = owner!.request("openWindow", window)
    check(icon(pinned) == "🔥", "the icon survives restart")
    check(ok(owner!.request("setPageIcon", window, ["id": pinned.uuidString, "name": ""])) && icon(pinned) == nil, "empty returns to the site's icon")
}
