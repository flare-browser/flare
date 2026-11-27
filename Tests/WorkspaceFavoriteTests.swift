// Favorites belong to one workspace each: independent tiles per workspace, one canonical owner for identity, selection,
// moves and deletion, and a lossless upgrade from the old global list. Model rules first, then real BrowserState
// switching and persistence. Nothing here touches the network or user data.
import AppKit
import WebKit

private let base = Date(timeIntervalSince1970: 1_700_000_000)

private func page(_ url: String, _ title: String = "T") -> SavedPage { SavedPage(id: UUID(), url: url, title: title, customTitle: nil) }

/// Two workspaces, Home and Study, each with ordinary tabs; returns their IDs.
private func twoSpaces() -> (model: BrowserModel, home: UUID, study: UUID) {
    var m = BrowserModel.fresh()
    let home = m.workspaces[0].id
    let study = try! m.addWorkspace(name: "Study", icon: nil, color: .green)
    return (m, home, study)
}

/// Adds an ordinary tab to `workspace` and favorites it there.
@discardableResult
private func addFavorite(_ m: inout BrowserModel, _ url: String, in workspace: UUID) -> UUID {
    let current = m.selectedWorkspaceID
    try! m.selectWorkspace(workspace, now: base)
    let record = TabRecord(id: UUID(), url: url, title: "Title \(url)", lastActiveAt: base)
    try! m.addTab(record, select: true)
    try! m.favorite(record.id, url: url)
    try! m.selectWorkspace(current, now: base)
    return record.id
}

@MainActor
func runWorkspaceFavoriteTests(root: URL) {
    independentTiles()
    identityAndSelection()
    placementAndLimits()
    deletion()
    sanitizing()
    persistenceAndMigration(root: root)
}

// MARK: Independent tiles

private func independentTiles() {
    var (m, home, study) = twoSpaces()
    let a = addFavorite(&m, "https://a.test/", in: home), b = addFavorite(&m, "https://b.test/", in: study)
    check(m.currentFavorites.map(\.id) == [a] && m.workspace(study)?.favorites.map(\.id) == [b], "each workspace has its own tiles")
    try! m.selectWorkspace(study)
    check(m.currentFavorites.map(\.id) == [b], "switching workspaces switches the tiles")
    check(m.favorites.map(\.id) == [a, b], "the all-workspaces list is for lookup, in workspace order")
    check(m.favoriteOwner(of: a) == home && m.favoriteOwner(of: b) == study && m.favoriteOwner(of: UUID()) == nil, "every favorite has exactly one owner")
    check(m.location(of: a) == .favorite && m.savedPage(a)?.url == "https://a.test/" && m.savedPage(b)?.url == "https://b.test/", "location and saved page find favorites in any workspace")
    check(Set(m.allTabIDs).count == m.allTabIDs.count && m.allTabIDs.contains(a) && m.allTabIDs.contains(b), "favorites count once in the model's identity set")

    // The same site can be a favorite in both workspaces: separate entries, separate identities.
    let a2 = addFavorite(&m, "https://a.test/", in: study)
    check(a2 != a && m.currentFavorites.map(\.id) == [b, a2], "the same address can be favorited in two workspaces independently")
    try! m.rename(a2, to: "Study copy")
    check(m.savedPage(a)?.customTitle == nil && m.savedPage(a2)?.customTitle == "Study copy", "renaming one workspace's tile leaves the other's alone")
    try! m.setSavedURL(a2, to: "https://a.test/study")
    check(m.savedPage(a)?.url == "https://a.test/" && m.savedPage(a2)?.url == "https://a.test/study", "changing one saved address leaves the other's alone")
    // Browsing away from home never moves the saved address, and a relaunch (encode, decode) still holds it.
    try! m.rename(a2, to: "Mine")
    check(m.updateLive(a2, url: "https://a.test/elsewhere", title: "Elsewhere") && m.savedPage(a2)?.url == "https://a.test/study", "navigating a favorite keeps its saved URL")
    check(m.savedPage(a2)?.customTitle == "Mine" && m.savedPage(a2)?.displayTitle == "Mine", "a renamed favorite keeps its name when the live title changes")
    if let data = try? JSONEncoder().encode(m), let back = try? JSONDecoder().decode(BrowserModel.self, from: data) {
        check(back.savedPage(a2)?.url == "https://a.test/study" && back.savedPage(a2)?.customTitle == "Mine", "relaunch reopens a favorite at its saved URL")
    } else { check(false, "model round-trips for the relaunch check") }
    check(m.updateLive(a2, url: nil, title: "Live") && m.savedPage(a2)?.title == "Live" && m.savedPage(a)?.title == "Title https://a.test/", "a live title lands on the tile that owns it")
}

// MARK: Identity and selection

private func identityAndSelection() {
    var (m, home, study) = twoSpaces()
    let a = addFavorite(&m, "https://a.test/", in: home)
    try! m.selectWorkspace(home)
    check(m.select(a) && m.selectedID == a, "a favorite of the current workspace can be selected")
    try! m.selectWorkspace(study)
    check(!m.select(a) && m.selectedID != a, "a favorite of another workspace can't be selected: no hidden selection")
    check(m.workspaces.allSatisfy { ws in ws.selectedID.map { ws.selectableIDs.contains($0) } ?? true }, "every workspace selects something it owns")

    // A selection pointing at someone else's favorite is repaired, whether it comes from memory or from disk.
    var bad = m
    bad.workspaces[bad.index(of: study)!].selectedID = a
    bad.repairSelections()
    check(bad.workspace(study)?.selectedID != a, "repairSelections drops a selection owned by another workspace")
    var disk = m
    disk.workspaces[disk.index(of: study)!].selectedID = a
    check(disk.sanitized().workspace(study)?.selectedID != a, "sanitizing does the same")
    check(disk.sanitized().workspace(home)?.favorites.map(\.id) == [a], "…without touching the owner")

    // Favoriting keeps the selection; the page keeps its identity through every conversion.
    var f = twoSpaces()
    let t = TabRecord(id: UUID(), url: "https://t.test/", title: "T", lastActiveAt: base)
    try! f.model.addTab(t, select: true)
    try! f.model.favorite(t.id, url: "https://t.test/")
    check(f.model.selectedID == t.id && f.model.favoriteOwner(of: t.id) == f.home, "favoriting the selected tab keeps it selected, in its own workspace")
    try! f.model.place(t.id, to: .pinned(workspace: f.study, folder: nil, before: nil))
    check(f.model.location(of: t.id) == .pinned(workspace: f.study) && f.model.workspace(f.home)?.selectedID != t.id && f.model.workspace(f.home)?.favorites.isEmpty == true,
          "a favorite dragged to another workspace's pins leaves, and its old workspace repairs its selection")
    try! f.model.place(t.id, to: .favorites(workspace: f.home, before: nil))
    check(f.model.favoriteOwner(of: t.id) == f.home && f.model.workspace(f.study)?.pinnedPages.isEmpty == true, "pin → favorite in another workspace moves it there")
    check(f.model.folder(t.id) == nil && Set(f.model.allTabIDs).count == f.model.allTabIDs.count, "identity stays unique through the moves")

    // Favorite of another workspace: who may favorite what.
    var g = twoSpaces()
    let gt = TabRecord(id: UUID(), url: "https://g.test/", title: "G", lastActiveAt: base)
    try! g.model.addTab(gt, select: false)
    try! g.model.favorite(gt.id, url: "https://g.test/")
    do { try g.model.favorite(gt.id, url: "https://g.test/"); check(false, "double favorite") } catch { check(error as? ModelError == .wrongLocation, "favoriting a favorite is refused") }
    do { try g.model.favorite(UUID(), url: "https://g.test/"); check(false, "unknown favorite") } catch { check(error as? ModelError == .unknownTab, "favoriting an unknown tab is refused") }
    do { try g.model.unfavorite(UUID(), url: nil); check(false, "unfavorite unknown") } catch { check(error as? ModelError == .wrongLocation, "unfavoriting a non-favorite is refused") }
}

// MARK: Move, reorder, remove, limits

private func placementAndLimits() {
    var (m, home, study) = twoSpaces()
    let a = addFavorite(&m, "https://a.test/", in: home), b = addFavorite(&m, "https://b.test/", in: home), c = addFavorite(&m, "https://c.test/", in: home)
    try! m.place(c, to: .favorites(workspace: home, before: a))
    check(m.workspace(home)?.favorites.map(\.id) == [c, a, b], "reorder by anchor inside one workspace")
    check(try! m.nudge(a, by: 1) && m.workspace(home)?.favorites.map(\.id) == [c, b, a], "move down walks the workspace's own tiles")
    check(m.canNudge(c, by: 1) && !m.canNudge(c, by: -1) && !m.canNudge(a, by: 1), "nudge availability is bounded by the workspace's tiles")
    check(m.destination(relativeTo: b, .before) == .favorites(workspace: home, before: b) && m.destination(relativeTo: a, .after) == .favorites(workspace: home, before: nil),
          "drop targets name the workspace that owns the tile")

    // An anchor from another workspace is refused and changes nothing.
    let s1 = addFavorite(&m, "https://s1.test/", in: study)
    let before = m
    do { try m.place(a, to: .favorites(workspace: home, before: s1)); check(false, "foreign anchor") } catch { check(error as? ModelError == .wrongLocation, "an anchor in another workspace is refused") }
    do { try m.place(a, to: .favorites(workspace: UUID(), before: nil)); check(false, "unknown workspace") } catch { check(error as? ModelError == .unknownWorkspace, "an unknown destination workspace is refused") }
    check(m == before, "refusals leave the model untouched")

    // Moving to another workspace keeps the identity, appends, and works through `move`.
    try! m.move(b, to: study)
    check(m.workspace(study)?.favorites.map(\.id) == [s1, b] && m.workspace(home)?.favorites.map(\.id) == [c, a] && m.location(of: b) == .favorite, "move sends a favorite to the end of another workspace's tiles")
    try! m.move(b, to: study)
    check(m.workspace(study)?.favorites.map(\.id) == [s1, b], "moving to the workspace that already owns it is a no-op")
    do { try m.move(b, to: UUID()); check(false, "unknown") } catch { check(error as? ModelError == .unknownWorkspace, "moving to an unknown workspace is refused") }

    // Remove: unfavorite lands in the owning workspace, not the current one.
    try! m.selectWorkspace(home)
    try! m.unfavorite(s1, url: "https://s1.test/live")
    check(m.workspace(study)?.tabs.first?.id == s1 && m.workspace(study)?.tabs.first?.url == "https://s1.test/live" && m.workspace(home)?.tabs.contains { $0.id == s1 } == false,
          "removing a favorite returns it to its own workspace's tabs, showing the live address")

    // The cap is per workspace: one workspace being full does not block the other.
    var cap = twoSpaces()
    for i in 0..<BrowserModel.maxFavorites { addFavorite(&cap.model, "https://h\(i).test/", in: cap.home) }
    let extra = addFavorite(&cap.model, "https://study.test/", in: cap.study)
    check(cap.model.workspace(cap.home)?.favorites.count == BrowserModel.maxFavorites && cap.model.workspace(cap.study)?.favorites.count == 1, "each workspace holds its own full set")
    let snapshot = cap.model
    do { try cap.model.move(extra, to: cap.home); check(false, "full") } catch { if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "cap error type") } }
    check(cap.model == snapshot, "a refused move leaves the tile where it was")
    let tab = TabRecord(id: UUID(), url: "https://one-too-many.test/", title: "", lastActiveAt: base)
    try! cap.model.selectWorkspace(cap.home); try! cap.model.addTab(tab, select: false)
    do { try cap.model.favorite(tab.id, url: "https://one-too-many.test/"); check(false, "full favorite") } catch { if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "cap error type") } }
    let first = cap.model.workspace(cap.home)!.favorites[0].id
    try! cap.model.place(first, to: .favorites(workspace: cap.home, before: nil))
    check(cap.model.workspace(cap.home)?.favorites.last?.id == first, "reordering inside a full workspace is allowed")

    // Palette and actions use the same ownership.
    var p = twoSpaces()
    let pa = addFavorite(&p.model, "https://pal-a.test/", in: p.home), pb = addFavorite(&p.model, "https://pal-b.test/", in: p.study)
    _ = p.model.select(pa)
    let ctx = ActionContext(model: p.model, selectedURL: "https://pal-a.test/", selectedIsBlank: false, canGoBack: false, canGoForward: false, isLoading: false,
                            autoArchive: .off, hasUI: false, canAddSplit: false, hasSplit: false, assistantEnabled: false, tidyEnabled: false, canUndoTidy: false,
                            splitDocument: SplitDocument())
    check(BrowserAction.moveTab(to: p.study).isEnabled(in: ctx) && !BrowserAction.moveTab(to: p.home).isEnabled(in: ctx), "Move Tab is offered for a favorite, to other workspaces only")
    let results = Palette.results(for: "pal", sources: PaletteSources(context: ctx, history: [], searchEngine: .google))
    let favs = results.filter { $0.kind == .favorite }
    check(favs.first?.action == .selectTab(pa) && favs.contains { $0.action == .selectTab(pb) && $0.subtitle.hasPrefix("Study") }, "the palette lists the current workspace's tiles first and names the other workspace")
}

// MARK: Workspace deletion

private func deletion() {
    // Moving the tabs also moves the favorites, with identity, order and live selection intact.
    var (m, home, study) = twoSpaces()
    let h1 = addFavorite(&m, "https://h1.test/", in: home), s1 = addFavorite(&m, "https://s1.test/", in: study), s2 = addFavorite(&m, "https://s2.test/", in: study)
    try! m.selectWorkspace(study); _ = m.select(s2)
    let removed = try! m.deleteWorkspace(study, .moveTabs(to: home))
    check(removed.isEmpty && m.workspace(home)?.favorites.map(\.id) == [h1, s1, s2], "moveTabs appends the deleted workspace's favorites")
    check(m.selectedWorkspaceID == home && m.favoriteOwner(of: s2) == home && m.workspace(home)?.selectedID != nil, "selection lands in the target workspace")
    check(m.workspace(home)?.selectedID.map { m.workspace(home)!.selectableIDs.contains($0) } == true, "…on something it owns")

    // Closing archives them (restorable) and reports them as gone, so live pages are released.
    var c = twoSpaces()
    let k1 = addFavorite(&c.model, "https://k1.test/", in: c.study)
    try! c.model.addTab(TabRecord(id: UUID(), url: nil, title: "blank", lastActiveAt: base), select: false)
    let gone = Set(try! c.model.deleteWorkspace(c.study, .closeTabs, now: base))
    check(gone == [k1] && c.model.favorites.isEmpty && c.model.archive.map(\.id) == [k1] && c.model.archive[0].reason == .spaceDeleted && c.model.archive[0].workspaceID == c.study,
          "closeTabs archives favorites as workspace-deleted and reports them")
    check(c.model.location(of: k1) == .archived, "an archived favorite is only an archive entry now")
    let outcome = try! c.model.restore(k1, into: c.home)
    check(outcome.workspaceID == c.home && c.model.location(of: k1) == .regular(workspace: c.home), "an archived favorite comes back as an ordinary tab")

    // A move that would overflow the target's favorites is refused whole.
    var full = twoSpaces()
    for i in 0..<BrowserModel.maxFavorites { addFavorite(&full.model, "https://f\(i).test/", in: full.home) }
    addFavorite(&full.model, "https://extra.test/", in: full.study)
    let before = full.model
    do { _ = try full.model.deleteWorkspace(full.study, .moveTabs(to: full.home)); check(false, "overflow") } catch { if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "cap error type") } }
    check(full.model == before, "a refused deletion changes nothing: the workspace, its favorites and the selection stay")
    _ = try? full.model.deleteWorkspace(full.study, .closeTabs, now: base)
    check(full.model.archive.count == 1 && full.model.workspace(full.home)?.favorites.count == BrowserModel.maxFavorites, "closing instead always works and loses nothing")
}

// MARK: Sanitizing

private func sanitizing() {
    let shared = UUID()
    let ws = Workspace(id: UUID(), name: "W", icon: nil, color: .blue, selectedID: nil, pinTree: [],
                       tabs: [TabRecord(id: shared, url: "https://tab.test/", title: "Tab")],
                       favorites: [SavedPage(id: shared, url: "https://user:pw@fav.test/p?q=1#f", title: "F\u{0007}av", customTitle: "  "),
                                   SavedPage(id: UUID(), url: "javascript:alert(1)", title: "bad", customTitle: nil),
                                   SavedPage(id: UUID(), url: "https://ok.test/", title: "ok", customTitle: " Named ")])
    let other = Workspace(id: UUID(), name: "O", icon: nil, color: .teal, selectedID: nil, pinTree: [], tabs: [],
                          favorites: [SavedPage(id: shared, url: "https://dup.test/", title: "Dup", customTitle: nil)])
    let clean = BrowserModel(selectedWorkspaceID: ws.id, workspaces: [ws, other]).sanitized()
    check(clean.workspaces[0].favorites.map(\.url) == ["https://fav.test/p?q=1#f", "https://ok.test/"], "unusable favorites are dropped, credentials stripped, query and fragment kept")
    check(clean.workspaces[0].favorites[0].title == "Fav" && clean.workspaces[0].favorites[0].customTitle == nil && clean.workspaces[0].favorites[1].customTitle == "Named", "titles cleaned, blank custom names cleared")
    check(clean.workspaces[0].tabs[0].id == shared && clean.workspaces[0].favorites[0].id != shared && clean.workspaces[1].favorites[0].id != shared, "an ID held by a tab keeps its owner; colliding favorites keep their pages under fresh IDs")
    check(Set(clean.allTabIDs).count == clean.allTabIDs.count && clean.favorites.count == 3, "identities are unique across workspaces and nothing usable is lost")
    check(clean.sanitized() == clean, "sanitizing is idempotent")
}

// MARK: Persistence and migration

private func persistenceAndMigration(root: URL) {
    // Version 4 round trip.
    let dir = freshDirectory(root, "fav-v4")
    var (m, home, study) = twoSpaces()
    let a = addFavorite(&m, "https://a.test/?x=1", in: home), b = addFavorite(&m, "https://b.test/", in: study)
    try! m.rename(b, to: "Mine")
    let store = SessionStore(directory: dir)
    _ = try? store.save(m)
    if case .restored(let back) = SessionStore(directory: dir).load() {
        check(back == m.sanitized() && back.version == BrowserModel.currentVersion, "per-workspace favorites round-trip exactly in the current format")
        check(back.workspace(home)?.favorites.map(\.id) == [a] && back.workspace(study)?.favorites.first?.customTitle == "Mine", "each workspace gets back its own tiles")
    } else { check(false, "current-format session should restore") }
    check(files(in: dir) == ["session.json"], "a normal save makes no backup")
    // A version 3 file: one global list shown everywhere.
    let h = "00000000-0000-0000-0000-0000000000A1", s = "00000000-0000-0000-0000-0000000000A2", z = "00000000-0000-0000-0000-0000000000A3"
    let f1 = "00000000-0000-0000-0000-0000000000F1", f2 = "00000000-0000-0000-0000-0000000000F2", t1 = "00000000-0000-0000-0000-0000000000B1"
    let v3 = """
    {
      "archive" : [],
      "favorites" : [
        { "customTitle" : "Mail", "id" : "\(f1)", "title" : "Inbox", "url" : "https://mail.test/?u=1" },
        { "id" : "\(f2)", "title" : "Docs", "url" : "https://docs.test/a#b" }
      ],
      "selectedWorkspaceID" : "\(s)",
      "version" : 3,
      "workspaces" : [
        { "color" : "blue", "id" : "\(h)", "name" : "Home", "pinned" : [], "selectedID" : "\(f1)", "tabs" : [ { "id" : "\(t1)", "lastActiveAt" : 700000000, "title" : "T", "url" : "https://t.test/" } ] },
        { "color" : "teal", "id" : "\(s)", "name" : "Study", "pinned" : [], "selectedID" : "\(f2)", "tabs" : [] },
        { "color" : "green", "id" : "\(z)", "name" : "Empty", "pinned" : [], "tabs" : [] }
      ]
    }
    """
    let d3 = freshDirectory(root, "fav-v3")
    let s3 = SessionStore(directory: d3)
    write(v3, to: s3.fileURL)
    let original = Data(v3.utf8)
    guard case .migrated(let up, let from) = s3.load() else { check(false, "a valid v3 file must migrate"); return }
    check(from == 3 && bytes(s3.fileURL) == original && files(in: d3) == ["session.json"], "loading a v3 file reports its version and writes nothing")
    check(up.version == BrowserModel.currentVersion && up.workspaces.map(\.name) == ["Home", "Study", "Empty"], "workspaces carry over in order")
    check(up.workspaces.allSatisfy { $0.favorites.map(\.url) == ["https://mail.test/?u=1", "https://docs.test/a#b"] }, "every workspace shows exactly the favorites it showed before, in the same order")
    check(up.workspaces.allSatisfy { $0.favorites.map(\.title) == ["Inbox", "Docs"] && $0.favorites.first?.customTitle == "Mail" }, "titles and custom names carry over to each copy")
    check(up.workspace(UUID(uuidString: s)!)?.favorites.map(\.id.uuidString) == [f1, f2], "the workspace that was current keeps the original identities")
    check(Set(up.allTabIDs).count == up.allTabIDs.count && up.favorites.count == 6, "every copy has its own identity: 2 favorites × 3 workspaces")
    let homeCopy = up.workspace(UUID(uuidString: h)!)!
    check(homeCopy.favorites[0].id == FavoriteSeed.derivedID(of: UUID(uuidString: f1)!, in: UUID(uuidString: h)!) && homeCopy.favorites[0].id.uuidString != f1,
          "other workspaces get a stable derived identity")
    check(homeCopy.selectedID == homeCopy.favorites[0].id && up.workspace(UUID(uuidString: s)!)?.selectedID?.uuidString == f2, "a workspace that had a favorite selected keeps it, on its own copy")
    check(up.workspace(UUID(uuidString: z)!)?.selectedID == nil || up.workspace(UUID(uuidString: z)!)!.selectableIDs.contains(up.workspace(UUID(uuidString: z)!)!.selectedID!), "an unselected workspace stays valid")
    check(up.workspaces[0].tabs.map(\.id.uuidString) == [t1] && up.workspaces[0].tabs[0].lastActiveAt == Date(timeIntervalSinceReferenceDate: 700000000), "tabs and their activity clocks are untouched")
    if case .migrated(let again, _) = SessionStore(directory: d3).load() { check(again == up, "migrating twice before a save gives identical identities") } else { check(false, "second load should also migrate") }

    do {
        let report = try s3.save(up)
        let backup = d3.appendingPathComponent(SessionStore.v3BackupName)
        check(report.preservedOriginal == backup && bytes(backup) == original, "the first write keeps the exact v3 bytes as session.v3.backup.json")
        if case .restored(let back) = SessionStore(directory: d3).load() { check(back == up, "the upgraded file reloads as the migrated model") } else { check(false, "upgraded file should restore") }
        _ = try s3.save(up); _ = try s3.save(up)
        check(files(in: d3) == ["session.json", SessionStore.v3BackupName], "later saves make no more backups: \(files(in: d3))")
    } catch { check(false, "migrated save failed: \(error)") }

    // An existing backup is never replaced.
    let d3b = freshDirectory(root, "fav-v3-stale")
    write("older backup", to: d3b.appendingPathComponent(SessionStore.v3BackupName))
    write(v3, to: d3b.appendingPathComponent("session.json"))
    let s3b = SessionStore(directory: d3b)
    if case .migrated(let mm, _) = s3b.load() { _ = try? s3b.save(mm) }
    check(bytes(d3b.appendingPathComponent(SessionStore.v3BackupName)) == Data("older backup".utf8) && bytes(d3b.appendingPathComponent("session.v3.backup-2.json")) == original, "a stale backup is kept and the new one gets its own name")

    // A v3 file with a malformed favorite is unreadable and preserved, not half-migrated.
    let broken = #"{"version":3,"selectedWorkspaceID":"00000000-0000-0000-0000-000000000001","favorites":[{"id":"nope"}],"archive":[],"workspaces":[]}"#
    let d3c = freshDirectory(root, "fav-v3-bad")
    let s3c = SessionStore(directory: d3c)
    write(broken, to: s3c.fileURL)
    if case .unreadable(let why) = s3c.load() { check(why.contains("version 3"), "malformed v3 data is unreadable (\(why))") } else { check(false, "malformed v3 should be unreadable") }
    check(bytes(s3c.fileURL) == Data(broken.utf8), "…and left untouched by loading")
    let kept = (try? s3c.save(BrowserModel.fresh()))?.preservedOriginal
    check(kept.flatMap(bytes) == Data(broken.utf8), "…and preserved before anything replaces it")

    // A v3 file with no workspaces still keeps its favorites.
    let noSpaces = #"{"version":3,"selectedWorkspaceID":"00000000-0000-0000-0000-000000000001","favorites":[{"id":"00000000-0000-0000-0000-0000000000F9","title":"Kept","url":"https://kept.test/"}],"archive":[],"workspaces":[]}"#
    let d3d = freshDirectory(root, "fav-v3-nospaces")
    write(noSpaces, to: d3d.appendingPathComponent("session.json"))
    if case .migrated(let kept, _) = SessionStore(directory: d3d).load() { check(kept.favorites.map(\.url) == ["https://kept.test/"], "favorites survive even a file with no workspaces") } else { check(false, "should migrate") }

    // Version 2 shares the same rule.
    let v2 = #"{"version":2,"selectedWorkspaceID":"\#(h)","favorites":[{"id":"\#(f1)","title":"Inbox","url":"https://mail.test/"}],"workspaces":[{"id":"\#(h)","name":"Home","color":"blue","pinned":[],"tabs":[]},{"id":"\#(s)","name":"Study","color":"teal","pinned":[],"tabs":[]}]}"#
    let d2 = freshDirectory(root, "fav-v2")
    write(v2, to: d2.appendingPathComponent("session.json"))
    if case .migrated(let m2, let v) = SessionStore(directory: d2).load() {
        check(v == 2 && m2.workspaces.allSatisfy { $0.favorites.map(\.url) == ["https://mail.test/"] } && m2.workspaces[0].favorites[0].id.uuidString == f1 && m2.workspaces[1].favorites[0].id.uuidString != f1,
              "a v2 global list is seeded the same way")
    } else { check(false, "v2 should migrate") }

    // Newer-than-known versions are still preserved, not read.
    check({ () -> Bool in
        let d = freshDirectory(root, "fav-v5"); let st = SessionStore(directory: d)
        write(#"{"version":5}"#, to: st.fileURL)
        if case .unreadable = st.load() { return true }; return false
    }(), "a newer version is unreadable rather than guessed")
}

// MARK: Live state
