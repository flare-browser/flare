import Foundation
import SQLite3

// Migrating to Flare: the Flare import mapping, the wider browser discovery (Opera, Chromium, several
// profiles, Firefox-family profiles, Safari without Full Disk Access), and the import summary. Every fixture is synthetic
// and lives in a temporary home folder; nothing reads a real browser profile.

func runBrowserMigrationTests(root: URL) {
    builderTests()
    discoveryTests(root: root)
    firefoxTests(root: root)
    safariAccessTests(root: root)
}

// MARK: Mapping into Flare

private func builderTests() {
    let page = { (url: String) in ImportedNode.page(title: "T", url: url) }
    let alphaSpace = ImportedSpace(name: "Work Alpha", icon: "🔬", pinned: [page("https://one.example/"), .folder(name: "Docs", children: [page("https://two.example/")])],
                                   tabs: [page("https://five.example/")], favorites: [page("https://six.example/")])
    let spaces = [alphaSpace, ImportedSpace(name: "Beta", pinned: [page("https://seven.example/")]), ImportedSpace(name: "Empty")]
    let plan = ImportBuilder.plan(spaces, existing: 0)
    check(plan.workspaces.count == 2, "a Space without pages is not created")
    let alpha = plan.workspaces[0]
    check(alpha.icon == "🔬" && alpha.favorites.count == 1 && alpha.tabs.count == 1 && alpha.pinnedPages.count == 2, "the Space keeps icon, Favorites, Today tabs and pinned pages")

    // Additive and deduplicated: existing names are never reused or replaced.
    let twice = ImportBuilder.plan(spaces + [ImportedSpace(name: "work alpha", pinned: [.page(title: "x", url: "https://x.example/")])], existing: 3, existingNames: ["Beta"])
    check(twice.workspaces.map(\.name) == ["Work Alpha", "Beta 2", "work alpha 2"], "names are made unique against existing Spaces and each other: \(twice.workspaces.map(\.name))")
    let long = String(repeating: "n", count: SessionSanitizer.maxNameLength)
    var taken: Set<String> = [long]
    check(ImportBuilder.uniqueName(long, taken: &taken).count <= SessionSanitizer.maxNameLength, "a deduplicated name stays within the name limit")
    let full = ImportBuilder.plan(spaces, existing: BrowserModel.maxWorkspaces)
    check(full.workspaces.isEmpty && full.spaceLimitReached, "nothing is imported over the Space limit")
    let hostile = ImportBuilder.plan([ImportedSpace(name: "H", pinned: [.page(title: "j", url: "javascript:alert(1)"), .page(title: "f", url: "file:///etc/hosts")])], existing: 0)
    check(hostile.workspaces.isEmpty && hostile.skipped == 2, "non-web addresses are not imported and are counted")
}

// MARK: Discovery

private func makeHome(_ root: URL, _ name: String) -> URL {
    let home = root.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.removeItem(at: home)
    try? FileManager.default.createDirectory(at: home.appendingPathComponent("Library/Application Support", isDirectory: true), withIntermediateDirectories: true)
    return home
}

private func support(_ home: URL, _ path: String) -> URL {
    let dir = home.appendingPathComponent("Library/Application Support/" + path, isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func chromiumBookmarks(_ urls: [String]) -> String {
    let children = urls.map { "{\"type\":\"url\",\"name\":\"N\",\"url\":\"\($0)\"}" }.joined(separator: ",")
    return "{\"roots\":{\"bookmark_bar\":{\"children\":[\(children)]}}}"
}

private func discoveryTests(root: URL) {
    let home = makeHome(root, "migrate-home")
    write(chromiumBookmarks(["https://op.example/"]), to: support(home, "com.operasoftware.Opera").appendingPathComponent("Bookmarks"))
    write(chromiumBookmarks(["https://gx.example/", "https://gx2.example/"]), to: support(home, "com.operasoftware.OperaGX").appendingPathComponent("Bookmarks"))
    let chromium = support(home, "Chromium")
    write(chromiumBookmarks(["https://c1.example/"]), to: support(home, "Chromium/Default").appendingPathComponent("Bookmarks"))
    write(chromiumBookmarks(["https://c2.example/"]), to: support(home, "Chromium/Profile 1").appendingPathComponent("Bookmarks"))
    write("{\"profile\":{\"info_cache\":{\"Profile 1\":{\"name\":\"Side\"}}}}", to: chromium.appendingPathComponent("Local State"))
    write(chromiumBookmarks(["https://b.example/"]), to: support(home, "BraveSoftware/Brave-Browser/Default").appendingPathComponent("Bookmarks"))
    write(chromiumBookmarks(["https://e.example/"]), to: support(home, "Microsoft Edge/Default").appendingPathComponent("Bookmarks"))
    write(chromiumBookmarks(["https://v.example/"]), to: support(home, "Vivaldi/Default").appendingPathComponent("Bookmarks"))
    // A symlinked profile folder is not followed.
    let outside = makeHome(root, "migrate-outside")
    try? FileManager.default.createSymbolicLink(at: chromium.appendingPathComponent("Profile 2"), withDestinationURL: outside)

    let opera = BrowserImportProfiles.discover(.opera, home: home)
    check(opera.count == 1 && opera[0].directory.lastPathComponent == "com.operasoftware.Opera", "Opera's single profile is its support folder")
    let operaPreview = BrowserImporter.preview(opera[0], includeHistory: false)
    check(operaPreview.spaces.first?.name == "Opera Bookmarks" && operaPreview.spaces.first?.pageCount == 1, "Opera bookmarks import as a Space")
    check(BrowserImportProfiles.discover(.operaGX, home: home).count == 1, "Opera GX is discovered")
    let profiles = BrowserImportProfiles.discover(.chromium, home: home)
    check(profiles.map(\.name) == ["Default", "Side"], "Chromium lists every profile with its Local State name: \(profiles.map(\.name))")
    for source in [ImportSource.brave, .edge, .vivaldi] { check(BrowserImportProfiles.discover(source, home: home).count == 1, "\(source.displayName) is discovered under its own folder") }
    check(BrowserImportProfiles.discover(.chrome, home: home).isEmpty && BrowserImportProfiles.discover(.safari, home: home).isEmpty
          && BrowserImportProfiles.discover(.firefox, home: home).isEmpty, "browsers that are not installed are not listed")

    let rows = BrowserImporter.detected(home: home)
    check(rows.first(where: { $0.source == .operaGX })?.detail == "1 profile · 2 bookmarks", "a detected browser shows its profile and bookmark counts")
    check(rows.first(where: { $0.source == .chromium })?.detail == "2 profiles · 2 bookmarks", "counts add up over profiles")
}

private func firefoxTests(root: URL) {
    let home = makeHome(root, "migrate-firefox")
    let profile = support(home, "Firefox/Profiles/k3j2.default-release")
    let places = profile.appendingPathComponent("places.sqlite")
    var db: OpaquePointer?
    guard sqlite3_open(places.path, &db) == SQLITE_OK, let db else { return check(false, "create synthetic places.sqlite") }
    defer { sqlite3_close(db) }
    let sql = """
    PRAGMA journal_mode=WAL;
    CREATE TABLE moz_places (id INTEGER PRIMARY KEY, url TEXT, title TEXT, last_visit_date INTEGER, visit_count INTEGER, hidden INTEGER DEFAULT 0);
    CREATE TABLE moz_bookmarks (id INTEGER PRIMARY KEY, parent INTEGER, type INTEGER, title TEXT, fk INTEGER, position INTEGER);
    INSERT INTO moz_places VALUES (1, 'https://ff.example/', 'FF', 1700000000000000, 3, 0);
    INSERT INTO moz_bookmarks VALUES (1, 0, 2, 'root', NULL, 0), (2, 1, 2, 'Menu', NULL, 0), (3, 2, 1, 'FF', 1, 0);
    """
    check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK, "fill synthetic places.sqlite")
    // The writer stays open (a running Firefox): the importer snapshots through SQLite instead of copying files.
    let found = BrowserImportProfiles.discover(.firefox, home: home)
    check(found.count == 1 && found[0].name == "default-release", "a Firefox profile is named without its random prefix")
    let preview = BrowserImporter.preview(found[0])
    check(preview.spaces.first?.pageCount == 1 && preview.history.count == 1 && preview.problems.isEmpty, "Firefox bookmarks and history read while the database is open: \(preview.problems)")
    let zen = support(home, "zen/Profiles/abcd.Default (alpha)")
    try? FileManager.default.copyItem(at: places, to: zen.appendingPathComponent("places.sqlite"))
    check(BrowserImportProfiles.discover(.zen, home: home).count == 1, "Zen is discovered as a Firefox-family browser")
    let second = support(home, "Firefox/Profiles/zz99.work")
    try? FileManager.default.copyItem(at: places, to: second.appendingPathComponent("places.sqlite"))
    check(BrowserImportProfiles.discover(.firefox, home: home).count == 2, "every Firefox profile is listed")
}

private func safariAccessTests(root: URL) {
    check(BrowserImporter.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))), "EACCES is a permission error")
    check(BrowserImporter.isPermissionError(NSError(domain: NSCocoaErrorDomain, code: NSFileReadNoPermissionError)), "a Cocoa no-permission read is a permission error")
    check(!BrowserImporter.isPermissionError(NSError(domain: NSPOSIXErrorDomain, code: Int(ENOENT))), "a missing file is not a permission error")
    let home = makeHome(root, "migrate-safari")
    let safari = home.appendingPathComponent("Library/Safari", isDirectory: true)
    try? FileManager.default.createDirectory(at: safari, withIntermediateDirectories: true)
    chmod(safari.path, 0o000)
    defer { chmod(safari.path, 0o700) }
    let profiles = BrowserImportProfiles.discover(.safari, home: home)
    check(profiles.count == 1, "Safari is listed when its folder exists but cannot be read")
    if let profile = profiles.first {
        let preview = BrowserImporter.preview(profile)
        check(preview.spaces.isEmpty && preview.problems.contains { $0.contains(BrowserImporter.accessHint) }, "the missing Full Disk Access is explained: \(preview.problems)")
    }
    check(BrowserImporter.detected(home: home).first?.note == "Needs Full Disk Access", "the detected list says Safari needs Full Disk Access")
}
