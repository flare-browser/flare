import AppKit
import Foundation
import SQLite3
import WebKit

@MainActor
func runBrowserCompatibilityTests(root: URL) {
    let home = freshDirectory(root, "import-profiles")
    let bookmarks = #"{"roots":{"bookmark_bar":{"children":[{"type":"url","name":"Profile page","url":"https://profile.example/?q=1#part"}]}}}"#
    for source in [ImportSource.chrome, .brave] {
        let base = source.chromiumProfile(home: home)!.deletingLastPathComponent()
        let normal = freshDirectory(base, "Default"), work = freshDirectory(base, "Profile 2")
        write(bookmarks, to: normal.appendingPathComponent("Bookmarks")); write(bookmarks, to: work.appendingPathComponent("Bookmarks"))
        write(#"{"profile":{"info_cache":{"Default":{"name":"Personal"},"Profile 2":{"name":"Work"},"../../escape":{"name":"Escape"}}}}"#, to: base.appendingPathComponent("Local State"))
        let profiles = BrowserImportProfiles.discover(source, home: home)
        check(profiles.map(\.name) == ["Personal", "Work"], "\(source) discovers named browser profiles without accepting traversal metadata")
        check(profiles.map(\.id).count == Set(profiles.map(\.id)).count, "profile identities are independent of display names")
        guard let selected = profiles.last else { continue }
        let preview = BrowserImporter.preview(selected)
        check(preview.problems.isEmpty && preview.spaces.first?.pageCount == 1, "\(source) selected profile produces a bookmark preview")
        check(preview.label?.contains("Work") == true, "the preview identifies the chosen browser profile")
        check(preview.spaces.first?.pinned.first?.pageCount == 1, "Chromium folder structure is retained")
    }
    let favorites = ImportedSpace(name: "Many", favorites: (0..<40).map { .page(title: "Saved \($0)", url: "https://saved\($0).example/") })
    let (bounded, skipped) = ImportBuilder.workspace(from: favorites, color: .blue)
    check(bounded.favorites.count == BrowserModel.maxFavorites && skipped == 40 - BrowserModel.maxFavorites, "favorite imports use the actual favorite cap and report each omission")
    let model = BrowserModel(selectedWorkspaceID: bounded.id, workspaces: [bounded])
    check(model.sanitized().favorites.count == bounded.favorites.count, "no imported favorite disappears during the next save")

    let invalid = ImportedSpace(name: "Invalid", pinned: [.page(title: "Not a page", url: "javascript:alert(1)")])
    let valid = ImportedSpace(name: "Valid", pinned: [.page(title: "Page", url: "https://valid.example/")])
    let nearCapacity = ImportBuilder.plan([invalid, valid, valid], existing: BrowserModel.maxWorkspaces - 1)
    check(nearCapacity.workspaces.count == 1 && nearCapacity.skipped == 2 && nearCapacity.spaceLimitReached, "preview and commit share a capacity plan; invalid Spaces do not consume a slot")
    check(!PortableData.includes(ExtensionCatalog.fileName), "portable data excludes executable extension authorization")
    let html = """
    <!DOCTYPE NETSCAPE-Bookmark-file-1><TITLE>Bookmarks</TITLE>
    <DL><p><DT><H3>Work &amp; Play</H3><DL><p>
    <DT><A ADD_DATE='123' HREF='https://example.com/?a=1&amp;b=2#part'>Caf&#233; &quot;Docs&quot;</A>
    <DT><A HREF=https://bare.example/>Bare</A>
    <!-- <A HREF='https://comment.example/'>Ignored</A> -->
    <SCRIPT>"<A HREF='https://script.example/'>Ignored</A>"</SCRIPT>
    </DL><p></DL><p>
    """
    guard case .success(let nodes) = BookmarkFile.html(Data(html.utf8)) else { return check(false, "bookmark HTML parses") }
    check(nodes == [.folder(name: "Work & Play", children: [.page(title: "Café \"Docs\"", url: "https://example.com/?a=1&b=2#part"), .page(title: "Bare", url: "https://bare.example/")])], "bookmark HTML handles entities, folder order, attributes and inert scripts/comments")
    let input = freshDirectory(root, "bookmark-files").appendingPathComponent("Brave Bookmarks.html")
    write(html, to: input)
    let preview = BrowserImporter.previewFile(input)
    check(preview.spaces.first?.pinned == nodes && preview.history.isEmpty && preview.label == input.lastPathComponent, "file imports go through the same preview and never invent history")
    let (imported, skippedPages) = ImportBuilder.workspace(from: preview.spaces[0], color: .blue)
    check(skippedPages == 0 && imported.pinTree.count == 1, "HTML file import builds a separate Space from every page")
    let exported = BookmarksHTML.render([imported])
    guard case .success(let again) = BookmarkFile.html(Data(exported.utf8)) else { return check(false, "exported bookmark HTML parses again") }
    check(ImportBuilder.flatten(again).contains(.page(title: "Café \"Docs\"", url: "https://example.com/?a=1&b=2#part")), "import/export round-trip preserves titles, queries and fragments")
    var unsafe = imported
    unsafe.tabs.append(TabRecord(id: UUID(), url: "https://user:secret@example.com/?q=1#part", title: "Private URL"))
    unsafe.tabs.append(TabRecord(id: UUID(), url: "javascript:alert(1)", title: "Unsafe"))
    let safe = BookmarksHTML.render([unsafe])
    check(!safe.contains("user:secret") && !safe.contains("javascript:") && safe.contains("https://example.com/?q=1#part"), "bookmark export strips credentials and refuses non-web addresses")
    for bad in ["not bookmarks", "<DL><DT><H3>Missing close</H3><DL><A HREF='https://a.example/'>A</A>", "<DL><A HREF='x'>"] {
        if case .failure = BookmarkFile.html(Data(bad.utf8)) { check(true, "incomplete bookmark input is refused") }
        else { check(false, "incomplete bookmark input is refused") }
    }
    if case .failure = BookmarkFile.html(Data(repeating: 65, count: BookmarkFile.maxBytes + 1)) { check(true, "oversized bookmark input is refused") }
    else { check(false, "oversized bookmark input is refused") }
    check(BrowserImporter.previewFile(input.deletingLastPathComponent().appendingPathComponent("missing")).problems.count == 1, "a missing selected file reports its error")

    // WAL stays open: a byte-copy of just History would miss this committed row.
    let database = root.appendingPathComponent("wal-history.sqlite")
    var db: OpaquePointer?
    sqlite3_open(database.path, &db)
    defer { sqlite3_close(db) }
    sqlite3_exec(db, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0; CREATE TABLE urls(url TEXT,title TEXT,last_visit_time INTEGER,visit_count INTEGER,hidden INTEGER); INSERT INTO urls VALUES('https://wal.example/','Committed',13344473600000000,2,0);", nil, nil, nil)
    let before = bytes(database), walBefore = bytes(URL(fileURLWithPath: database.path + "-wal"))
    if case .success(let history) = BrowserImporter.readHistory(.brave, database) {
        check(history.count == 1 && history.first?.title == "Committed", "history snapshots include committed WAL data while the source browser is open")
    } else { check(false, "history snapshots include committed WAL data") }
    check(bytes(database) == before && bytes(URL(fileURLWithPath: database.path + "-wal")) == walBefore, "history import does not change the source database or WAL bytes")
    if case .failure = BrowserImporter.rows(database, query: "SELECT invalid FROM urls", columns: 1) { check(true, "invalid database schemas report a failure") }
    else { check(false, "invalid database schemas report a failure") }
    arcImportTests(root: root)
    browserDetectionTests(root: root)
}

private func arcImportTests(root: URL) {
    let home = freshDirectory(root, "import-arc")
    let arc = ImportSource.arc.dataFolder(home: home)
    try? FileManager.default.createDirectory(at: arc.appendingPathComponent("User Data/Default"), withIntermediateDirectories: true)
    let sidebar = #"""
    {"sidebar":{"containers":[{"global":{}},{
      "spaces":["s1",{"id":"s1","title":"School","customInfo":{"iconType":{"emoji_v2":"🎓"}},"containerIDs":["pinned","p1","unpinned","u1"]},
                "s2",{"id":"s2","title":"Work","customInfo":{"iconType":{"emoji":128188}},"containerIDs":["unpinned","u2","pinned","p2"]}],
      "items":["p1",{"id":"p1","childrenIds":["l1","t1"],"data":{"itemContainer":{}}},
               "l1",{"id":"l1","parentID":"p1","title":"Reading","childrenIds":["t2","l1"],"data":{"list":{}}},
               "t1",{"id":"t1","parentID":"p1","title":null,"childrenIds":[],"data":{"tab":{"savedURL":"https://pinned.example/","savedTitle":"Pinned"}}},
               "t2",{"id":"t2","parentID":"l1","title":"Renamed","data":{"tab":{"savedURL":"https://list.example/","savedTitle":"Original"}}},
               "u1",{"id":"u1","data":{"itemContainer":{}}},
               "t3",{"id":"t3","parentID":"u1","data":{"tab":{"savedURL":"https://open.example/","savedTitle":"Open"}}},
               "t4",{"id":"t4","parentID":"u2","data":{"tab":{"savedURL":"https://work.example/","savedTitle":"Work tab"}}},
               "f1",{"id":"f1","childrenIds":["t5","t6"],"data":{"itemContainer":{}}},
               "t5",{"id":"t5","parentID":"f1","data":{"tab":{"savedURL":"https://mail.example/","savedTitle":"Mail"}}},
               "t6",{"id":"t6","parentID":"f1","data":{"tab":{"savedTitle":"No address"}}}],
      "topAppsContainerIDs":[{"default":true},"f1"]}]}}
    """#
    write(sidebar, to: arc.appendingPathComponent("StorableSidebar.json"))
    var db: OpaquePointer?
    sqlite3_open(arc.appendingPathComponent("User Data/Default/History").path, &db)
    sqlite3_exec(db, "CREATE TABLE urls(url TEXT,title TEXT,last_visit_time INTEGER,visit_count INTEGER,hidden INTEGER); INSERT INTO urls VALUES('https://visited.example/','Visited',13344473600000000,3,0);", nil, nil, nil)
    sqlite3_close(db)

    check(ImportSource.allCases.first == .arc && ImportSource.arc.displayName == "Arc", "Arc is listed first")
    let profiles = BrowserImportProfiles.discover(.arc, home: home)
    check(profiles.count == 1, "Arc is discovered from its sidebar file")
    guard let profile = profiles.first else { return }
    let preview = BrowserImporter.preview(profile)
    check(preview.problems.isEmpty, "Arc previews without problems: \(preview.problems)")
    check(preview.spaces.map(\.name) == ["School", "Work"] && preview.spaces.map(\.icon) == ["🎓", "💼"], "each Arc Space keeps its name and emoji")
    let school = preview.spaces.first
    check(school?.pinned == [.folder(name: "Reading", children: [.page(title: "Renamed", url: "https://list.example/")]), .page(title: "Pinned", url: "https://pinned.example/")],
          "Arc pinned tabs keep their order, lists become folders and renamed tabs keep their names")
    check(school?.tabs == [.page(title: "Open", url: "https://open.example/")], "Arc unpinned tabs become the Space's tabs (found through parentID)")
    check(school?.favorites == [.page(title: "Mail", url: "https://mail.example/")] && preview.spaces.last?.favorites.isEmpty == true, "Arc Favorites go on the first Space only")
    check(preview.spaces.last?.tabs.count == 1, "a second Arc Space has its own tabs")
    check(preview.history.map(\.url) == ["https://visited.example/"], "Arc history is read with the Chromium reader")
    check(BrowserImporter.detected(home: home).first { $0.source == .arc }?.bookmarks == 5, "the detected row counts Arc's pages")
    for bad in ["{}", #"{"sidebar":{"containers":{}}}"#, "not json"] {
        if case .failure = ArcSidebar.parse(Data(bad.utf8)) { check(true, "a malformed Arc sidebar is refused") }
        else { check(false, "a malformed Arc sidebar is refused") }
    }
    if case .success(let only) = ArcSidebar.parse(Data(#"{"sidebar":{"containers":[{"spaces":[],"items":[{"id":"f","childrenIds":["x"]},{"id":"x","data":{"tab":{"savedURL":"https://fav.example/"}}}],"topAppsContainerIDs":["f"]}]}}"#.utf8)) {
        check(only.count == 1 && only.first?.favorites.count == 1, "Arc Favorites without any Space still import")
    } else { check(false, "Arc Favorites without any Space still import") }
}

private func browserDetectionTests(root: URL) {
    // Without Full Disk Access macOS refuses to list another browser's folder; the browser is still listed with a hint.
    let home = freshDirectory(root, "import-denied")
    let chrome = ImportSource.chrome.dataFolder(home: home)
    try? FileManager.default.createDirectory(at: chrome.appendingPathComponent("Default"), withIntermediateDirectories: true)
    write(#"{"roots":{}}"#, to: chrome.appendingPathComponent("Default/Bookmarks"))
    chmod(chrome.path, 0o000)
    defer { chmod(chrome.path, 0o700) }
    let profiles = BrowserImportProfiles.discover(.chrome, home: home, installed: false)
    check(profiles.map(\.name) == ["Default"], "Chrome is listed when its data folder exists but cannot be read")
    if let profile = profiles.first {
        let preview = BrowserImporter.preview(profile)
        check(preview.spaces.isEmpty && preview.problems.contains { $0.contains(BrowserImporter.accessHint) && $0.contains("Google Chrome") }, "the Chrome preview explains Full Disk Access: \(preview.problems)")
    }
    check(BrowserImporter.detected(home: home).first { $0.source == .chrome }?.note == BrowserImporter.accessNote, "the detected Chrome row says it needs Full Disk Access")

    let installedHome = freshDirectory(root, "import-installed")
    try? FileManager.default.createDirectory(at: ImportSource.edge.dataFolder(home: installedHome), withIntermediateDirectories: true)
    check(BrowserImportProfiles.discover(.edge, home: installedHome, installed: false).isEmpty, "a readable, empty data folder alone does not list a browser")
    check(BrowserImportProfiles.discover(.edge, home: installedHome, installed: true).count == 1, "an installed browser with a data folder is listed")
    check(BrowserImportProfiles.discover(.vivaldi, home: installedHome, installed: true).isEmpty, "an installed browser without a data folder is not listed")
    let apps = freshDirectory(installedHome, "Applications")
    try? FileManager.default.createDirectory(at: apps.appendingPathComponent("Microsoft Edge.app"), withIntermediateDirectories: true)
    check(ImportSource.edge.isInstalled(home: installedHome, folders: [apps]) && !ImportSource.chrome.isInstalled(home: installedHome, folders: [apps]), "installed browsers are found by their app bundle")
}
