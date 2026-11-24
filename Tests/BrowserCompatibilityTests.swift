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
}
