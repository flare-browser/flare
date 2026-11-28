// Core behaviour added with the Library increment: the pinned folder tree, placement and ordering, the archive and
// auto-archive rules, v2 -> v3 migration, history/downloads logs, action availability and command-bar ranking.
// Pure value logic: no windows, no WebKit.
import Foundation

private let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)
private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

private func page(_ url: String, _ title: String = "P") -> SavedPage { SavedPage(id: UUID(), url: url, title: title, customTitle: nil) }
private func record(_ url: String?, _ title: String = "T", active: Date = t0) -> TabRecord { TabRecord(id: UUID(), url: url, title: title, lastActiveAt: active) }

/// A workspace with ordinary tabs and a favorite/pinned page already placed through the real operations.
private struct Fixture {
    var model = BrowserModel.fresh()
    var home: UUID { model.workspaces[0].id }
    @discardableResult
    mutating func tab(_ url: String, select: Bool = false, active: Date = t0) -> UUID {
        let r = record(url, "Title \(url)", active: active)
        try! model.addTab(r, select: select)
        return r.id
    }
    @discardableResult
    mutating func pinned(_ url: String, folder: UUID? = nil) -> UUID {
        let id = tab(url)
        try! model.pin(id, url: url)
        if let folder { try! model.place(id, to: .pinned(workspace: home, folder: folder, before: nil)) }
        return id
    }
}

func runModelTests(root: URL) {
    legacyRemovedFeatureTests()
    stableUUIDMapTests()
    treeTests()
    placementTests()
    dropAndNudgeTests()
    closeSuccessorTests()
    archiveTests()
    activityTests()
    persistenceV3Tests(root: root)
    migrationV2Tests(root: root)
    logTests(root: root)
    actionAndPaletteTests()
}

// MARK: Folder tree

private func treeTests() {
    var f = Fixture()
    let ws = f.home
    let a = f.pinned("https://a.test/"), b = f.pinned("https://b.test/"), c = f.pinned("https://c.test/")
    let work = try! f.model.createFolder(name: "  Work\u{0007} ", in: ws)
    check(f.model.folder(work)?.name == "Work" && f.model.workspace(ws)?.pinTree.map(\.id) == [a, b, c, work], "folder created at the end with a cleaned name")
    do { _ = try f.model.createFolder(name: "  ", in: ws); check(false, "blank folder name") } catch { check(error as? ModelError == .invalidName, "blank folder name refused") }

    // Move pages into the folder (end, then before an anchor); each page has exactly one parent.
    try! f.model.place(a, to: .pinned(workspace: ws, folder: work, before: nil))
    try! f.model.place(c, to: .pinned(workspace: ws, folder: work, before: a))
    check(f.model.folder(work)?.children.map(\.id) == [c, a], "pages move into a folder and honour the anchor")
    check(f.model.workspace(ws)?.pinTree.map(\.id) == [b, work], "moved pages leave the top level")
    check(f.model.workspace(ws)?.pinnedPages.map(\.id) == [b, c, a], "pinnedPages flattens in display order")
    check(f.model.location(of: a) == .pinned(workspace: ws) && f.model.location(of: work) == nil, "folders are not tabs; pages inside keep the pinned location")
    check(f.model.workspace(ws)?.entryIDs == [b, c, a], "entryIDs lists pages once, folders excluded")
    check(Set(f.model.allTabIDs).count == f.model.allTabIDs.count, "every ID has one home")

    // Nesting, depth and cycles.
    let inner = try! f.model.createFolder(name: "Inner", in: ws, parent: work)
    let deeper = try! f.model.createFolder(name: "Deeper", in: ws, parent: inner)
    let before = f.model
    for target in [work, inner, deeper] {
        do { try f.model.place(work, to: .pinned(workspace: ws, folder: target, before: nil)); check(false, "cycle into \(target)") }
        catch { check(error as? ModelError == .cycle, "a folder can't move into itself or its descendants") }
    }
    check(f.model == before, "a refused move changes nothing")
    do { try f.model.place(work, to: .pinned(workspace: ws, folder: inner, before: c)); check(false, "anchor from another folder") }
    catch { check(error as? ModelError == .wrongLocation, "an anchor that isn't a sibling in the destination is refused") }
    check(f.model == before, "a refused anchor changes nothing")
    var chain = f
    var parent = deeper
    for i in 0..<(BrowserModel.maxFolderDepth - 3) { parent = try! chain.model.createFolder(name: "L\(i)", in: ws, parent: parent) }
    do { _ = try chain.model.createFolder(name: "too deep", in: ws, parent: parent); check(false, "depth limit") }
    catch { if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "depth error type") } }
    check(chain.model.workspace(ws)?.pinTree.folderDepth(parent) == BrowserModel.maxFolderDepth, "depth counts from 1 at the top level")
    do { try chain.model.place(b, to: .pinned(workspace: ws, folder: UUID(), before: nil)); check(false, "unknown folder") }
    catch { check(error as? ModelError == .unknownFolder, "unknown destination folder refused") }

    // Move a populated folder inside another one: the subtree travels intact.
    let sibling = try! f.model.createFolder(name: "Other", in: ws)
    try! f.model.place(work, to: .pinned(workspace: ws, folder: sibling, before: nil))
    check(f.model.workspace(ws)?.pinTree.map(\.id) == [b, sibling] && f.model.folder(sibling)?.children.map(\.id) == [work], "folder moves into another folder")
    check(f.model.folder(inner)?.children.map(\.id) == [deeper] && f.model.folder(work)?.children.map(\.id) == [c, a, inner], "its subtree is unchanged")
    check(f.model.workspace(ws)?.pinTree.ancestorFolderIDs(of: deeper) == [sibling, work, inner], "ancestors are outermost first")

    // Collapse and expand, with selection reveal.
    try! f.model.setFolderCollapsed(sibling, true)
    check(f.model.workspace(ws)?.pinTree.rows().map(\.id) == [b, sibling], "a collapsed folder hides its descendants")
    try! f.model.setFolderCollapsed(sibling, false)
    check(f.model.workspace(ws)?.pinTree.rows().map(\.id) == [b, sibling, work, c, a, inner, deeper], "an expanded folder lists them with depth")
    check(f.model.workspace(ws)?.pinTree.rows().map(\.depth) == [0, 0, 1, 2, 2, 2, 3], "row depth follows nesting")
    try! f.model.setFolderCollapsed(sibling, true); try! f.model.setFolderCollapsed(work, true)
    check(f.model.expandFolders(above: a) && f.model.folder(sibling)?.collapsed == false && f.model.folder(work)?.collapsed == false, "revealing a page opens every folder above it")
    check(!f.model.expandFolders(above: a), "nothing left to open")

    // Deleting: keep pages (hoisted in place) or archive them.
    var keep = f.model
    try! keep.deleteFolder(work, closingPages: false)
    check(keep.folder(sibling)?.children.map(\.id) == [c, a, inner], "deleting a folder hoists its contents into the parent, in its position")
    check(keep.archive.isEmpty && keep.workspace(ws)?.pinnedPages.map(\.id) == [b, c, a], "no page is lost or archived by a keep-pages delete")
    var close = f.model
    let gone = Set(try! close.deleteFolder(work, closingPages: true, now: at(5)))
    check(gone == [c, a] && Set(close.archive.map(\.id)) == [c, a], "closing a folder archives every page it held")
    check(close.archive.allSatisfy { $0.workspaceID == ws && $0.reason == .closed && $0.archivedAt == at(5) }, "archived pages remember their workspace, reason and time")
    check(close.folder(inner) == nil && close.folder(work) == nil && close.folder(sibling)?.children.isEmpty == true, "the folder and its subfolders are gone")
    check(Set(close.allTabIDs).count == close.allTabIDs.count, "archive and live IDs stay disjoint")
    do { try close.deleteFolder(work, closingPages: false); check(false, "double delete") } catch { check(error as? ModelError == .unknownFolder, "deleting an unknown folder refused") }

    // A moved folder crosses workspaces with its pages and keeps their identity.
    var cross = f.model
    let other = try! cross.addWorkspace(name: "Other", icon: nil, color: .teal)
    try! cross.place(sibling, to: .pinned(workspace: other, folder: nil, before: nil))
    check(cross.workspace(ws)?.pinTree.map(\.id) == [b] && cross.workspace(other)?.pinTree.map(\.id) == [sibling], "a folder moves between workspaces")
    check(cross.location(of: a) == .pinned(workspace: other), "its pages follow it")

    // Persisted hierarchy survives a round trip exactly (collapsed flags, order, nesting).
    f.model.workspaces[0].selectedID = a
    let data = try! FlareJSON.encoder().encode(f.model.sanitized())
    let back = try! FlareJSON.decoder().decode(BrowserModel.self, from: data)
    check(back == f.model.sanitized() && back.folder(sibling)?.collapsed == false, "folder hierarchy round-trips through JSON")
    let unknown = #"{"type":"mystery","page":null}"#
    check((try? JSONDecoder().decode(PinNode.self, from: Data(unknown.utf8))) == nil, "an unknown pinned item type is a decode error, not a silent drop")

    // Page-count limit still counts pages inside folders.
    var full = Fixture()
    let folder = try! full.model.createFolder(name: "F", in: full.home)
    for i in 0..<BrowserModel.maxPinnedPerWorkspace { full.pinned("https://p\(i).test/", folder: folder) }
    let extra = full.tab("https://extra.test/")
    do { try full.model.pin(extra, url: "https://extra.test/"); check(false, "pin cap") } catch { if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "pin cap type") } }
    check(full.model.location(of: extra) == .regular(workspace: full.home), "a refused pin leaves the tab where it was")
}

// MARK: Placement

private func placementTests() {
    var f = Fixture()
    let ws = f.home
    let t1 = f.tab("https://one.test/", select: true), t2 = f.tab("https://two.test/"), t3 = f.tab("https://three.test/")

    // Reordering ordinary tabs by anchor.
    try! f.model.place(t3, to: .regular(workspace: ws, before: t1))
    check(f.model.workspace(ws)?.tabs.map(\.id) == [t3, t1, t2], "reorder before an anchor")
    try! f.model.place(t3, to: .regular(workspace: ws, before: nil))
    check(f.model.workspace(ws)?.tabs.map(\.id) == [t1, t2, t3], "reorder to the end")
    let same = f.model
    try! f.model.place(t2, to: .regular(workspace: ws, before: t2))
    check(f.model == same, "dropping an item on itself is a no-op")
    check(f.model.selectedID == t1, "reordering keeps the selection")

    // Pin into position, then unpin lands at the requested spot; identity and title survive.
    let p1 = f.pinned("https://pin1.test/"), p2 = f.pinned("https://pin2.test/")
    try! f.model.place(p2, to: .pinned(workspace: ws, folder: nil, before: p1))
    check(f.model.workspace(ws)?.pinnedPages.map(\.id) == [p2, p1], "reorder pinned pages")
    try! f.model.rename(p1, to: "Mine")
    try! f.model.place(p1, to: .favorites(workspace: ws, before: nil))
    check(f.model.favorites.map(\.id) == [p1] && f.model.favorites[0].customTitle == "Mine", "pinned → favorite keeps identity and custom name")
    try! f.model.place(p2, to: .favorites(workspace: ws, before: p1))
    check(f.model.favorites.map(\.id) == [p2, p1], "favorites reorder by anchor")
    try! f.model.place(p1, to: .pinned(workspace: ws, folder: nil, before: nil), liveURL: "https://elsewhere.test/")
    check(f.model.workspace(ws)?.pinnedPages.first?.url == "https://pin1.test/" && f.model.favorites.map(\.id) == [p2], "favorite → pinned (drag) keeps the saved address, not the live one")
    try! f.model.place(p1, to: .regular(workspace: ws, before: t1), liveURL: "https://live.test/x?y=1")
    check(f.model.workspace(ws)?.tabs.first?.id == p1 && f.model.workspace(ws)?.tabs.first?.url == "https://live.test/x?y=1", "pinned → ordinary takes the live address and the chosen position")

    // A renamed ordinary tab keeps its name when pinned and when unpinned again.
    let named = f.tab("https://named.test/")
    try! f.model.rename(named, to: "Budget")
    try! f.model.pin(named)
    check(f.model.workspace(ws)?.pinnedPages.first(where: { $0.id == named })?.customTitle == "Budget", "pinning a renamed tab keeps its name")
    try! f.model.unpin(named, url: nil)
    check(f.model.workspace(ws)?.tabs.first(where: { $0.id == named })?.customTitle == "Budget", "unpinning keeps the name")
    try! f.model.favorite(named, url: "https://named.test/")
    check(f.model.favorites.first(where: { $0.id == named })?.customTitle == "Budget", "a renamed tab made a favorite keeps its name")
    try! f.model.unfavorite(named, url: nil)
    check(f.model.workspace(ws)?.tabs.first(where: { $0.id == named })?.customTitle == "Budget", "and back to an ordinary tab")
    _ = f.model.removeTab(named)

    // Conversions need a usable URL; a failed one changes nothing.
    let blank = record(nil)
    try! f.model.addTab(blank, select: false)
    let snapshot = f.model
    do { try f.model.place(blank.id, to: .favorites(workspace: ws, before: nil)); check(false, "blank favorite") } catch { check(error as? ModelError == .unusableURL, "blank tabs can't become favorites") }
    do { try f.model.place(blank.id, to: .pinned(workspace: ws, folder: nil, before: nil), liveURL: "javascript:1") ; check(false, "bad live url") } catch { check(error as? ModelError == .unusableURL, "unsafe live address refused") }
    do { try f.model.place(UUID(), to: .favorites(workspace: ws, before: nil)); check(false, "unknown id") } catch { check(error as? ModelError == .unknownTab, "unknown item refused") }
    do { try f.model.place(t1, to: .regular(workspace: UUID(), before: nil)); check(false, "unknown ws") } catch { check(error as? ModelError == .unknownWorkspace, "unknown workspace refused") }
    check(f.model == snapshot, "every refusal leaves the model untouched")

    // Selection follows the item or falls to a neighbour.
    var s = Fixture()
    let a = s.tab("https://a.test/", select: false), b = s.tab("https://b.test/"), c = s.tab("https://c.test/", select: true)
    let w2 = try! s.model.addWorkspace(name: "Two", icon: nil, color: .green)
    try! s.model.place(c, to: .regular(workspace: w2, before: nil))
    check(s.model.selectedID == b && s.model.workspace(w2)?.tabs.map(\.id) == [c], "moving the selected tab away selects its neighbour")
    try! s.model.place(b, to: .favorites(workspace: s.home, before: nil))
    check(s.model.selectedID == b, "a selected tab stays selected when it becomes a favorite")
    try! s.model.selectWorkspace(w2)
    check(!s.model.select(b), "another workspace's favorite can't be selected from here")
    check(s.model.workspace(w2)?.selectedID != b && s.model.workspace(w2)?.selectedID != nil, "the other workspace never points at it")
    try! s.model.place(b, to: .favorites(workspace: w2, before: nil))
    check(s.model.select(b) && s.model.workspace(s.home)?.selectedID != b, "a favorite moved to another workspace is selectable there and dropped here")
    _ = a

    // Limits: the destination must have room, counting the item itself only when it is already there.
    var cap = Fixture()
    let other = try! cap.model.addWorkspace(name: "Full", icon: nil, color: .red)
    var fullTabs: [UUID] = []
    try! cap.model.selectWorkspace(other)
    for i in 0..<BrowserModel.maxTabsPerWorkspace { fullTabs.append(cap.tab("https://f\(i).test/")) }
    try! cap.model.selectWorkspace(cap.home)
    let mover = cap.tab("https://mover.test/")
    do { try cap.model.place(mover, to: .regular(workspace: other, before: nil)); check(false, "tab cap") } catch { if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "cap type") } }
    check(cap.model.location(of: mover) == .regular(workspace: cap.home), "a refused move leaves the tab in place")
    try! cap.model.place(fullTabs[0], to: .regular(workspace: other, before: fullTabs[5]))
    check(cap.model.workspace(other)?.tabs.count == BrowserModel.maxTabsPerWorkspace, "reordering inside a full workspace is allowed")

    // Wrappers delegate to place and keep their documented behaviour.
    var w = Fixture()
    let x = w.tab("https://x.test/", select: true), y = w.tab("https://y.test/")
    try! w.model.pin(y, url: "https://y.test/")
    try! w.model.unpin(y, url: nil)
    check(w.model.workspace(w.home)?.tabs.map(\.id) == [y, x], "unpin returns to the top of the tabs")
    try! w.model.favorite(x, url: "https://x.test/")
    try! w.model.unfavorite(x, url: nil)
    check(w.model.workspace(w.home)?.tabs.map(\.id) == [y, x], "unfavorite appends to the current workspace")
}

// MARK: Drops and move up/down

private func dropAndNudgeTests() {
    var f = Fixture()
    let ws = f.home
    let folder = try! f.model.createFolder(name: "F", in: ws)
    let p1 = f.pinned("https://p1.test/"), p2 = f.pinned("https://p2.test/"), p3 = f.pinned("https://p3.test/", folder: folder)
    let t1 = f.tab("https://t1.test/"), t2 = f.tab("https://t2.test/")
    try! f.model.place(p1, to: .favorites(workspace: ws, before: nil))
    check(f.model.workspace(ws)?.pinTree.map(\.id) == [folder, p2], "setup: top level is [folder, p2]")

    check(f.model.destination(relativeTo: t2, .before) == .regular(workspace: ws, before: t2), "drop above an ordinary tab")
    check(f.model.destination(relativeTo: t1, .after) == .regular(workspace: ws, before: t2), "drop below a tab anchors on the next sibling")
    check(f.model.destination(relativeTo: t2, .after) == .regular(workspace: ws, before: nil), "drop below the last tab appends")
    check(f.model.destination(relativeTo: folder, .into) == .pinned(workspace: ws, folder: folder, before: nil), "drop onto a folder goes inside it")
    check(f.model.destination(relativeTo: p2, .into) == .pinned(workspace: ws, folder: nil, before: p2), "drop 'into' a page behaves like before")
    check(f.model.destination(relativeTo: p3, .before) == .pinned(workspace: ws, folder: folder, before: p3), "a page inside a folder drops into that folder")
    check(f.model.destination(relativeTo: p1, .after) == .favorites(workspace: ws, before: nil), "drop after the last favorite appends")
    check(f.model.destination(relativeTo: UUID(), .before) == nil, "unknown target has no destination")
    try! f.model.place(t1, to: f.model.destination(relativeTo: folder, .into)!)
    check(f.model.folder(folder)?.children.map(\.id) == [p3, t1] && f.model.location(of: t1) == .pinned(workspace: ws), "dropping a tab onto a folder pins it inside")

    // Move up/down walks siblings in every container, and stops at the ends.
    check(f.model.canNudge(t2, by: -1) == false && f.model.canNudge(t2, by: 1) == false, "a lone tab can't move")
    var m = f.model
    check(!(try! m.nudge(t2, by: 1)) && m == f.model, "nudging past the end does nothing")
    var order = Fixture()
    let a = order.tab("https://a.test/"), b = order.tab("https://b.test/"), c = order.tab("https://c.test/")
    check(try! order.model.nudge(a, by: 1) && order.model.workspaces[0].tabs.map(\.id) == [b, a, c], "move down one")
    check(try! order.model.nudge(c, by: -1) && order.model.workspaces[0].tabs.map(\.id) == [b, c, a], "move up one")
    check(try! order.model.nudge(b, by: 1) && order.model.workspaces[0].tabs.map(\.id) == [c, b, a], "move down past a neighbour")
    check(!(try! order.model.nudge(c, by: -1)), "no move above the first")
    let pf = try! order.model.createFolder(name: "F", in: order.home), pg = order.pinned("https://pg.test/")
    check(order.model.workspaces[0].pinTree.map(\.id) == [pf, pg], "folder and page share one ordered list")
    check(try! order.model.nudge(pg, by: -1) && order.model.workspaces[0].pinTree.map(\.id) == [pg, pf], "pages and folders reorder among each other")
    check(try! order.model.nudge(pf, by: 1) == false, "a folder at the end can't move down")

    // Workspaces reorder; the current one stays current.
    var wm = BrowserModel.fresh()
    let w1 = wm.workspaces[0].id
    let w2 = try! wm.addWorkspace(name: "B", icon: nil, color: .red), w3 = try! wm.addWorkspace(name: "C", icon: nil, color: .blue)
    try! wm.selectWorkspace(w2)
    check(try! wm.nudgeWorkspace(w2, by: -1) && wm.workspaces.map(\.id) == [w2, w1, w3] && wm.selectedWorkspaceID == w2, "move a workspace earlier")
    try! wm.moveWorkspace(w2, before: nil)
    check(wm.workspaces.map(\.id) == [w1, w3, w2], "move a workspace to the end")
    try! wm.moveWorkspace(w3, before: w1)
    check(wm.workspaces.map(\.id) == [w3, w1, w2] && wm.selectedWorkspaceID == w2, "move a workspace before another")
    check(!(try! wm.nudgeWorkspace(w3, by: -1)), "first workspace can't move earlier")
    do { try wm.moveWorkspace(w1, before: UUID()); check(false, "unknown anchor") } catch { check(error as? ModelError == .unknownWorkspace, "unknown anchor refused") }
    check(DragPayload(DragPayload.item(a).string) == .item(a) && DragPayload(DragPayload.workspace(w1).string) == .workspace(w1) && DragPayload("nope") == nil && DragPayload("flare-item:xyz") == nil, "drag payloads round-trip and reject junk")
}

// MARK: Archive

private func archiveTests() {
    var f = Fixture()
    let ws = f.home
    let a = f.tab("https://a.test/path?q=1", select: true, active: at(0))
    let b = f.tab("https://b.test/", active: at(10))
    let blank = record(nil)
    try! f.model.addTab(blank, select: false)
    let pin = f.pinned("https://pin.test/")

    let entry = try! f.model.archive(b, reason: .closed, now: at(100), url: "https://user:pw@b.test/live?x=1#f", title: "Live\u{0007} Title")
    check(entry.id == b && entry.url == "https://b.test/live?x=1#f" && entry.title == "Live Title", "archive stores the live address (credentials stripped) and a cleaned title")
    check(entry.workspaceID == ws && entry.workspaceName == "Home" && entry.archivedAt == at(100) && entry.lastActiveAt == at(10), "archive keeps the source workspace, time and last activity")
    check(f.model.location(of: b) == .archived && f.model.workspace(ws)?.tabs.contains { $0.id == b } == false, "an archived tab leaves its workspace")
    check(f.model.selectedID == a, "archiving another tab keeps the selection")
    for (id, why) in [(blank.id, "blank"), (pin, "pinned"), (UUID(), "unknown")] {
        do { try f.model.archive(id, reason: .closed); check(false, "archive \(why)") } catch { check(error is ModelError, "\(why) tabs can't be archived") }
    }
    let selectedArchive = try! f.model.archive(a, reason: .closed, now: at(200))
    check(selectedArchive.url == "https://a.test/path?q=1" && f.model.selectedID != a, "archiving the selected tab moves the selection off it")

    // Restore: original workspace, fallback, explicit target, identity.
    let w2 = try! f.model.addWorkspace(name: "Second", icon: nil, color: .teal)
    var r = f.model
    let outcome = try! r.restore(b, into: nil, fallback: w2, now: at(300))
    check(outcome == RestoreOutcome(workspaceID: ws, usedFallback: false) && r.workspace(ws)?.tabs.last?.id == b, "restore returns the tab to its original workspace with the same identity")
    check(r.workspace(ws)?.selectedID == b && r.workspace(ws)?.tabs.last?.lastActiveAt == at(300) && r.archived(b) == nil, "restored tab is selected, active now, and no longer archived")
    var moved = f.model
    check(try! moved.restore(a, into: w2, now: at(300)).workspaceID == w2 && moved.workspace(w2)?.tabs.map(\.id) == [a], "restore into a chosen workspace")
    var deleted = f.model
    try! deleted.deleteWorkspace(ws, .moveTabs(to: w2))
    let fb = try! deleted.restore(b, into: nil, fallback: w2, now: at(300))
    check(fb == RestoreOutcome(workspaceID: w2, usedFallback: true), "restore falls back (and says so) when the original workspace is gone")
    do { _ = try deleted.restore(a, into: UUID()); check(false, "bad explicit target") } catch { check(error as? ModelError == .unknownWorkspace, "an explicit missing workspace is refused") }
    check(deleted.archived(a) != nil, "a refused restore leaves the entry archived")
    do { _ = try r.restore(UUID()); check(false, "unknown") } catch { check(error as? ModelError == .unknownArchive, "unknown archive entry refused") }

    // Reopen order: user-closed only, newest first.
    var o = Fixture()
    let x = o.tab("https://x.test/"), y = o.tab("https://y.test/"), z = o.tab("https://z.test/"), q = o.tab("https://q.test/", select: true)
    try! o.model.archive(x, reason: .closed, now: at(1))
    try! o.model.archive(y, reason: .inactive, now: at(2))
    try! o.model.archive(z, reason: .closed, now: at(3))
    check(o.model.reopenable?.id == z, "reopen takes the most recent closed tab")
    try! o.model.restore(z)
    check(o.model.reopenable?.id == x, "…then the next closed one, skipping tabs Flare archived itself")
    try! o.model.restore(x)
    check(o.model.reopenable == nil && o.model.archived(y)?.reason == .inactive, "inactive archives are never reopened by ⇧⌘T")
    _ = q

    // Workspace deletion archives instead of forgetting.
    var d = Fixture()
    let doomedWS = try! d.model.addWorkspace(name: "Doomed", icon: "🔥", color: .red)
    try! d.model.selectWorkspace(doomedWS)
    let k1 = d.tab("https://k1.test/", active: at(7)), kBlank = record(nil)
    try! d.model.addTab(kBlank, select: false)
    let kPin = d.tab("https://kpin.test/")
    try! d.model.pin(kPin, url: "https://kpin.test/")
    try! d.model.rename(kPin, to: "Named pin")
    let removed = Set(try! d.model.deleteWorkspace(doomedWS, .closeTabs, now: at(50)))
    check(removed == [k1, kBlank.id, kPin], "closing a workspace reports every tab that left")
    check(Set(d.model.archive.map(\.id)) == [k1, kPin], "pages are archived, blank tabs discarded")
    check(d.model.archived(kPin)?.title == "Named pin" && d.model.archived(k1)?.workspaceName == "Doomed" && d.model.archived(k1)?.reason == .spaceDeleted, "archived entries keep the pin's name, source workspace name and reason")
    check(d.model.reopenable != nil, "tabs from a deleted workspace can be reopened")

    // Launch policy "don't reopen tabs" archives instead of dropping.
    var launch = Fixture()
    let l1 = launch.tab("https://l1.test/", active: at(3)), lBlank = record(nil)
    try! launch.model.addTab(lBlank, select: false)
    let lPin = launch.pinned("https://lpin.test/")
    launch.model.archiveRegularTabsAtLaunch(now: at(900))
    check(launch.model.workspaces[0].tabs.isEmpty && launch.model.workspaces[0].pinnedPages.map(\.id) == [lPin], "ordinary tabs leave, pins stay")
    check(launch.model.archive.map(\.id) == [l1] && launch.model.archive[0].reason == .notReopened && launch.model.archive[0].lastActiveAt == at(3), "they are archived with their last-active time, blank tabs dropped")
    check(launch.model.reopenable == nil, "tabs not reopened at launch are not offered to ⇧⌘T")

    // Rolling cap, newest kept.
    var capModel = BrowserModel.fresh()
    for i in 0..<(BrowserModel.maxArchived + 3) {
        capModel.archive.append(ArchivedTab(id: UUID(), url: "https://c\(i).test/", title: "\(i)", archivedAt: at(Double(i)), lastActiveAt: at(0), workspaceID: capModel.workspaces[0].id, workspaceName: "Home", reason: .closed))
    }
    check(capModel.trimArchive() == 3 && capModel.archive.count == BrowserModel.maxArchived && capModel.archive.first?.title == "3", "past the cap the oldest entries go, and the count is reported")
    check(capModel.removeArchived(Set(capModel.archive.prefix(2).map(\.id))) == 2 && capModel.archive.count == BrowserModel.maxArchived - 2, "archived entries can be deleted")
}

// MARK: Inactivity

private func activityTests() {
    var f = Fixture()
    let ws = f.home
    let viewing = f.tab("https://viewing.test/", select: true, active: at(0))
    let old = f.tab("https://old.test/", active: at(0))
    let recent = f.tab("https://recent.test/", active: at(990_000))
    let blank = record(nil, active: at(0))
    try! f.model.addTab(blank, select: false)
    let pinned = f.pinned("https://pinned.test/"), fav = f.pinned("https://fav.test/")
    try! f.model.favorite(fav, url: "https://fav.test/")
    let w2 = try! f.model.addWorkspace(name: "Other", icon: nil, color: .teal)
    try! f.model.selectWorkspace(w2, now: at(0))
    let hidden = f.tab("https://hidden.test/", select: true, active: at(0))
    try! f.model.selectWorkspace(ws, now: at(0))

    let now = at(1_000_000)
    check(Set(f.model.inactiveTabs(now: now, interval: .days7)) == [old, hidden], "tabs unused past the interval are candidates")
    let days = Set(f.model.inactiveTabs(now: now, interval: .hours24))
    check(days.contains(old) && days.contains(hidden), "a hidden workspace's tabs are archived too")
    check(!days.contains(viewing), "the tab being viewed is never a candidate")
    check(!days.contains(recent), "a recently used tab is kept")
    check(!days.contains(blank.id) && !days.contains(pinned) && !days.contains(fav), "blank tabs, pins and favorites are never candidates")
    check(f.model.inactiveTabs(now: now, interval: .off).isEmpty, "off disables it")
    check(f.model.inactiveTabs(now: now, interval: .hours24, excluding: [old]).contains(old) == false, "busy tabs can be excluded by the caller")
    check(f.model.inactiveTabs(now: at(43_199), interval: .hours12).isEmpty && f.model.inactiveTabs(now: at(43_200), interval: .hours12).contains(old), "the threshold is exact (12 hours)")
    check([AutoArchiveInterval.hours12, .hours24, .days7, .days30].compactMap(\.seconds) == [43_200, 86_400, 604_800, 2_592_000], "interval lengths")

    // Selecting and leaving record real activity.
    var m = BrowserModel.fresh()
    let a = record("https://a.test/", active: at(0)), b = record("https://b.test/", active: at(0))
    try! m.addTab(a, select: true); try! m.addTab(b, select: false)
    check(m.select(b.id, now: at(500)), "select")
    check(m.workspaces[0].tabs.first { $0.id == a.id }?.lastActiveAt == at(500), "leaving a tab counts as activity")
    check(m.workspaces[0].tabs.first { $0.id == b.id }?.lastActiveAt == at(500), "selecting a tab counts as activity")
    let w = try! m.addWorkspace(name: "W", icon: nil, color: .blue)
    try! m.selectWorkspace(w, now: at(900))
    check(m.workspaces[0].tabs.first { $0.id == b.id }?.lastActiveAt == at(900), "switching workspaces stamps the tab left behind")
    m.touch(b.id, at(10))
    check(m.workspaces[0].tabs.first { $0.id == b.id }?.lastActiveAt == at(900), "activity never moves backwards")
}

// MARK: v3 persistence

private func persistenceV3Tests(root: URL) {
    let dir = freshDirectory(root, "session-v3")
    let store = SessionStore(directory: dir)
    var f = Fixture()
    let ws = f.home
    let folder = try! f.model.createFolder(name: "Docs", in: ws)
    let inner = try! f.model.createFolder(name: "Sub", in: ws, parent: folder)
    let p = f.pinned("https://p.test/", folder: inner)
    let t = f.tab("https://t.test/", select: true, active: at(42))
    let gone = f.tab("https://gone.test/")
    try! f.model.archive(gone, reason: .inactive, now: at(77))
    try! f.model.setFolderCollapsed(inner, true)
    _ = try? store.save(f.model)
    if case .restored(let loaded) = SessionStore(directory: dir).load() {
        check(loaded == f.model.sanitized(), "tree, collapsed state, archive and timestamps round-trip exactly")
        check(loaded.folder(inner)?.collapsed == true && loaded.archived(gone)?.archivedAt == at(77) && loaded.workspaces[0].tabs.first { $0.id == t }?.lastActiveAt == at(42), "collapsed flag, archive time and last-active time persist")
        check(loaded.location(of: p) == .pinned(workspace: ws), "pinned page inside nested folders persists")
    } else { check(false, "v3 should load as restored") }

    // Identity: ids collide across folders, tabs and the archive; nothing is dropped.
    let shared = UUID()
    let colliding = BrowserModel(selectedWorkspaceID: UUID(), workspaces: [
        Workspace(id: UUID(), name: "W", icon: nil, color: .blue, selectedID: nil,
                  pinTree: [.folder(PinFolder(id: shared, name: " ", collapsed: false, children: [.page(SavedPage(id: shared, url: "https://p.test/", title: "", customTitle: nil))]))],
                  tabs: [TabRecord(id: shared, url: "https://t.test/", title: "T", lastActiveAt: at(1))])
    ], favorites: [], archive: [
        ArchivedTab(id: shared, url: "https://a.test/", title: "A", archivedAt: at(1), lastActiveAt: at(1), workspaceID: UUID(), workspaceName: "  ", reason: .closed),
        ArchivedTab(id: UUID(), url: "javascript:1", title: "bad", archivedAt: at(1), lastActiveAt: at(1), workspaceID: UUID(), workspaceName: "X", reason: .closed),
    ])
    let clean = colliding.sanitized()
    check(Set(clean.allTabIDs).count == clean.allTabIDs.count && clean.allTabIDs.count == 3, "colliding IDs across pages, tabs and the archive are made unique without losing entries")
    check(clean.workspaces[0].pinTree.node(shared) != nil, "the first holder keeps its identity (the folder)")
    check(clean.workspaces[0].pinTree.folderInfos.first?.name == "Folder" && clean.archive.count == 1 && clean.archive[0].workspaceName == "Workspace", "blank names are replaced; an archive entry with a bad address is dropped")
    // Reusing an already-checked Archive (a tab switch or title change leaves it alone) gives the same model as a full check,
    // including when a tab later takes an archived entry's identity.
    var switched = clean
    switched.workspaces[0].tabs[0].title = "Renamed\u{0007}"
    check(switched.sanitized(cleanArchive: clean.archive) == switched.sanitized(), "a reused clean Archive gives the same result as a full check")
    var stolen = clean
    stolen.workspaces[0].tabs[0].id = clean.archive[0].id
    let reused = stolen.sanitized(cleanArchive: clean.archive)
    let full = stolen.sanitized()
    check(Set(reused.allTabIDs).count == reused.allTabIDs.count && reused.archive[0].id != stolen.archive[0].id
          && reused.workspaces == full.workspaces && reused.archive.map(\.url) == full.archive.map(\.url),
          "a reused Archive still gives a colliding entry a new identity (a fresh one, as a full check does)")
    var edited = clean
    edited.archive[0].url = "javascript:2"
    check(edited.sanitized(cleanArchive: clean.archive).archive.isEmpty, "a changed Archive is checked in full again")
    // Spaces a change left alone are reused the same way: the same model as a full check, and a Space whose identity a
    // changed Space took is checked in full again.
    let wa = UUID(), wb = UUID(), tA = UUID(), tB = UUID()
    let spaces = BrowserModel(selectedWorkspaceID: wa, workspaces: [
        Workspace(id: wa, name: "A", icon: nil, color: .blue, selectedID: tA,
                  pinTree: [.folder(PinFolder(id: UUID(), name: "F", collapsed: false, children: [.page(SavedPage(id: UUID(), url: "https://p.test/", title: "P", customTitle: nil))]))],
                  tabs: [TabRecord(id: tA, url: "https://a.test/", title: "A", lastActiveAt: at(1))]),
        Workspace(id: wb, name: "B", icon: nil, color: .teal, selectedID: tB, pinTree: [],
                  tabs: [TabRecord(id: tB, url: "https://b.test/", title: "B", lastActiveAt: at(2))]),
    ], favorites: [], archive: []).sanitized()
    check(spaces.sanitized() == spaces, "checking a checked model changes nothing")
    var retitled = spaces
    retitled.workspaces[0].tabs[0].title = "New\u{0007}"
    check(retitled.sanitized(cleanArchive: spaces.archive, cleanWorkspaces: spaces.workspaces) == retitled.sanitized(), "reused unchanged Spaces give the same result as a full check")
    var taken = spaces
    taken.workspaces[0].tabs[0].id = tB
    let reusedSpaces = taken.sanitized(cleanArchive: spaces.archive, cleanWorkspaces: spaces.workspaces)
    check(Set(reusedSpaces.allTabIDs).count == reusedSpaces.allTabIDs.count && reusedSpaces.workspaces[0].tabs[0].id == tB
          && reusedSpaces.workspaces[1].tabs[0].id != tB && reusedSpaces.workspaces[1].tabs.map(\.url) == taken.sanitized().workspaces[1].tabs.map(\.url),
          "an unchanged Space whose identity was taken gets a fresh one, as a full check does")

    // A v3 file with a bad pinned item is unreadable, not half-loaded; the file is preserved on the next save.
    let bad = freshDirectory(root, "session-v3-bad")
    let broken = #"{"version":3,"selectedWorkspaceID":"00000000-0000-0000-0000-000000000001","favorites":[],"archive":[],"workspaces":[{"id":"00000000-0000-0000-0000-000000000001","name":"W","color":"blue","tabs":[],"pinned":[{"type":"mystery"}]}]}"#
    let s = SessionStore(directory: bad)
    write(broken, to: s.fileURL)
    if case .unreadable(let why) = s.load() { check(why.contains("version 3"), "unknown pinned item makes the file unreadable (\(why))") } else { check(false, "should be unreadable") }
    let report = try? s.save(BrowserModel.fresh())
    check(report?.preservedOriginal.flatMap(bytes) == Data(broken.utf8), "the unreadable v3 bytes are preserved before the overwrite")
}

// MARK: v2 -> v3

private func migrationV2Tests(root: URL) {
    let home = "00000000-0000-0000-0000-0000000000A1", study = "00000000-0000-0000-0000-0000000000A2"
    let t1 = "00000000-0000-0000-0000-0000000000B1", t2 = "00000000-0000-0000-0000-0000000000B2", pin1 = "00000000-0000-0000-0000-0000000000C1", pin2 = "00000000-0000-0000-0000-0000000000C2"
    let fav = "00000000-0000-0000-0000-0000000000D1", st1 = "00000000-0000-0000-0000-0000000000E1"
    let v2Bytes = """
    {
      "favorites" : [ { "customTitle" : "Mine", "id" : "\(fav)", "title" : "Fav", "url" : "https://fav.test/?q=1" } ],
      "selectedWorkspaceID" : "\(study)",
      "version" : 2,
      "workspaces" : [
        { "color" : "blue", "id" : "\(home)", "name" : "Home", "selectedID" : "\(t2)",
          "pinned" : [ { "id" : "\(pin1)", "title" : "First", "url" : "https://user:pw@one.test/a?x=1#f" },
                       { "customTitle" : "Second!", "id" : "\(pin2)", "title" : "Second", "url" : "https://two.test/" } ],
          "tabs" : [ { "id" : "\(t1)", "title" : "T1", "url" : "https://t1.test/p?x=%20y" }, { "id" : "\(t2)", "title" : "Blank" } ] },
        { "color" : "teal", "icon" : "📚", "id" : "\(study)", "name" : "Study", "selectedID" : "\(fav)", "pinned" : [],
          "tabs" : [ { "id" : "\(st1)", "title" : "S1", "url" : "https://study.test/" } ] }
      ]
    }
    """
    let dir = freshDirectory(root, "session-v2-migrate")
    let store = SessionStore(directory: dir)
    write(v2Bytes, to: store.fileURL)
    let original = Data(v2Bytes.utf8)
    guard case .migrated(let m, let from) = store.load() else { check(false, "a valid v2 file must migrate"); return }
    check(from == 2 && bytes(store.fileURL) == original && files(in: dir) == ["session.json"], "v2 load reports its version and writes nothing")
    check(m.version == BrowserModel.currentVersion && m.workspaces.map(\.name) == ["Home", "Study"] && m.workspaces[1].icon == "📚" && m.workspaces[1].color == .teal, "workspaces, names, icons and colors carry over")
    check(m.workspaces[0].pinTree.map(\.id.uuidString) == [pin1, pin2] && m.workspaces[0].pinnedPages.map(\.url) == ["https://one.test/a?x=1#f", "https://two.test/"], "pins become top-level pages in order, credentials stripped and query kept")
    check(m.workspaces[0].pinnedPages[1].customTitle == "Second!" && m.favorites.first?.customTitle == "Mine" && m.favorites.first?.url == "https://fav.test/?q=1", "pin and favorite names and addresses carry over")
    check(m.workspaces[0].tabs.map(\.id.uuidString) == [t1, t2] && m.workspaces[0].tabs[0].url == "https://t1.test/p?x=%20y" && m.workspaces[0].tabs[1].url == nil, "tab order, queries and blank tabs carry over")
    check(m.workspaces[0].selectedID?.uuidString == t2 && m.workspaces[1].selectedID?.uuidString == fav && m.selectedWorkspaceID.uuidString == study, "per-workspace and workspace selection carry over")
    check(m.archive.isEmpty && m.workspaces.allSatisfy { ws in ws.pinTree.folderCount == 0 }, "a v2 file has no archive and no folders")
    let stamps = Set(m.workspaces.flatMap(\.tabs).map(\.lastActiveAt))
    check(stamps.count == 1 && abs((stamps.first ?? .distantPast).timeIntervalSinceNow) < 60, "tabs start their inactivity clock at migration time, so none is archived the moment you upgrade")
    check(m.inactiveTabs(now: Date(), interval: .hours12).isEmpty, "nothing is auto-archived right after migration")
    check(Set(m.allTabIDs).count == m.allTabIDs.count, "identities unique")

    do {
        let report = try store.save(m)
        let backup = dir.appendingPathComponent(SessionStore.v2BackupName)
        check(report.preservedOriginal == backup && bytes(backup) == original, "the first write backs up the exact v2 bytes")
        if case .restored(let again) = SessionStore(directory: dir).load() { check(again == m, "the new file reloads as the migrated model") } else { check(false, "second load should be v3") }
        _ = try store.save(m)
        check(files(in: dir) == ["session.json", SessionStore.v2BackupName], "later saves make no more backups: \(files(in: dir))")
    } catch { check(false, "v2 save failed: \(error)") }

    // An existing backup is never replaced; a backup that can't be written aborts the write.
    let dir2 = freshDirectory(root, "session-v2-stale")
    write("older backup", to: dir2.appendingPathComponent(SessionStore.v2BackupName))
    write(v2Bytes, to: dir2.appendingPathComponent("session.json"))
    let s2 = SessionStore(directory: dir2)
    if case .migrated(let m2, _) = s2.load() { _ = try? s2.save(m2) }
    check(bytes(dir2.appendingPathComponent(SessionStore.v2BackupName)) == Data("older backup".utf8) && bytes(dir2.appendingPathComponent("session.v2.backup-2.json")) == original, "an existing v2 backup is never replaced")
    let dir3 = freshDirectory(root, "session-v2-blocked")
    write(v2Bytes, to: dir3.appendingPathComponent("session.json"))
    let s3 = SessionStore(directory: dir3)
    if case .migrated(let m3, _) = s3.load() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir3.path)
        var threw = false
        do { try s3.save(m3) } catch { threw = true }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir3.path)
        check(threw && bytes(dir3.appendingPathComponent("session.json")) == original, "a failed v2 backup aborts the write and leaves the file untouched")
    }

    // A v2 file with odd content still migrates; hostile pieces are cleaned, nothing valid is lost.
    let oddDir = freshDirectory(root, "session-v2-odd")
    let odd = #"{"version":2,"selectedWorkspaceID":"00000000-0000-0000-0000-000000000009","favorites":[],"workspaces":[{"id":"00000000-0000-0000-0000-000000000001","name":"W","color":"chartreuse","pinned":[{"id":"00000000-0000-0000-0000-000000000002","title":"x","url":"javascript:alert(1)"},{"id":"00000000-0000-0000-0000-000000000003","title":"ok","url":"https://ok.test/"}],"tabs":[]}]}"#
    write(odd, to: oddDir.appendingPathComponent("session.json"))
    if case .migrated(let o, _) = SessionStore(directory: oddDir).load() {
        check(o.workspaces[0].color == .blue && o.workspaces[0].pinnedPages.map(\.url) == ["https://ok.test/"] && o.selectedWorkspaceID == o.workspaces[0].id, "unknown color, unsafe pin and dangling workspace selection are repaired")
    } else { check(false, "odd v2 should migrate") }

    // Malformed v2 is unreadable and preserved, never half-migrated.
    let badDir = freshDirectory(root, "session-v2-malformed")
    let badBytes = #"{"version":2,"workspaces":"nope"}"#
    let bs = SessionStore(directory: badDir)
    write(badBytes, to: bs.fileURL)
    if case .unreadable(let why) = bs.load() { check(why.contains("version 2"), "malformed v2 reported (\(why))") } else { check(false, "malformed v2 must be unreadable") }
    let kept = (try? bs.save(BrowserModel.fresh()))?.preservedOriginal
    check(kept.flatMap(bytes) == Data(badBytes.utf8) && kept?.lastPathComponent.hasPrefix("session.preserved-") == true, "malformed v2 bytes preserved before overwrite")

    // v1 chains straight to the current format and keeps its own backup name.
    let v1dir = freshDirectory(root, "session-v1-to-v3")
    let v1 = #"{"version":1,"selectedTabID":"00000000-0000-0000-0000-0000000000F1","tabs":[{"id":"00000000-0000-0000-0000-0000000000F1","title":"One","url":"https://one.test/?a=1"}]}"#
    write(v1, to: v1dir.appendingPathComponent("session.json"))
    let s1 = SessionStore(directory: v1dir)
    if case .migrated(let m1, let v) = s1.load() {
        check(v == 1 && m1.version == BrowserModel.currentVersion && m1.workspaces[0].tabs.first?.url == "https://one.test/?a=1", "v1 migrates straight to the current format")
        let rep = try? s1.save(m1)
        check(rep?.preservedOriginal?.lastPathComponent == SessionStore.v1BackupName && bytes(rep!.preservedOriginal!) == Data(v1.utf8), "v1 keeps its own backup name")
    } else { check(false, "v1 should migrate") }
}

// MARK: History and downloads logs

private func logTests(root: URL) {
    var log = HistoryLog()
    check(log.visit(url: "https://a.test/x?y=1#f", title: "A\u{0007}", at: at(1)) && log.entries.count == 1, "visit records a page")
    check(log.entries[0].url == "https://a.test/x?y=1#f" && log.entries[0].title == "A", "the address is kept as visited; title is cleaned")
    check(!log.visit(url: "javascript:1", title: "x", at: at(2)) && !log.visit(url: "file:///etc/passwd", title: "x", at: at(2)), "non-http(s) addresses are never recorded")
    log.visit(url: "https://b.test/", title: "B", at: at(3))
    log.visit(url: "https://a.test/x?y=1#f", title: "", at: at(4))
    check(log.entries.count == 2 && log.entries.last?.visitCount == 2 && log.entries.last?.lastVisit == at(4) && log.entries.last?.firstVisit == at(1), "a revisit updates count and last visit instead of adding an entry")
    check(log.entries.last?.title == "A", "an empty title doesn't erase the known one")
    check(log.setTitle(url: "https://a.test/x?y=1#f", title: "Newer") && log.entries.last?.title == "Newer" && !log.setTitle(url: "https://nope.test/", title: "x"), "late titles update the entry")
    check(log.search("").map(\.url) == ["https://a.test/x?y=1#f", "https://b.test/"], "search with no text lists newest first")
    check(log.search("newer a.test").count == 1 && log.search("B").map(\.title) == ["B"] && log.search("zzz").isEmpty, "search matches every token against title or address")
    check(log.search("NEWER").count == 1, "search ignores case")
    let id = log.entries[0].id
    check(log.remove([id]) == 1 && log.entries.count == 1, "entries can be deleted")

    var big = HistoryLog()
    for i in 0..<(HistoryLog.maxEntries + 5) { big.entries.append(HistoryEntry(id: UUID(), url: "https://h\(i).test/", title: "", firstVisit: at(0), lastVisit: at(Double(i)), visitCount: 1)) }
    big.visit(url: "https://new.test/", title: "", at: at(1e6))
    check(big.entries.count == HistoryLog.maxEntries && big.entries.last?.url == "https://new.test/" && big.entries.first?.url == "https://h6.test/", "history is a rolling log that drops the least recently visited")

    let dir = freshDirectory(root, "history-store")
    let store = DocumentStore<HistoryLog>(directory: dir)
    check(store.load() == .none, "no history file -> none")
    _ = try? store.save(log)
    check((try? FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "history file is 0600")
    if case .loaded(let back) = DocumentStore<HistoryLog>(directory: dir).load() { check(back == log.sanitized(), "history round-trips") } else { check(false, "history should load") }
    let junk = #"{"version":9,"entries":[]}"#
    let jdir = freshDirectory(root, "history-junk")
    let js = DocumentStore<HistoryLog>(directory: jdir)
    write(junk, to: js.fileURL)
    if case .unreadable(let why) = js.load() { check(why.contains("9"), "unknown history version reported (\(why))") } else { check(false, "should be unreadable") }
    check(bytes(js.fileURL) == Data(junk.utf8), "loading never touches an unreadable history file")
    let kept = try? js.save(log)
    check(kept?.lastPathComponent.hasPrefix("history.preserved-") == true && kept.flatMap(bytes) == Data(junk.utf8), "the unreadable history is preserved before the first write")

    // Downloads: interrupted records can't stay "in progress"; fields are validated.
    let rec = { (state: DownloadState, path: String) in DownloadRecord(id: UUID(), filename: "f.txt", sourceURL: "https://s.test/f?x=1", path: path, startedAt: at(1), finishedAt: nil, state: state, detail: nil) }
    var dl = DownloadLog(records: [rec(.inProgress, "/tmp/a"), rec(.completed, "/tmp/b"), rec(.completed, "relative/c")])
    check(dl.sanitized().records.count == 2, "relative destination paths are dropped")
    dl.records[1].sourceURL = "javascript:1"
    check(dl.sanitized().records[1].sourceURL == nil, "a non-http source address is not kept")
    let after = dl.sanitized().afterRelaunch(now: at(99))
    check(after.records[0].state == .failed && after.records[0].detail == DownloadLog.interruptedDetail && after.records[0].finishedAt == at(99) && after.records[1].state == .completed, "a download that was running when Flare quit becomes failed with a reason")
    let dstore = DocumentStore<DownloadLog>(directory: freshDirectory(root, "downloads-store"))
    _ = try? dstore.save(dl)
    if case .loaded(let back) = DocumentStore<DownloadLog>(directory: dstore.directory).load() { check(back.records.count == 2, "downloads round-trip") } else { check(false, "downloads should load") }
    check((try? JSONDecoder().decode(DownloadRecord.self, from: Data(#"{"id":"00000000-0000-0000-0000-000000000001","filename":"x","path":"/x","startedAt":1,"state":"???"}"#.utf8)))?.state == .failed, "an unknown download state reads as failed")

    // Settings carry the new preference; bad values fall back.
    var s = AppSettings()
    check(s.autoArchive == .days7, "auto-archive defaults to 7 days")
    s.autoArchive = .hours12
    let enc = try! JSONEncoder().encode(s)
    check((try? JSONDecoder().decode(AppSettings.self, from: enc))?.autoArchive == .hours12, "auto-archive interval persists")
    check((try? JSONDecoder().decode(AppSettings.self, from: Data(#"{"version":1,"autoArchive":"fortnight"}"#.utf8)))?.autoArchive == .days7, "an unknown interval falls back to the default")
}

// MARK: Actions and command bar

private func context(_ m: BrowserModel, url: String? = nil, blank: Bool = true, ui: Bool = true, autoArchive: AutoArchiveInterval = .days7) -> ActionContext {
    ActionContext(model: m, selectedURL: url, selectedIsBlank: blank, canGoBack: false, canGoForward: false, isLoading: false, autoArchive: autoArchive, hasUI: ui)
}

private func actionAndPaletteTests() {
    var f = Fixture()
    let ws = f.home
    let a = f.tab("https://a.test/", select: true), b = f.tab("https://b.test/")
    let w2 = try! f.model.addWorkspace(name: "Research", icon: "🧪", color: .green)

    var c = context(f.model, url: "https://a.test/", blank: false)
    check(BrowserAction.togglePin.isEnabled(in: c) && BrowserAction.togglePin.title(in: c) == "Pin Tab", "pin is offered on a page")
    check(BrowserAction.toggleFavorite.isEnabled(in: c) && BrowserAction.resetPinned.isEnabled(in: c) == false, "reset needs a pinned page or favorite")
    check(BrowserAction.moveTab(to: w2).isEnabled(in: c) && !BrowserAction.moveTab(to: ws).isEnabled(in: c), "move-to-workspace excludes the tab's own workspace")
    check(BrowserAction.moveTabUp.isEnabled(in: c) == false && BrowserAction.moveTabDown.isEnabled(in: c) == true, "first tab can only move down")
    check(BrowserAction.reopenClosedTab.isEnabled(in: c) == false, "nothing to reopen yet")
    check(BrowserAction.find.isEnabled(in: c) && !BrowserAction.find.isEnabled(in: context(f.model)), "find needs a loaded page")
    check(!BrowserAction.openSettings.isEnabled(in: context(f.model, ui: false)) && BrowserAction.commandBar.isEnabled(in: context(f.model, ui: false)), "dialog-backed actions need a UI; the command bar doesn't")
    check(!BrowserAction.deleteSpace.isEnabled(in: context(BrowserModel.fresh())) && BrowserAction.deleteSpace.isEnabled(in: c), "the last workspace can't be deleted")
    check(BrowserAction.switchSpace(w2).isEnabled(in: c) && !BrowserAction.switchSpace(ws).isEnabled(in: c) && !BrowserAction.switchSpace(UUID()).isEnabled(in: c), "switch needs another existing workspace")
    check(BrowserAction.moveSpaceBackward.isEnabled(in: c) == false && BrowserAction.moveSpaceForward.isEnabled(in: c) == true, "workspace reorder is disabled at the ends")
    check(!BrowserAction.archiveInactiveNow.isEnabled(in: context(f.model, autoArchive: .off)), "archive-now is unavailable while auto-archive is off")
    try! f.model.archive(b, reason: .closed, now: at(1))
    c = context(f.model, url: "https://a.test/", blank: false)
    check(BrowserAction.reopenClosedTab.isEnabled(in: c) && BrowserAction.restoreArchived(b).isEnabled(in: c) && !BrowserAction.restoreArchived(UUID()).isEnabled(in: c), "restore actions follow the archive")
    try! f.model.pin(a, url: "https://a.test/")
    c = context(f.model, url: "https://a.test/", blank: false)
    check(BrowserAction.togglePin.title(in: c) == "Unpin Tab" && BrowserAction.resetPinned.isEnabled(in: c) && BrowserAction.setPinnedToCurrentPage.isEnabled(in: c), "a pinned page offers unpin, reset and replace-pin")
    check(BrowserAction.openLibrary(.history).shortcutHint == "⌥⌘L" || BrowserAction.openLibrary(.history).shortcutHint == "⌘Y", "library actions carry shortcut hints")

    // Command bar.
    var m = BrowserModel.fresh()
    let home = m.workspaces[0].id
    let docs = record("https://docs.swift.org/swift-book/", "The Swift Programming Language"), mail = record("https://mail.example.com/inbox", "Inbox – Mail")
    try! m.addTab(docs, select: true); try! m.addTab(mail, select: false)
    let ref = record("https://ref.test/", "Café Réference"); try! m.addTab(ref, select: false)
    let fav = record("https://fav.test/", "Favourite Thing"); try! m.addTab(fav, select: false)
    try! m.favorite(fav.id, url: "https://fav.test/")
    let research = try! m.addWorkspace(name: "Research", icon: "🧪", color: .teal)
    let gone = record("https://old.example.org/article", "Old Article"); try! m.addTab(gone, select: false)
    try! m.archive(gone.id, reason: .closed, now: at(1))
    let history = [HistoryEntry(id: UUID(), url: "https://visited.example.net/page", title: "Visited Page", firstVisit: at(1), lastVisit: at(2), visitCount: 3),
                   HistoryEntry(id: UUID(), url: "https://docs.swift.org/swift-book/", title: "Dup of open tab", firstVisit: at(1), lastVisit: at(2), visitCount: 1)]
    let sources = PaletteSources(context: context(m, url: "https://docs.swift.org/swift-book/", blank: false), history: history, searchEngine: .google)
    func results(_ q: String) -> [PaletteResult] { Palette.results(for: q, sources: sources) }

    check(!PageTool.allCases.contains { $0.title.localizedCaseInsensitiveContains("capture") }, "page capture is gone: no Capture page tool")
    check(["capture", "screenshot"].allSatisfy { q in !results(q).contains { $0.kind == .command && $0.title.localizedCaseInsensitiveContains("capture") } }, "the palette offers no Capture command")

    let empty = results("")
    check(empty.first?.action == .newTab && empty.first?.kind == .command, "an empty query leads with New Tab so ⌘T ⏎ opens a tab")
    check(empty.contains { $0.kind == .tab } && empty.contains { $0.kind == .space && $0.action == .switchSpace(research) }, "an empty query also lists tabs and other workspaces")
    check(Set(empty.map(\.id)).count == empty.count, "result IDs are unique")

    let swift = results("swift")
    check(swift.first?.kind == .tab && swift.first?.action == .selectTab(docs.id), "a title match ranks the open tab first")
    check(!swift.contains { $0.kind == .history && $0.title == "Dup of open tab" }, "history that duplicates an open tab is not repeated")
    check(swift.last?.kind == .search && swift.last?.action == .openInNewTab(URL(string: "https://www.google.com/search?q=swift")!), "a query ends with a search on the chosen engine")
    check(results("mail inbox").first?.action == .selectTab(mail.id), "every token must match (title and address together)")
    check(results("cafe reference").first?.action == .selectTab(ref.id), "matching ignores case and diacritics")
    check(results("favourite").first?.kind == .favorite, "favorites are found and labelled")
    let research1 = results("research")
    check(research1.contains { $0.action == .switchSpace(research) } && research1.contains { $0.action == .moveTab(to: research) }, "workspaces are findable and offer 'move tab here'")
    check(results("old article").first?.action == .restoreArchived(gone.id) && results("old article").first?.kind == .archived, "archived tabs are found and restore on selection")
    check(results("visited").contains { $0.kind == .history && $0.action == .openInNewTab(URL(string: "https://visited.example.net/page")!) }, "history results open in a new tab")
    let typed = results("apple.com/mac")
    check(typed.first?.kind == .address && typed.first?.action == .openInNewTab(URL(string: "https://apple.com/mac")!), "a typed address is the first result")
    check(typed.contains { $0.kind == .search } == false, "an address gets no search row")
    check(results("how to bake bread").map(\.kind) == [.search] , "text that matches nothing offers only the search")
    check(results("settings").first?.action == .openSettings && results("settings").first?.shortcut == "⌘,", "named commands are found and show their shortcut")
    check(results("archive").contains { $0.action == .openLibrary(.archive) }, "library sections are commands")
    check(results("new folder").first?.action == .newFolder, "New Folder is a command")
    check(!results("reload").contains { $0.action == .stopLoading }, "unavailable commands are not offered (stop while idle)")
    check(!Palette.results(for: "pin", sources: PaletteSources(context: context(m), history: [], searchEngine: .google)).contains { $0.action == .togglePin }, "pin isn't offered on a blank tab")
    check(Palette.results(for: "e", sources: sources, limit: 5).count <= 5, "results respect the limit")
    check(Palette.results(for: "   ", sources: sources).first?.action == .newTab, "whitespace counts as empty")
    check(SearchText.offset(of: "doc", in: "swift docs") == 6 && SearchText.offset(of: "swift", in: "swift docs") == 0, "the byte search finds a token's first offset")
    check(SearchText.offset(of: "xyz", in: "swift docs") == nil && SearchText.offset(of: "long token", in: "long") == nil, "the byte search misses absent and longer tokens")
    check(SearchText.offset(of: SearchText.fold("Café"), in: SearchText.fold("Le CAFÉ du coin")) == 3, "folded text with accents matches byte for byte")
    check(SearchText.offset(of: "emoji", in: "🎉 emoji") == 5 && SearchText.offset(of: "a", in: "") == nil, "offsets count UTF-8 bytes; an empty field matches nothing")
    // The byte search agrees with Foundation's character search (what it replaced) on folded text, offsets included.
    let fields = ["the swift programming language", "https://docs.swift.org/swift-book/", "inbox – mail", "le café du coin", "🎉 party-time_now", "a.b/c:d e", ""].map(SearchText.fold)
    let probes = ["swift", "docs", "book/", "mail", "–", "cafe", "café", "party", "time", "now", "c:d", "zzz", "🎉", " e"].map(SearchText.fold)
    check(fields.allSatisfy { field in probes.allSatisfy { token in
        let mine = SearchText.offset(of: token, in: field)
        let foundation = field.range(of: token).map { field.utf8.distance(from: field.startIndex, to: $0.lowerBound) }
        return mine == foundation
    } }, "the byte search finds exactly what range(of:) finds, at the same place")
    _ = home
}


// Older layouts with retired page and folder kinds still load: an auto-updating folder is a plain folder with its pages,
// and a retired internal page, pinned or in a tab, is dropped without disturbing the pages around it.
private func legacyRemovedFeatureTests() {
    var model = BrowserModel.fresh()
    let space = model.currentWorkspace.id
    let kept = UUID(), droppedTab = UUID(), folder = UUID()
    try? model.addTab(TabRecord(id: kept, url: "https://example.com/kept", title: "Kept"), select: false)
    let encoded = (try? FlareJSON.encoder().encode(model.sanitized())).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    var object = encoded
    var workspaces = (object["workspaces"] as? [[String: Any]]) ?? []
    guard !workspaces.isEmpty else { return check(false, "legacy layout: the model encodes with workspaces") }
    let page: [String: Any] = ["id": UUID().uuidString, "url": "https://example.com/in-folder", "title": "In folder"]
    let retiredPage: [String: Any] = ["id": UUID().uuidString, "url": "", "title": "Board", "internalPage": ["kind": "board", "id": UUID().uuidString]]
    workspaces[0]["pinned"] = [
        ["type": "folder", "folder": ["id": folder.uuidString, "name": "Pull requests", "collapsed": false, "children": [["type": "page", "page": page]],
                                      "live": ["kind": "githubPullRequests", "repository": "apple/swift"]]],
        ["type": "page", "page": retiredPage],
    ]
    var tabs = (workspaces[0]["tabs"] as? [[String: Any]]) ?? []
    tabs.append(["id": droppedTab.uuidString, "title": "Board", "lastActiveAt": 0, "internalPage": ["kind": "board", "id": UUID().uuidString]])
    workspaces[0]["tabs"] = tabs
    object["workspaces"] = workspaces
    guard let data = try? JSONSerialization.data(withJSONObject: object),
          let loaded = (try? FlareJSON.decoder().decode(BrowserModel.self, from: data))?.sanitized() else {
        return check(false, "legacy layout: a layout with retired folder and page kinds still decodes")
    }
    let current = loaded.workspace(space) ?? loaded.currentWorkspace
    check(loaded.folder(folder)?.name == "Pull requests" && loaded.folder(folder)?.children.pages.map(\.title) == ["In folder"],
          "an auto-updating folder loads as a plain folder that keeps its pages")
    check(current.pinnedPages.count == 1 && current.tabs.map(\.id).contains(kept) && !current.tabs.map(\.id).contains(droppedTab),
          "retired internal pages, pinned or in a tab, are dropped and the other pages stay")
}

/// Closing the selected page selects its neighbour in the same Space, whatever other Spaces hold.
private func closeSuccessorTests() {
    var f = Fixture()
    let home = f.home
    let a = f.tab("https://a.test/"), b = f.tab("https://b.test/"), c = f.tab("https://c.test/")
    let other = try! f.model.addWorkspace(name: "Other", icon: nil, color: .gray)
    try! f.model.selectWorkspace(other)
    let o = f.tab("https://o.test/", select: true)
    try! f.model.selectWorkspace(home)
    _ = f.model.select(c)
    check(f.model.successorOfClosing(c) == b, "closing the last selected tab selects the tab before it, in the same Space")
    _ = f.model.select(a)
    check(f.model.successorOfClosing(a) == b, "closing the first selected tab selects the next one")
    check(f.model.successorOfClosing(b) == nil, "a tab that is not selected has no successor")
    check(f.model.successorOfClosing(o) == nil, "another Space's selection is not this one's successor")
    var closed = f.model
    closed.removeTab(a)
    check(closed.workspace(home)?.selectedID == b, "removing the selected tab applies the same successor")
    let fav = try! { () -> UUID in try f.model.favorite(b, url: "https://b.test/"); return b }()
    _ = f.model.select(fav)
    check(f.model.successorOfClosing(fav) == a, "closing a selected Favorite selects the first ordinary tab")
}


/// Files keyed by UUIDs are written in one order, whatever order the dictionary holds them in: a file that re-encodes
/// differently from what was read is copied aside as damaged on the next save.
func stableUUIDMapTests() {
    let keys = (0..<12).map { _ in UUID() }, values = (0..<12).map { _ in UUID() }
    var forward: [UUID: UUID] = [:], backward: [UUID: UUID] = [:]
    backward.reserveCapacity(512)
    for i in keys.indices { forward[keys[i]] = values[i] }
    for i in keys.indices.reversed() { backward[keys[i]] = values[i] }
    var a = WindowSelectionDocument(model: .fresh()), b = a
    a.pages = forward; b.pages = backward
    let encodedA = try? FlareJSON.encoder().encode(a), encodedB = try? FlareJSON.encoder().encode(b)
    check(encodedA != nil && encodedA == encodedB, "window selection pages encode in one order")
    let back = encodedA.flatMap { try? FlareJSON.decoder().decode(WindowSelectionDocument.self, from: $0) }
    check(back?.pages == forward && back?.workspace == a.workspace, "window selection round-trips")
    check(back.flatMap { try? FlareJSON.encoder().encode($0) } == encodedA, "and re-encodes to the same bytes")
    let legacy = Data(#"{"pages":["\#(keys[0].uuidString)","\#(values[0].uuidString)"],"version":1}"#.utf8)
    check((try? FlareJSON.decoder().decode(WindowSelectionDocument.self, from: legacy))?.pages == [keys[0]: values[0]], "a file written before still loads")

    var profilesA = ProfileDocument(), profilesB = ProfileDocument()
    profilesA.assignments = forward; profilesB.assignments = backward
    let pa = try? FlareJSON.encoder().encode(profilesA), pb = try? FlareJSON.encoder().encode(profilesB)
    check(pa != nil && pa == pb, "profile assignments encode in one order")
    check(pa.flatMap { try? FlareJSON.decoder().decode(ProfileDocument.self, from: $0) }?.assignments == forward, "profile assignments round-trip")

    // Search text outside ASCII is percent-encoded by Flare itself (macOS 13's URL(string:) refuses it raw).
    check(SearchEngine.encode("café 日本") == "caf%C3%A9%20%E6%97%A5%E6%9C%AC", "non-ASCII search text is percent-encoded")
    check(SearchEngine.google.searchURL(for: "café")?.absoluteString.hasSuffix("caf%C3%A9") == true, "a non-ASCII search has an address")
    check(SearchEngine.encode("a-b_c.d~e") == "a-b_c.d~e", "unreserved ASCII stays as typed")
}
