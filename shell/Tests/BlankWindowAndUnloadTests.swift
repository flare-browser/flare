import Foundation
import AppKit

// Windowless. Nothing here opens Chromium, the network or the user's
// clipboard, and everything persisted lives under `root`.

@MainActor
func runBlankWindowAndUnloadTests(root: URL) {
    runTabUnloadingTests(root: root)
    runBlankWindowTests()
    runCrossSpaceSplitTests(root: root)
}

/// Sidebar actions the checks capture.
private var sentActions: [String] = []

@MainActor
private func sidebarHost() -> UnsafeMutableRawPointer? {
    let box = NSObject()
    return flareSidebarCreate(Unmanaged.passRetained(box).toOpaque()) { text, _ in if let text { sentActions.append(String(cString: text)) } }
}
@MainActor
private func update(_ host: UnsafeMutableRawPointer, _ snapshot: [String: Any]) -> Bool {
    let data = try! JSONSerialization.data(withJSONObject: snapshot)
    return data.withUnsafeBytes { flareSidebarUpdate(host, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
}
@MainActor
private func perform(_ host: UnsafeMutableRawPointer, _ action: [String: Any]) -> Bool {
    let data = try! JSONSerialization.data(withJSONObject: action)
    return data.withUnsafeBytes { flareSidebarPerformAction(host, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
}

// a blank window is a sidebar over live pages only, like a private one: no layout reaches it and no
// layout action leaves it. That it never registers with the owner is the shell's side, checked in the runtime suite.
@MainActor
private func runBlankWindowTests() {
    guard let host = sidebarHost() else { check(false, "the sidebar host is created for the blank window checks"); return }
    defer { Unmanaged<NSView>.fromOpaque(host).release() }
    let page: [String: Any] = ["id": 7, "title": "Example", "displayHost": "example.com", "url": "https://example.com/", "loading": false, "canSave": true]
    let layout = (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(ChromiumSidebarLayout(model: .fresh())))) ?? [:]
    check(update(host, ["pages": [page], "selected": 7, "isPrivate": false, "isBlank": true]), "a blank window's snapshot is its live pages")
    check(!update(host, ["pages": [page], "selected": 7, "isPrivate": false, "isBlank": true, "workspaceLayout": layout]), "a blank window never carries a saved layout")
    sentActions = []
    check(perform(host, ["operation": "select", "id": 7]) && perform(host, ["operation": "new"]) && sentActions.count == 2, "its pages are selected and opened like any live page")
    check(!perform(host, ["operation": "selectPage", "record": UUID().uuidString]) && !perform(host, ["operation": "pinPage", "record": UUID().uuidString])
          && !perform(host, ["operation": "tidyTabs", "workspace": UUID().uuidString])
          && !perform(host, ["operation": "splitFromSpace", "record": UUID().uuidString, "name": "right"]) && sentActions.count == 2, "saved-page and Space actions are refused there")
    check(update(host, ["pages": [page], "selected": 7, "isPrivate": false]), "a snapshot without the blank flag still decodes")
}
// a page of another Space joins a split here. It moves into this Space first, as a cross-Space split
// drop does in the WebKit app; the command bar is where the other Spaces' pages are found.
@MainActor
private func runCrossSpaceSplitTests(root: URL) {
    let owner = Bridge(root.appendingPathComponent("cross-space-split", isDirectory: true))
    let window = UUID()
    let home = model(owner.request("openWindow", window)).selectedWorkspaceID
    let here = id(owner.request("createTab", window, ["url": "https://example.com/here", "title": "Here"]))
    let other = id(owner.request("createWorkspace", window, ["name": "Research"]))
    let tab = id(owner.request("createTab", window, ["url": "https://example.com/paper", "title": "Paper draft"]))
    let pin = id(owner.request("createTab", window, ["url": "https://example.com/notes", "title": "Notes"]))
    let favorite = id(owner.request("createTab", window, ["url": "https://example.com/mail", "title": "Mail"]))
    let blank = id(owner.request("createTab", window))
    _ = owner.request("pin", window, ["id": pin.uuidString, "url": "https://example.com/notes"])
    _ = owner.request("favorite", window, ["id": favorite.uuidString, "url": "https://example.com/mail"])
    _ = owner.request("selectWorkspace", window, ["id": home.uuidString])
    _ = owner.request("selectTab", window, ["id": here.uuidString])
    func palette(_ text: String) -> [[String: Any]] {
        (owner.request("palette", window, ["name": text, "url": "https://example.com/here"])["palette"] as? [[String: Any]] ?? [])
            .filter { ($0["step"] as? [String: Any])?["operation"] as? String == "splitFromSpace" }
    }
    func records(_ items: [[String: Any]]) -> Set<String> { Set(items.compactMap { ($0["step"] as? [String: Any])?["record"] as? String }) }
    let offered = palette("split")
    check(records(offered) == Set([tab, pin, favorite].map(\.uuidString)), "the command bar offers the other Space's pages for a split, but not its blank tab")
    check(offered.count == 12 && offered.allSatisfy { $0["subtitle"] as? String == "Existing tab • Research" } && offered.contains { $0["title"] as? String == "Split right: Paper draft" },
          "each page is offered in the four directions, named as the WebKit command bar names them, with its Space")
    check(palette("paper").isEmpty && palette("").isEmpty, "they are offered only when the text says split")
    check(records(palette("split paper")) == [tab.uuidString] && records(palette("split research")).count == 3, "more words narrow the pages by title, address or Space")
    check((owner.request("palette", window, ["name": "split", "isPrivate": true])["palette"] as? [[String: Any]] ?? []).allSatisfy { ($0["step"] as? [String: Any])?["operation"] as? String != "splitFromSpace" },
          "a private window is offered none")

    func adopt(_ source: UUID, _ target: UUID) -> [String: Any] { owner.request("adoptForSplit", window, ["id": source.uuidString, "target": target.uuidString]) }
    func sidebar() -> ChromiumSidebarLayout? {
        (owner.request("snapshot", window, ["sidebar": true])["sidebar"]).flatMap { try? FlareJSON.decoder().decode(ChromiumSidebarLayout.self, from: JSONSerialization.data(withJSONObject: $0)) }
    }
    let before = model(owner.request("snapshot", window))
    check(sidebar()?.offersCrossSpaceSplit == true, "the page menu points at the command bar while another Space shares the profile")
    check(code(adopt(tab, tab)) == "split" && code(adopt(tab, pin)) == "split", "the page to split with must be in this window's Space")
    check(code(adopt(here, here)) == "split" && code(adopt(UUID(), here)) == "split", "the page that joins must be a page of another Space")
    check(model(owner.request("snapshot", window)) == before, "a refused request moves nothing")

    // Another profile: refused cleanly, and not offered.
    let work = id(owner.request("createProfile", window, ["name": "Work"]))
    check(ok(owner.request("assignProfile", window, ["id": other.uuidString, "profile": work.uuidString])), "the other Space joins a profile")
    let refused = adopt(tab, here)
    check(code(refused) == "profile" && ((refused["error"] as? [String: Any])?["message"] as? String)?.contains("Research") == true
          && model(owner.request("snapshot", window)) == before, "a page of another profile's Space is refused by name and nothing moves")
    check(palette("split").isEmpty && sidebar()?.offersCrossSpaceSplit == false, "and it is neither listed nor hinted at")
    check(ok(owner.request("assignProfile", window, ["id": other.uuidString])) && palette("split").count == 12, "back in the same profile its pages are offered again")

    // The move keeps each page's kind and identity; the split is then an ordinary one in this Space.
    check(ok(adopt(tab, here)), "an ordinary tab of the other Space is adopted")
    var after = model(owner.request("snapshot", window))
    check(after.location(of: tab) == .regular(workspace: home) && after.selectedWorkspaceID == home && after.currentWorkspace.selectedID == here
          && after.workspace(other)?.tabs.contains { $0.id == tab } == false, "it is now a tab of this Space, and the selection has not moved")
    let splits = owner.request("snapshot", window)["splits"]!
    check(ok(owner.request("placeSplit", window, ["id": tab.uuidString, "target": here.uuidString, "name": "right", "expectedSplits": splits])), "and splits with the selected page like any page here")
    let placed = try? FlareJSON.decoder().decode(SplitDocument.self, from: JSONSerialization.data(withJSONObject: owner.request("snapshot", window)["splits"]!))
    check(placed?.groups.count == 1 && placed?.groups.first?.workspaceID == home && Set(placed?.groups.first?.tabIDs ?? []) == [tab, here], "the split belongs to this Space and holds both pages")
    check(ok(adopt(pin, here)) && ok(adopt(favorite, here)), "a pinned page and a Favorite are adopted too")
    after = model(owner.request("snapshot", window))
    check(after.pinnedWorkspace(of: pin)?.id == home && after.favoriteOwner(of: favorite) == home && after.savedPage(pin)?.url == "https://example.com/notes",
          "they stay a pinned page and a Favorite, with their saved addresses, as in the WebKit app")
    check(!records(palette("split")).contains(tab.uuidString) && palette("split").isEmpty, "pages already here are no longer offered from elsewhere")

    // The typed sidebar action the command bar's choice becomes.
    guard let host = sidebarHost(), let layout = sidebar(), let wire = try? JSONSerialization.jsonObject(with: JSONEncoder().encode(layout)) else {
        check(false, "a sidebar is made for the cross-Space action checks"); return
    }
    defer { Unmanaged<NSView>.fromOpaque(host).release() }
    check(update(host, ["pages": [], "selected": 0, "isPrivate": false, "workspaceLayout": wire]), "the sidebar takes the window's layout")
    sentActions = []
    check(perform(host, ["operation": "splitFromSpace", "record": blank.uuidString, "name": "bottom"]) && sentActions.last?.contains("splitFromSpace") == true,
          "a page outside this Space is passed on for the layout owner to judge")
    check(!perform(host, ["operation": "splitFromSpace", "record": here.uuidString, "name": "right"])
          && !perform(host, ["operation": "splitFromSpace", "record": blank.uuidString, "name": "sideways"])
          && !perform(host, ["operation": "splitFromSpace", "record": blank.uuidString, "name": "right", "anchor": UUID().uuidString]) && sentActions.count == 1,
          "a page of this Space, an unknown direction or an anchor that is not here is refused")
}

// Tab unloading and Auto-Archive, through the two requests the native sweep makes.
@MainActor
private func runTabUnloadingTests(root: URL) {
    let owner = Bridge(root.appendingPathComponent("tab-unloading", isDirectory: true))
    let window = UUID(), peer = UUID()
    _ = owner.request("openWindow", window)
    _ = owner.request("openWindow", peer)
    func tab(_ path: String) -> UUID { id(owner.request("createTab", window, ["url": "https://example.com/\(path)", "select": false])) }
    let shown = tab("shown"), idle = tab("idle"), fresh = tab("fresh"), loading = tab("loading"), playing = tab("playing")
    let left = tab("left"), right = tab("right"), pinned = tab("pinned"), drifted = tab("drifted"), other = tab("other")
    let blank = id(owner.request("createTab", window, ["select": false]))
    _ = owner.request("pin", window, ["id": pinned.uuidString, "url": "https://example.com/pinned"])
    _ = owner.request("favorite", window, ["id": drifted.uuidString, "url": "https://example.com/drifted"])
    _ = owner.request("selectTab", window, ["id": shown.uuidString])
    _ = owner.request("selectTab", peer, ["id": other.uuidString])
    let splits = owner.request("snapshot", window)["splits"]!
    check(ok(owner.request("placeSplit", window, ["id": left.uuidString, "target": right.uuidString, "name": "right", "expectedSplits": splits])), "two pages are split for the unloading checks")
    let records = [shown, idle, fresh, loading, playing, left, right, pinned, drifted, other, blank]
    func browser(_ record: UUID) -> Int { records.firstIndex(of: record)! + 1 }
    func page(_ record: UUID, idle seconds: Double = 7200, visible: Bool = false, loading: Bool = false, url: String? = nil) -> [String: Any] {
        var fields: [String: Any] = ["browser": browser(record), "record": record.uuidString, "idle": seconds, "visible": visible, "loading": loading]
        if let url { fields["url"] = url }
        return fields
    }
    let media: [String: Any] = ["flareMedia": true, "playing": true, "hasMedia": true, "hasVideo": false, "muted": false]
    _ = owner.request("mediaReport", window, ["browser": browser(playing), "name": String(decoding: try! JSONSerialization.data(withJSONObject: media), as: UTF8.self)])
    var pages: [[String: Any]] = [
        page(shown, visible: true), page(idle), page(fresh, idle: 60), page(loading, loading: true), page(playing), page(left), page(right),
        page(pinned, url: "https://example.com/pinned"), page(drifted, url: "https://example.com/elsewhere"), page(other), page(blank),
    ]
    func plan(_ fields: [String: Any] = [:], operation: String = "idlePlan") -> [String: Any] {
        owner.request(operation, UUID(), ["pages": pages].merging(fields) { $1 })
    }
    func unload(_ reply: [String: Any]) -> [Int] { ((reply["idle"] as? [String: Any])?["unload"] as? [Int] ?? []).sorted() }
    func archive(_ reply: [String: Any]) -> Set<String> { Set((reply["idle"] as? [String: Any])?["archive"] as? [String] ?? []) }
    let first = plan()
    check(ok(first) && first["script"] as? String == PageActivityScript.editedFields, "the plan needs no registered window and carries the WebKit app's edited-fields question")
    check(unload(first) == [browser(idle), browser(pinned)].sorted(), "an hour off screen unloads an idle tab and a pinned tab still on its saved page")
    check(!unload(first).contains(browser(shown)) && !unload(first).contains(browser(other)), "the page each window shows stays loaded, whatever the shell reports")
    check(!unload(first).contains(browser(fresh)) && !unload(first).contains(browser(loading)) && !unload(first).contains(browser(playing)), "a recently shown, loading or playing page stays loaded")
    check(!unload(first).contains(browser(left)) && !unload(first).contains(browser(right)), "split panes stay loaded")
    check(!unload(first).contains(browser(drifted)), "a Favorite that has moved off its saved page stays loaded, because it would reload at the saved one")
    check(!unload(first).contains(browser(blank)), "a blank tab has nothing to reload and stays")
    check(unload(plan(["seconds": 30])).contains(browser(fresh)) && unload(plan(["seconds": 90000])).isEmpty, "the idle time is the caller's when given")
    let extra = (1...8).map { tab("background-\($0)") }
    pages[1]["idle"] = 500
    pages += extra.enumerated().map { index, record in
        ["browser": 100 + index, "record": record.uuidString, "idle": 200 + index, "visible": false, "loading": false]
    }
    check(unload(plan()) == ([browser(idle), browser(pinned)] + Array(103...107)).sorted(),
          "above twelve loaded tabs, the default sweep unloads the oldest eligible pages to reach twelve")
    check(unload(plan(["seconds": 3600])) == [browser(pinned)], "an explicit idle threshold bypasses the loaded tab budget")
    pages.removeLast(extra.count)
    pages[1]["idle"] = 7200
    for record in extra { _ = owner.request("closeTab", window, ["id": record.uuidString]) }
    check(code(plan(["seconds": -1])) == "request" && code(owner.request("idlePlan", UUID(), ["pages": [["browser": "x"]]])) == "request", "malformed sweeps are refused")
    check(archive(first).isEmpty, "nothing is archived before Flare's seven days")

    // Auto-Archive: Flare's interval in Default Spaces, the profile's own in its Spaces.
    let week = Date().timeIntervalSince1970 + 8 * 86400
    let due = archive(plan(["now": week]))
    check(due == Set([idle, fresh, left, right].map(\.uuidString)), "after the interval ordinary tabs that are not shown, busy, pinned or blank are due")
    _ = owner.request("selectTab", peer, ["id": left.uuidString])
    let shownSplit = archive(plan(["now": week]))
    check(!shownSplit.contains(left.uuidString) && !shownSplit.contains(right.uuidString) && shownSplit.contains(other.uuidString),
          "a split on screen protects all its panes, as in the WebKit app; the page the window left is due")
    _ = owner.request("selectTab", peer, ["id": other.uuidString])
    check(unload(plan(["now": week])) == [browser(pinned)], "a tab due for the Archive is archived, not unloaded")
    let work = id(owner.request("createProfile", window, ["name": "Work"]))
    let home = model(owner.request("snapshot", window)).selectedWorkspaceID
    check(ok(owner.request("assignProfile", window, ["id": home.uuidString, "profile": work.uuidString])), "the Space joins a profile")
    check(ok(owner.request("setSetting", window, ["name": "autoArchive", "value": "off", "profile": work.uuidString])) && archive(plan(["now": week])).isEmpty,
          "a profile that never archives protects its Spaces")
    let later = Date().timeIntervalSince1970 + 13 * 3600
    check(ok(owner.request("setSetting", window, ["name": "autoArchive", "value": "hours12", "profile": work.uuidString])) && archive(plan(["now": later])) == due,
          "a profile's shorter interval applies to its Spaces")
    check((owner.request("profileSettings", window, ["profile": work.uuidString])["settingsInfo"] as? [String: Any]).flatMap { $0["effective"] as? [String: Any] }?["autoArchive"] as? String == "hours12",
          "Profile Settings reports the interval in effect")
    // The shell asked the pages: `fresh` answered that it holds edited fields, so only `idle` is handed back.
    let before = model(owner.request("snapshot", window))
    check(archive(plan(["now": later, "ids": [playing.uuidString, pinned.uuidString, shown.uuidString]], operation: "archiveInactive")).isEmpty
          && model(owner.request("snapshot", window)) == before, "tabs that are not due are never archived, whatever is handed back")
    var notices: [String] = []
    let observer = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumLayoutNotice"), object: nil, queue: nil) {
        if let text = $0.userInfo?["text"] as? String { notices.append(text) }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    let done = plan(["now": later, "ids": [idle.uuidString]], operation: "archiveInactive")
    let after = model(owner.request("snapshot", window))
    check(archive(done) == [idle.uuidString] && after.location(of: idle) == .archived && after.archived(idle)?.reason == .inactive, "the tab that passed moves to the Archive as inactive")
    check(after.location(of: fresh) != .archived && after.currentWorkspace.selectedID == shown, "the tab that did not pass stays, and so does the selection")
    check(notices == ["Archived 1 inactive tab. Find it in Library ▸ Archive."], "the first window is told, in the WebKit app's words")
    pages.removeAll { ($0["record"] as? String) == idle.uuidString }
    check(code(owner.request("pageInfo", window, ["id": idle.uuidString])) == "missingPage", "the archived tab's page is one the shell closes as missing")
    check(ok(owner.request("restoreArchived", window, ["id": idle.uuidString])) && model(owner.request("snapshot", window)).location(of: idle) != .archived, "it restores from the Archive")
}
