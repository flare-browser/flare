import AppKit
import Foundation

// UI tests. Windowless: pure logic behind the Page Tools popover and the address pill's menu.

/// Every request the old flat Page Tools menu could send (a window with a layout, not private, translation available).
private let legacyPageToolsRequests: [ChromiumPageToolsRequest] = [
    .op(.copyPageLink, name: "address"), .op(.copyPageLink, name: "markdown"), .op(.copyPageLink, name: "quote"), .op(.pasteAndGo),
    .op(.showSiteSettings), .op(.translatePage), .op(.translateSelection),
    .op(.clearSiteData, name: "cookies"), .op(.clearSiteData, name: "cache"),
    .op(.emulateDevice, name: "off"),
    .command(.find), .op(.showDownloads), .command(.history), .command(.reopenClosed), .op(.showArchive),
    .op(.showBoostEditor), .op(.showBoosts),
    .command(.extensions), .command(.webStore), .op(.installStoreItem),
    .op(.importData), .op(.exportBookmarks),
    .command(.developer), .command(.printPage), .command(.privateWindow)
]

@MainActor
func runPageToolsTests(root: URL) {
    check(!ChromiumPageToolsContext(url: "about:blank").stylesSite && !ChromiumPageToolsContext(url: nil).stylesSite
          && ChromiumPageToolsContext(url: "https://en.wikipedia.org/wiki/Saturn_V").stylesSite
          && !ChromiumPageToolsContext(url: "https://example.com", isPrivate: true).stylesSite,
          "page tools: Site Style is offered only on a web page, never on the empty window or a blank page")
    let full = ChromiumPageToolsContext(url: "https://example.com/a", canReopen: true, canTranslatePage: true, canTranslateSelection: true)
    let reachable = Set(ChromiumPageToolsLayout.overflow(full).flatMap { $0.flatMap(\.requests) }.map(\.debug) + ChromiumPageToolsLayout.directRequests(full).map(\.debug))
    for request in legacyPageToolsRequests { check(reachable.contains(request.debug), "old action \(request.debug) is still reachable") }
    let deviceNames = DeviceEmulation.profiles.map(\.name)
    check(deviceNames.allSatisfy { reachable.contains(ChromiumPageToolsRequest.op(.emulateDevice, name: $0).debug) }, "every Emulate Device profile is in the overflow")

    let ids = ChromiumPageToolsLayout.overflow(full).flatMap { $0.map(\.id) }
    check(Set(ids).count == ids.count && ChromiumPageToolsLayout.overflow(full).allSatisfy { !$0.isEmpty }, "overflow rows are unique and no group is empty")
    check(ChromiumPageToolsLayout.overflow(full).flatMap { $0 }.count <= 18, "the overflow stays compact at the top level")
    check(ChromiumPageToolsLayout.columns == 4, "four columns like the reference")

    let privateContext = ChromiumPageToolsContext(url: "https://example.com", isPrivate: true, canTranslatePage: false, canTranslateSelection: false)
    let privateRequests = Set(ChromiumPageToolsLayout.overflow(privateContext).flatMap { $0.flatMap(\.requests) }.map(\.debug))
    let hidden: [ChromiumPageToolsRequest] = [.op(.showArchive), .op(.showBoosts), .op(.importData), .op(.exportBookmarks), .command(.reopenClosed), .op(.translatePage)]
    check(hidden.allSatisfy { !privateRequests.contains($0.debug) }, "a private window omits library, import and unavailable translation")
    let noReopen = ChromiumPageToolsLayout.overflow(ChromiumPageToolsContext(url: nil, canReopen: false)).flatMap { $0 }
    check(noReopen.contains { if case .item(let entry) = $0 { return entry.request == .command(.reopenClosed) && !entry.enabled } else { return false } }, "Reopen Closed Tab is dimmed with nothing to reopen")
    // Page capture is gone (macOS screenshots replace it): no Capture entry in the popover and no capture sidebar action.
    let titles = ChromiumPageToolsLayout.overflow(full).flatMap { $0 }.compactMap { node -> String? in if case .item(let entry) = node { return entry.title } else { return nil } }
    check(!titles.contains { $0.localizedCaseInsensitiveContains("capture") }, "the Page Tools overflow lists no Capture entry")
    check(ChromiumSidebarAction.Operation(rawValue: "capture") == nil, "the sidebar has no capture action")

    // State labels and rows.
    check(ChromiumPageToolsRows.stateLabel("allow") == "Allowed" && ChromiumPageToolsRows.stateLabel("block") == "Blocked" && ChromiumPageToolsRows.stateLabel("deny") == "Blocked"
          && ChromiumPageToolsRows.stateLabel("ask") == "Ask" && ChromiumPageToolsRows.stateLabel(nil) == "Manage" && ChromiumPageToolsRows.stateLabel("??") == "Manage", "permission states read as words, unknown ones as Manage")
    let rows = ChromiumPageToolsRows.rows(full, permissions: .init(camera: "block", microphone: "ask", notifications: "allow"))
    check(rows.map(\.id) == ["location", "camera", "microphone", "notifications", "developer"], "a web page lists its permissions, then Developer Tools")
    check(rows.first { $0.id == "location" }?.state == "Blocked" && rows.first { $0.id == "camera" }?.state == "Blocked" && rows.first { $0.id == "notifications" }?.state == "Allowed", "rows carry the saved answers and Location stays Blocked")
    check(rows.filter { $0.id != "developer" }.allSatisfy { $0.request == .op(.showSiteSettings) } && rows.last?.request == .command(.developer), "permission rows open Site Settings")
    check(ChromiumPageToolsRows.rows(ChromiumPageToolsContext(url: "chrome://settings")).map(\.id) == ["developer"], "a non-web page has no permission rows")

    // Chip.
    check(ChromiumPageToolsChip.chip(url: "https://a.example")?.title == "Secure" && ChromiumPageToolsChip.chip(url: "http://a.example")?.warns == true
          && ChromiumPageToolsChip.chip(url: "chrome://newtab") == nil && ChromiumPageToolsChip.chip(url: nil) == nil, "the chip says Secure, warns on http and hides for other pages")

    // Web URL and request identity.
    check(full.webURL?.host == "example.com" && ChromiumPageToolsContext(url: "file:///tmp/x").webURL == nil && ChromiumPageToolsContext(url: "https://").webURL == nil, "only http and https pages with a host can be shared")
    check(ChromiumPageToolsRequest.op(.clearSiteData, name: "cookies") != .op(.clearSiteData, name: "cache"), "requests differ by name")

    // Address pill menu.
    check(ChromiumAddressDisplay.fullText(url: "https://www.example.com/a/b?q=1") == "www.example.com/a/b?q=1" && ChromiumAddressDisplay.fullText(url: "https://example.com/") == "example.com"
          && ChromiumAddressDisplay.fullText(url: "http://example.com/x/") == "example.com/x/" && ChromiumAddressDisplay.fullText(url: "chrome://newtab") == nil && ChromiumAddressDisplay.fullText(url: nil) == nil, "Show Full URL drops the scheme and a bare trailing slash")
    let snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false)
    let shown = ChromiumAddressMenuPlan(snapshot: snapshot, showsFullURL: true, empty: false)
    check(shown.urlToggleTitle == "Show Domain Only" && ChromiumAddressMenuPlan(snapshot: snapshot, showsFullURL: false, empty: true).urlToggleTitle == "Show Full URL", "the URL toggle names its next state")
    check(shown.toolbarTitle == "Hide Toolbar" && !shown.hasAddress, "the toolbar toggle and address availability follow the snapshot")

    // Snapshot data the popover reads: permissions, Developer Tools, extensions.
    let json = #"{"pages":[{"id":1,"title":"A","displayHost":"a.example","url":"https://a.example/","loading":false,"canSave":true}],"selected":1,"isPrivate":false,"sitePermissions":{"origin":"https://a.example","camera":"block","microphone":"ask","notifications":"allow","geolocation":"block"},"developerToolsOpen":true,"extensions":[{"id":"u","name":"Unpinned","title":"","enabled":true,"pinned":false},{"id":"p","name":"Pinned","title":"","enabled":true,"pinned":true}]}"#
    if let decoded = try? JSONDecoder().decode(ChromiumSidebarSnapshot.self, from: Data(json.utf8)) {
        let permissions = ChromiumPageToolsPermissions(snapshot: decoded)
        let snapshotRows = ChromiumPageToolsRows.rows(ChromiumPageToolsContext(snapshot: decoded), permissions: permissions, developerToolsOpen: decoded.developerToolsOpen == true)
        check(snapshotRows.map(\.state) == ["Blocked", "Blocked", "Ask", "Allowed", "Open"], "the Settings rows read the snapshot's saved permissions and open Developer Tools")
        check(ChromiumPageToolsRows.extensionOrder(decoded.extensions ?? []).map(\.id) == ["p", "u"], "the extension grid lists the snapshot's extensions, pinned first")
    } else { check(false, "the snapshot decodes sitePermissions and developerToolsOpen") }
    check(ChromiumPageToolsPermissions(snapshot: snapshot) == nil && ChromiumPageToolsRows.rows(full).first { $0.id == "camera" }?.state == "Manage",
          "without saved answers the rows still say Manage")
    check(ChromiumPageToolsRows.rows(full).last?.state == "Inspect", "Developer Tools read Inspect while closed")

    // Anchored panel placement (screen coordinates, bottom-left origin).
    let screen = CGRect(x: 0, y: 0, width: 1000, height: 800)
    let below = ChromiumAnchoredPlacement.place(anchor: CGRect(x: 400, y: 700, width: 30, height: 28), size: CGSize(width: 288, height: 400), edge: .top, visible: screen)
    check(below.frame.maxY == 698 && below.frame.midX == 415 && below.arrowX == 144, "the panel hangs centred under its button with the arrow at the button")
    let edge = ChromiumAnchoredPlacement.place(anchor: CGRect(x: 960, y: 700, width: 30, height: 28), size: CGSize(width: 288, height: 400), edge: .top, visible: screen)
    check(edge.frame.maxX == 992 && edge.arrowX <= 288 - ChromiumAnchoredPlacement.radius - ChromiumAnchoredPlacement.arrowHalfWidth && edge.arrowX > 200,
          "near the screen edge the panel stays inside and the arrow keeps clear of the rounded corner")
    let above = ChromiumAnchoredPlacement.place(anchor: CGRect(x: 100, y: 10, width: 30, height: 30), size: CGSize(width: 244, height: 300), edge: .bottom, visible: screen)
    check(above.frame.minY == 42 && above.frame.minX == 8, "a bottom-bar panel stands above its button and stays inside the screen")

    // Context clicks, row addresses and the empty-area menu.
    check(ChromiumContextClick.opensMenu(type: .rightMouseDown, modifiers: []) && ChromiumContextClick.opensMenu(type: .leftMouseDown, modifiers: .control)
          && !ChromiumContextClick.opensMenu(type: .leftMouseDown, modifiers: []) && !ChromiumContextClick.opensMenu(type: .leftMouseDown, modifiers: [.control, .command]),
          "a right-click or a Control-click opens a sidebar menu; a plain click does not")
    var space = BrowserModel.fresh().currentWorkspace
    let tab = TabRecord(id: UUID(), url: "https://saved.example/", title: "T"), blank = TabRecord(id: UUID(), url: nil, title: "New Tab")
    space.tabs = [tab, blank]
    check(ChromiumRowAddress.address(live: "https://live.example/x", workspace: space, record: tab.id) == "https://live.example/x"
          && ChromiumRowAddress.address(live: "chrome://newtab/", workspace: space, record: tab.id) == "https://saved.example/"
          && ChromiumRowAddress.address(live: nil, workspace: space, record: blank.id) == nil, "Copy URL and Duplicate use the row's own web address")
    check(ChromiumSpaceAreaPlan(tabs: 0, canUndoTidy: false) == .init(tabs: 0, canUndoTidy: false) && !ChromiumSpaceAreaPlan(tabs: 1, canUndoTidy: false).tidy
          && ChromiumSpaceAreaPlan(tabs: 2, canUndoTidy: false).tidy && ChromiumSpaceAreaPlan(tabs: 1, canUndoTidy: false).clear && !ChromiumSpaceAreaPlan(tabs: 0, canUndoTidy: false).clear,
          "the empty-area menu offers Tidy for two tabs and Clear for one")
}

private extension ChromiumPageToolsRequest {
    var debug: String { "\(operation.rawValue)/\(command?.rawValue ?? "")/\(name ?? "")" }
}
