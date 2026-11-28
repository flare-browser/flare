import Foundation

// Dragging pages between Spaces (App/Spaces/SpaceDrag.swift). Windowless: drop target
// resolution, the spring-open timer, the drag's life and the move payload, then the layout owner's `moveTabs` with an
// area, a folder and a whole split. The drag itself, the preview and the animations need a live window.

@MainActor
func runSpaceDragTests(root: URL) {
    spaceDragPlacementTests()
    spaceDragPayloadTests()
    spaceDragSpringTests()
    spaceDragStateTests()
    spaceDragOwnerTests(root: root)
}

private func spaceDragWorkspace() -> (Workspace, fav: [UUID], pins: [UUID], folder: UUID, inFolder: UUID, tabs: [UUID]) {
    let fav = [UUID(), UUID()], pins = [UUID(), UUID()], folder = UUID(), inFolder = UUID(), tabs = [UUID(), UUID(), UUID()]
    let saved = { (id: UUID) in SavedPage(id: id, url: "https://example.com/\(id.uuidString.prefix(4))", title: "Saved") }
    var space = Workspace(id: UUID(), name: "Target", icon: nil, color: .gray,
                          pinTree: [.page(saved(pins[0])), .folder(PinFolder(id: folder, name: "F", collapsed: false, children: [.page(saved(inFolder))])), .page(saved(pins[1]))],
                          tabs: tabs.map { TabRecord(id: $0, url: "https://example.com/t", title: "Tab") })
    space.favorites = fav.map(saved)
    return (space, fav, pins, folder, inFolder, tabs)
}

private func spaceDragPlacementTests() {
    typealias P = ChromiumSpacePlacement
    let (space, fav, pins, folder, inFolder, tabs) = spaceDragWorkspace()
    check(P.at(row: tabs[1], intent: .before, in: space) == P(area: .regular, before: tabs[1]), "a drop on a today tab's upper half goes before it")
    check(P.at(row: tabs[1], intent: .after, in: space) == P(area: .regular, before: tabs[2]), "a drop on a today tab's lower half goes before the next tab")
    check(P.at(row: tabs[2], intent: .after, in: space) == P(area: .regular, before: nil), "a drop after the last tab goes to the end of today")
    check(P.at(row: pins[0], intent: .after, in: space) == P(area: .pinned, folder: nil, before: folder), "a drop after a pinned page keeps the pinned order (a folder can be next)")
    check(P.at(row: folder, intent: .into, in: space) == P(area: .pinned, folder: folder), "a drop in a folder's middle goes into the folder")
    check(P.at(row: inFolder, intent: .before, in: space) == P(area: .pinned, folder: folder, before: inFolder), "a drop on a page in a folder stays in that folder")
    check(P.at(row: pins[1], intent: .into, in: space) == P(area: .pinned, folder: nil, before: pins[1]), "into on a page (not a folder) is a drop before it")
    check(P.at(row: fav[0], intent: .after, in: space) == P(area: .favorites, before: fav[1]), "a drop on a Favorite places among the Favorites")
    check(P.at(row: UUID(), intent: .before, in: space) == nil, "a row that is not in the Space resolves to no place")
    check(P.todayTop(space) == P(area: .regular, before: tabs[0]), "the divider and New Tab row put a page first among today's tabs")
    var empty = space; empty.tabs = []
    check(P.todayTop(empty) == P(area: .regular, before: nil), "an empty today list takes the page as its only tab")
    check(P.pinnedEnd == P(area: .pinned) && P.favoritesEnd == P(area: .favorites), "the name row and Favorites grid append")

    check(P.intent(y: 14 + 5, height: 34, gap: 14, folder: false) == .before && P.intent(y: 14 + 30, height: 34, gap: 14, folder: false) == .after,
          "the row's halves below the opened gap decide before or after")
    check(P.intent(y: 2, height: 34, gap: 14, folder: false) == .before, "a drop in the gap itself is before the row")
    check(P.intent(y: 14 + 17, height: 34, gap: 14, folder: true) == .into && P.intent(y: 14 + 3, height: 34, gap: 14, folder: true) == .before,
          "a folder's middle third takes the page into it")
    check(P.intent(y: .nan, height: 34, folder: false) == nil && P.intent(y: 3, height: 0, folder: false) == nil, "invalid geometry resolves to nothing")
}

private func spaceDragPayloadTests() {
    let (space, fav, pins, folder, _, tabs) = spaceDragWorkspace()
    let other = UUID()
    let one = ChromiumSpaceDragPayload.make(dragged: tabs[0], group: [tabs[0]], workspace: space, splitGroups: [])
    check(one == ChromiumSpaceDragPayload(ids: [tabs[0]], source: space.id, keepsSplit: false), "one dragged tab carries itself from its Space")
    let chosen = ChromiumSpaceDragPayload.make(dragged: tabs[1], group: [pins[0], tabs[1]], workspace: space, splitGroups: [])
    check(chosen?.ids == [pins[0], tabs[1]], "a chosen row carries every chosen row in sidebar order")
    check(ChromiumSpaceDragPayload.make(dragged: tabs[2], group: [pins[0], tabs[1]], workspace: space, splitGroups: [])?.ids == [tabs[2]],
          "a row outside the choice carries only itself")
    check(ChromiumSpaceDragPayload.make(dragged: folder, group: [folder], workspace: space, splitGroups: [])?.ids == [folder], "a pinned folder is carried whole")
    check(ChromiumSpaceDragPayload.make(dragged: fav[0], group: [fav[0]], workspace: space, splitGroups: []) != nil, "a Favorite can be dragged to another Space")
    check(ChromiumSpaceDragPayload.make(dragged: UUID(), group: [], workspace: space, splitGroups: []) == nil, "a record of no Space here carries nothing")
    let split = ChromiumSpaceDragPayload.make(dragged: tabs[0], group: [tabs[0], tabs[1]], workspace: space, splitGroups: [[tabs[1], tabs[0]]])
    check(split?.keepsSplit == true, "exactly a split's members move as that split")
    check(ChromiumSpaceDragPayload.make(dragged: tabs[0], group: [tabs[0]], workspace: space, splitGroups: [[tabs[0], tabs[1]]])?.keepsSplit == false,
          "one member of a split moves out alone")

    let move = one!.request(to: other, placement: nil)
    check(move?.operation == .movePages && move?.workspace == other && move?.records == [tabs[0]] && move?.name == nil && move?.anchor == nil,
          "a drop on a Space dot moves the pages with the Space's own rule")
    let placed = chosen!.request(to: other, placement: ChromiumSpacePlacement(area: .pinned, folder: folder, before: nil))
    check(placed?.name == "pinned" && placed?.folder == folder && placed?.records == [pins[0], tabs[1]], "a drop on an area names it, with its folder")
    check(one!.request(to: space.id, placement: nil) == nil, "a drop back on its own Space's dot changes nothing")
    check(chosen!.request(to: other, placement: ChromiumSpacePlacement(area: .regular, before: tabs[1])) == nil, "a drop beside one of its own pages is refused")
    if let bytes = try? JSONEncoder().encode(placed!), let json = try? JSONSerialization.jsonObject(with: bytes) as? [String: Any] {
        check(json["operation"] as? String == "movePages" && json["workspace"] as? String == other.uuidString && json["folder"] as? String == folder.uuidString,
              "the move encodes as the movePages sidebar action")
    } else { check(false, "the move encodes as JSON") }

    let library = try? JSONSerialization.jsonObject(with: ChromiumSpaceMove.libraryData(tabs[0], to: other, placement: ChromiumSpacePlacement(area: .regular, before: tabs[0]))) as? [String: Any]
    check(library?["operation"] as? String == "movePages" && library?["records"] as? [String] == [tabs[0].uuidString] && library?["name"] as? String == "regular"
          && library?["anchor"] == nil, "the Library's area drop is the same action, never anchored on the page itself")
}

private func spaceDragSpringTests() {
    let a = UUID(), b = UUID(), shown = UUID(), profile = UUID()
    typealias R = ChromiumSpaceSpringRule
    check(R.delay == 0.6, "a hovered Space opens after 0.6 s")
    check(R.canSpring(to: a, shown: shown, spaceProfile: nil, windowProfile: nil, carrying: true), "another Space of the window's profile springs open")
    check(!R.canSpring(to: shown, shown: shown, spaceProfile: nil, windowProfile: nil, carrying: true), "the Space shown does not spring")
    check(!R.canSpring(to: a, shown: shown, spaceProfile: profile, windowProfile: nil, carrying: true), "a Space of another profile does not spring (it opens in another window)")
    check(!R.canSpring(to: a, shown: shown, spaceProfile: nil, windowProfile: nil, carrying: false), "nothing springs without a page being dragged")

    var rule = R()
    rule.enter(a, at: 10)
    check(rule.due(at: 10.59) == nil && abs(rule.progress(at: 10.3) - 0.5) < 0.001, "before the delay nothing opens and the ring is half full at 0.3 s")
    check(rule.due(at: 10.6) == a, "the Space opens once the delay has passed")
    check(rule.due(at: 11.5) == nil && rule.progress(at: 11.5) == 1, "it opens once per hover")
    rule.enter(a, at: 12)
    check(rule.due(at: 13) == nil, "entering the same dot again does not restart a fired countdown")
    rule.exit(a); rule.enter(a, at: 14)
    check(rule.due(at: 14.7) == a, "leaving and coming back opens it again")
    rule.enter(b, at: 20); rule.enter(a, at: 20.4)
    check(rule.due(at: 20.7) == nil && rule.due(at: 21.0) == a, "moving to another dot starts the countdown over")
    rule.enter(b, at: 30); rule.exit(a)
    check(rule.hovered == b, "leaving a dot that is no longer hovered keeps the new one")
    rule.exit(b)
    check(rule.due(at: 40) == nil && rule.progress(at: 40) == 0, "leaving cancels the countdown")
}

private func spaceDragStateTests() {
    let source = UUID(), target = UUID(), page = UUID(), stay = UUID()
    let payload = ChromiumSpaceDragPayload(ids: [page], source: source, keepsSplit: false)
    var state = ChromiumSpaceDragState()
    check(!state.active && state.tick(now: 0, buttonDown: false, escape: false, shown: source) == .none, "no drag, nothing to end")
    state.begin(payload)
    check(!state.collapses(page, shown: source), "the dragged row stays in place over its own Space")
    state.overSpace = target
    check(state.collapses(page, shown: source) && !state.collapses(stay, shown: source), "over another Space's dot only the dragged row folds away")
    state.overSpace = nil
    check(!state.collapses(page, shown: source), "back over its own list the row springs back")
    check(state.isForeign(shown: target) && !state.isForeign(shown: source), "rows of another Space treat the drag as arriving")

    check(state.tick(now: 1, buttonDown: true, escape: false, shown: source) == .none, "a held drag goes on")
    check(state.tick(now: 2, buttonDown: false, escape: false, shown: source) == .none, "a release waits for the drop before counting as a cancel")
    check(state.tick(now: 2.1, buttonDown: true, escape: false, shown: source) == .none && state.releasedAt == nil, "a press again clears the release")
    _ = state.tick(now: 3, buttonDown: false, escape: false, shown: source)
    check(state.tick(now: 3 + ChromiumSpaceDragState.releaseGrace, buttonDown: false, escape: false, shown: source) == .cancelled(restore: nil),
          "released where nothing took it: cancelled, nothing to restore")

    state.begin(payload)
    state.springOpened(from: source); state.springOpened(from: target)
    check(state.switchedFrom == source && !state.collapses(page, shown: target), "the first Space shown is kept across springs; the target never folds the page")
    check(state.tick(now: 5, buttonDown: true, escape: true, shown: target) == .cancelled(restore: source), "Escape cancels and shows the original Space again")

    state.begin(payload)
    state.springOpened(from: source)
    state.markDropped()
    check(state.tick(now: 6, buttonDown: false, escape: false, shown: target) == .landed && state.collapses(page, shown: source) && !state.collapses(page, shown: target),
          "a drop lands: folded where it left until the layout replaces it, shown where it arrived")
    check(ChromiumSpaceDragState.landingHold > ChromiumSpaceDragState.releaseGrace, "landed rows are held longer than the release grace")
}

@MainActor
private func spaceDragOwnerTests(root: URL) {
    let owner = Bridge(root.appendingPathComponent("space-drag"))
    let window = UUID()
    let home = model(owner.request("openWindow", window)).selectedWorkspaceID
    let a = id(owner.request("createTab", window, ["url": "https://example.com/a"]))
    let b = id(owner.request("createTab", window, ["url": "https://example.com/b"]))
    let c = id(owner.request("createTab", window, ["url": "https://example.com/c"]))
    let other = id(owner.request("createWorkspace", window, ["name": "Other"]))
    let existing = id(owner.request("createTab", window, ["url": "https://example.com/existing"]))
    _ = owner.request("selectWorkspace", window, ["id": home.uuidString])
    func current() -> BrowserModel { model(owner.request("snapshot", window)) }
    let urls = [a.uuidString: "https://example.com/a", b.uuidString: "https://example.com/b", c.uuidString: "https://example.com/c"]

    let closing = (owner.request("pageInfo", window, ["id": c.uuidString])["page"] as? [String: Any])?["closeSuccessor"] as? String
    let notClosing = (owner.request("pageInfo", window, ["id": a.uuidString])["page"] as? [String: Any])?["closeSuccessor"]
    check(current().workspace(home)?.selectedID == c && closing == b.uuidString && notClosing == nil,
          "page info names the same-Space tab that takes the selection when the selected tab closes, and none for an unselected tab")
    let top = owner.request("moveTabs", window, ["ids": [a.uuidString], "target": other.uuidString, "name": "regular", "before": existing.uuidString, "urls": urls])
    check(ok(top) && current().workspace(other)?.tabs.map(\.id) == [a, existing], "a drop at the top of another Space's today list lands first there")
    let pinned = owner.request("moveTabs", window, ["ids": [b.uuidString], "target": other.uuidString, "name": "pinned", "urls": urls])
    check(ok(pinned) && current().pinnedWorkspace(of: b)?.id == other && current().savedPage(b)?.url == "https://example.com/b",
          "a drop on another Space's pinned area pins the tab there with its address")
    let before = current()
    check(code(owner.request("moveTabs", window, ["ids": [c.uuidString], "target": other.uuidString, "name": "sideways"])) == "request" && current() == before,
          "an unknown area is refused and changes nothing")
    check(code(owner.request("moveTabs", window, ["ids": [c.uuidString], "target": other.uuidString, "name": "regular", "before": c.uuidString])) == "drop" && current() == before,
          "a drop beside the moving page itself is refused")
    check(!ok(owner.request("moveTabs", window, ["ids": [c.uuidString], "target": other.uuidString, "name": "regular", "before": UUID().uuidString])) && current() == before,
          "an anchor that is not in the target area changes nothing")

    let folder = id(owner.request("createFolder", window, ["name": "Reading"]))
    check(ok(owner.request("pin", window, ["id": c.uuidString, "url": "https://example.com/c"])), "fixture: pin a page")
    check(ok(owner.request("place", window, ["id": c.uuidString, "name": "pinned", "folder": folder.uuidString])), "fixture: page in the folder")
    let movedFolder = owner.request("moveTabs", window, ["ids": [folder.uuidString], "target": other.uuidString])
    check(ok(movedFolder) && current().workspace(other)?.pinTree.node(folder) != nil && current().workspace(home)?.pinTree.node(folder) == nil,
          "a pinned folder dropped on another Space's dot moves there with its pages")

    // A whole split keeps being one split in the new Space; one member alone leaves it.
    let d = id(owner.request("createTab", window, ["url": "https://example.com/d"]))
    let e = id(owner.request("createTab", window, ["url": "https://example.com/e"]))
    _ = owner.request("selectTab", window, ["id": d.uuidString])
    let empty = owner.request("snapshot", window)["splits"]!
    let prepared = owner.request("prepareSplit", window, ["id": d.uuidString, "target": e.uuidString, "name": "right", "expectedSplits": empty])
    let placed = owner.request("placeSplit", window, ["id": d.uuidString, "target": e.uuidString, "name": "right", "expectedSplits": empty, "token": prepared["splitToken"] ?? ""])
    check(ok(placed), "fixture: a two-page split")
    func splits() -> SplitDocument? {
        guard let raw = owner.request("snapshot", window)["splits"], let data = try? JSONSerialization.data(withJSONObject: raw) else { return nil }
        return try? FlareJSON.decoder().decode(SplitDocument.self, from: data)
    }
    let movedSplit = owner.request("moveTabs", window, ["ids": [d.uuidString, e.uuidString], "target": other.uuidString, "urls": [:] as [String: String]])
    let group = splits()?.groups.first { $0.root.contains(d) }
    check(ok(movedSplit) && group?.workspaceID == other && Set(group?.tabIDs ?? []) == [d, e], "a whole split dropped on another Space stays one split there")
    let alone = owner.request("moveTabs", window, ["ids": [d.uuidString], "target": home.uuidString])
    check(ok(alone) && splits()?.groups.contains { $0.root.contains(e) } == false && current().workspace(home)?.selectableIDs.contains(d) == true,
          "one member moved out alone ends a two-page split")
}
