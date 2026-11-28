// Pure-logic tests: address resolution, settings, the workspace model, persistence and v1 migration. No WebKit.
import Foundation

func runCoreTests(root: URL) {
    check(PageLinkFormat.markdown.string(title: "A [link]\\ title\nnext", url: "https://example.org/a(b)?x=1") == "[A \\[link\\]\\\\ title next](<https://example.org/a(b)?x=1>)", "Markdown clipboard link escapes labels and preserves parentheses in URLs")
    check(PageLinkFormat.quote.string(title: "A\r\npage", url: "https://example.org/") == "> A  page\n> https://example.org/", "quoted links cannot inject unquoted title lines")
    addressTests()
    settingsTests(root: root)
    modelTests()
    persistenceTests(root: root)
    migrationTests(root: root)
}

// MARK: Address resolution

private func resolved(_ s: String, _ engine: SearchEngine = .duckDuckGo) -> String? { AddressResolver.resolve(s, engine: engine)?.absoluteString }

private func addressTests() {
    check(resolved("apple.com") == "https://apple.com", "bare domain -> https")
    check(resolved("  example.org/path?q=1 ") == "https://example.org/path?q=1", "trims and keeps path")
    check(resolved("http://example.com") == "http://example.com", "explicit http preserved")
    check(resolved("localhost:3000") == "http://localhost:3000", "localhost -> http with port")
    check(resolved("192.168.1.1/admin") == "http://192.168.1.1/admin", "IPv4 -> http")
    check(resolved("swift concurrency") == "https://duckduckgo.com/?q=swift%20concurrency", "words -> search")
    check(resolved("what is 3.14") == "https://duckduckgo.com/?q=what%20is%203.14", "text with dot and spaces -> search")
    check(resolved("3.14") == "https://duckduckgo.com/?q=3.14", "numeric TLD -> search")
    check(resolved("a&b=c+d") == "https://duckduckgo.com/?q=a%26b%3Dc%2Bd", "query is fully percent-encoded")
    for blocked in ["javascript:alert(1)", "javascript://x%0aalert(1)", "file:///etc/passwd", "data:text/html,<script>1</script>", "mailto:a@b.com"] {
        check(resolved(blocked)?.hasPrefix("https://duckduckgo.com/") == true, "\(blocked) is searched, never navigated")
    }
    check(resolved("about:blank") == "about:blank", "about:blank allowed")
    check(resolved("") == nil && resolved("   ") == nil, "empty input -> nil")
    check(resolved(String(repeating: "a", count: 5000)) == nil, "oversized input rejected")

    // The search engine setting decides where non-addresses go; addresses are unaffected.
    check(resolved("swift concurrency", .google) == "https://www.google.com/search?q=swift%20concurrency", "google search URL")
    check(resolved("swift concurrency", .bing) == "https://www.bing.com/search?q=swift%20concurrency", "bing search URL")
    check(resolved("javascript:alert(1)", .google)?.hasPrefix("https://www.google.com/search") == true, "blocked schemes use the chosen engine")
    check(resolved("apple.com", .bing) == "https://apple.com", "addresses ignore the engine")
    check(AddressResolver.address("swift concurrency") == nil, "address() is nil for search text")
    check(AddressResolver.address("example.com")?.absoluteString == "https://example.com", "address() resolves hosts")
}

// MARK: Settings

private func settingsTests(root: URL) {
    let dir = freshDirectory(root, "settings")
    let store = SettingsStore(directory: dir)
    check(store.load() == .none, "no settings file -> none")

    var custom = AppSettings()
    custom.searchEngine = .google
    custom.appearance = .dark
    custom.restorePreviousSession = false
    custom.defaultZoom = 1.25
    custom.homepage = "https://user:pw@example.com/start?q=1"
    do { try store.save(custom) } catch { check(false, "settings save failed: \(error)") }
    if case .loaded(let loaded) = SettingsStore(directory: dir).load() {
        check(loaded.searchEngine == .google && loaded.appearance == .dark && !loaded.restorePreviousSession && loaded.defaultZoom == 1.25,
              "settings round-trip")
        check(loaded.homepage == "https://example.com/start?q=1", "homepage credentials stripped, query kept: \(loaded.homepage ?? "nil")")
    } else { check(false, "expected loaded settings") }
    check((try? FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "settings file is 0600")

    var wild = AppSettings(); wild.defaultZoom = 99; wild.homepage = "javascript:alert(1)"
    check(wild.sanitized().defaultZoom == AppSettings.zoomRange.upperBound && wild.sanitized().homepage == nil, "zoom clamped, non-http homepage dropped")
    var nan = AppSettings(); nan.defaultZoom = .nan
    check(nan.sanitized().defaultZoom == 1.0, "NaN zoom -> 1.0")

    // Missing fields default; bad enum values default; neither makes the file unreadable.
    write(#"{"version":1,"searchEngine":"nope","defaultZoom":2}"#, to: store.fileURL)
    if case .loaded(let lenient) = SettingsStore(directory: dir).load() {
        check(lenient.searchEngine == .google && lenient.defaultZoom == 2 && lenient.restorePreviousSession, "partial settings fall back per field")
    } else { check(false, "partial settings should load") }

    // Malformed / unknown-version files are reported, left untouched, and preserved before any overwrite.
    let badDir = freshDirectory(root, "settings-bad")
    let bad = SettingsStore(directory: badDir)
    let futureBytes = #"{"version":7,"searchEngine":"google","fancy":true}"#
    write(futureBytes, to: bad.fileURL)
    if case .unreadable(let why) = bad.load() { check(why.contains("7"), "unknown version reported (\(why))") } else { check(false, "unknown version should be unreadable") }
    check(bytes(bad.fileURL) == Data(futureBytes.utf8), "loading never touches an unreadable settings file")
    do {
        let preserved = try bad.save(AppSettings())
        check(preserved != nil && bytes(preserved!) == Data(futureBytes.utf8), "unreadable settings preserved byte-for-byte before overwrite")
    } catch { check(false, "save over unreadable failed: \(error)") }
    write("{broken", to: bad.fileURL)
    let badAgain = SettingsStore(directory: badDir)
    if case .unreadable = badAgain.load() {} else { check(false, "malformed settings unreadable") }
    check(files(in: badDir).filter { $0.hasPrefix("settings.preserved-") }.count == 1, "one preserved copy so far")
    _ = try? badAgain.save(AppSettings())
    check(files(in: badDir).filter { $0.hasPrefix("settings.preserved-") }.count == 2, "malformed settings preserved too, earlier copy kept")

    // A save that cannot happen is reported, not swallowed, and the value still applies in memory.
    MainActor.assumeIsolated {
        let blocker = root.appendingPathComponent("not-a-directory")
        write("x", to: blocker)
        let model = SettingsModel(store: SettingsStore(directory: blocker.appendingPathComponent("sub")))
        model.update { $0.searchEngine = .bing }
        check(model.values.searchEngine == .bing, "change applies in memory even if saving fails")
        check(model.errorMessage?.contains("Couldn't save settings") == true, "failed save is reported: \(model.errorMessage ?? "nil")")

        let ok = SettingsModel(store: SettingsStore(directory: freshDirectory(root, "settings-ok")))
        ok.update { $0.appearance = .light }
        check(ok.errorMessage == nil, "successful save reports no error")
        check(ok.setHomepage("not a url at all") != nil && ok.values.homepage == nil, "homepage rejects non-addresses")
        check(ok.setHomepage("example.com/start") == nil && ok.values.homepage == "https://example.com/start", "homepage accepts hosts")
        check(ok.setHomepage("") == nil && ok.values.homepage == nil, "empty homepage clears it")
        let reopened = SettingsModel(store: SettingsStore(directory: freshDirectory(root, "settings-ok")))
        check(reopened.values.appearance == .light, "settings persist across model instances")

        write("{not settings", to: SettingsStore(directory: badDir).fileURL)
        let broken = SettingsModel(store: SettingsStore(directory: badDir))
        check(broken.errorMessage?.contains("couldn't be read") == true && broken.values == AppSettings(), "unreadable settings: defaults plus a visible message")
    }
}

// MARK: Workspace model

private func tab(_ url: String?, _ title: String = "T") -> TabRecord { TabRecord(id: UUID(), url: url, title: title) }

private func modelWith(_ urls: [String?], pinned: [String] = []) -> (BrowserModel, [UUID]) {
    var m = BrowserModel.fresh()
    let records = urls.map { tab($0) }
    m.workspaces[0].tabs = records
    m.workspaces[0].pinTree = pinned.map { .page(SavedPage(id: UUID(), url: $0, title: "P", customTitle: nil)) }
    m.workspaces[0].selectedID = records.first?.id
    return (m, records.map(\.id))
}

private func modelTests() {
    // Workspace lifecycle
    var m = BrowserModel.fresh()
    check(m.workspaces.count == 1 && m.currentWorkspace.name == "Home", "fresh model has one default workspace")
    let a = m.workspaces[0].id
    do { try m.deleteWorkspace(a, .closeTabs); check(false, "last workspace must not be deletable") }
    catch { check(error as? ModelError == .lastWorkspace, "deleting the last workspace is refused") }

    let b = try! m.addWorkspace(name: "  Learning AI \u{0007}", icon: "🧠", color: .purple)
    check(m.workspace(b)?.name == "Learning AI" && m.workspace(b)?.icon == "🧠" && m.workspace(b)?.color == .purple, "workspace name cleaned, icon and color kept")
    do { _ = try m.addWorkspace(name: "   ", icon: nil, color: .blue); check(false, "blank name rejected") } catch { check(error as? ModelError == .invalidName, "blank workspace name refused") }
    _ = try? m.addWorkspace(name: "x", icon: "ab", color: .red)
    check(m.workspaces.last?.icon == nil, "multi-character icon dropped, falls back to initial")
    check(m.workspaces.last?.badge == "X", "badge falls back to the name's initial")
    try! m.updateWorkspace(b, name: "Study", icon: nil, color: .green)
    check(m.workspace(b)?.name == "Study" && m.workspace(b)?.icon == nil && m.workspace(b)?.color == .green, "workspace edit applies")
    try! m.selectWorkspace(b)
    check(m.currentWorkspace.id == b, "select workspace")

    // Separate tab lists and per-workspace selection
    m = BrowserModel.fresh()
    let ws1 = m.workspaces[0].id
    let t1 = tab("https://one.test/"), t2 = tab("https://two.test/")
    try! m.addTab(t1, select: true); try! m.addTab(t2, select: true)
    let ws2 = try! m.addWorkspace(name: "Two", icon: nil, color: .teal)
    try! m.selectWorkspace(ws2)
    let t3 = tab("https://three.test/")
    try! m.addTab(t3, select: true)
    check(m.workspace(ws1)?.tabs.map(\.id) == [t1.id, t2.id] && m.workspace(ws2)?.tabs.map(\.id) == [t3.id], "tabs are separate per workspace")
    check(m.workspace(ws1)?.selectedID == t2.id && m.selectedID == t3.id, "each workspace keeps its own selected tab")
    try! m.selectWorkspace(ws1)
    check(m.selectedID == t2.id, "switching back restores that workspace's selection")
    check(!m.select(t3.id), "cannot select another workspace's tab directly")

    // Move
    try! m.move(t2.id, to: ws2)
    check(m.workspace(ws1)?.tabs.map(\.id) == [t1.id] && m.workspace(ws2)?.tabs.map(\.id) == [t3.id, t2.id], "move transfers the tab")
    check(m.selectedID == t1.id, "moving the selected tab moves selection to a neighbour")
    check(m.location(of: t2.id) == .regular(workspace: ws2), "location follows the move")
    do { try m.move(UUID(), to: ws2); check(false, "unknown tab") } catch { check(error as? ModelError == .unknownTab, "moving an unknown tab is refused") }
    do { try m.move(t1.id, to: UUID()); check(false, "unknown ws") } catch { check(error as? ModelError == .unknownWorkspace, "moving to an unknown workspace is refused") }

    // Pin / unpin
    try! m.pin(t1.id, url: "https://user:pw@one.test/a?x=1#f")
    check(m.workspace(ws1)?.pinnedPages.first?.url == "https://one.test/a?x=1#f", "pin saves the sanitized URL with query and fragment")
    check(m.workspace(ws1)?.tabs.isEmpty == true && m.selectedID == t1.id && m.location(of: t1.id) == .pinned(workspace: ws1), "pinned tab leaves Today but stays selected")
    do { try m.pin(t1.id, url: "https://x.test"); check(false, "double pin") } catch { check(error as? ModelError == .wrongLocation, "pinning a pinned tab is refused") }
    let blank = tab(nil)
    try! m.addTab(blank, select: false)
    do { try m.pin(blank.id, url: "about:blank"); check(false, "blank pin") } catch { check(error as? ModelError == .unusableURL, "blank tabs can't be pinned") }
    try! m.rename(t1.id, to: "  My Pin ")
    check(m.workspace(ws1)?.pinnedPages.first?.displayTitle == "My Pin", "pinned rename")
    try! m.rename(t1.id, to: "")
    check(m.workspace(ws1)?.pinnedPages.first?.customTitle == nil, "empty rename clears the custom title")
    try! m.rename(t1.id, to: "Kept")
    try! m.setSavedURL(t1.id, to: "https://one.test/new")
    check(m.updateLive(t1.id, url: "https://one.test/elsewhere", title: "Live Title"), "live title recorded for pinned tab")
    check(m.workspace(ws1)?.pinnedPages.first?.url == "https://one.test/new", "navigating a pinned tab does not change its saved URL")
    check(m.workspace(ws1)?.pinnedPages.first?.title == "Live Title" && m.workspace(ws1)?.pinnedPages.first?.customTitle == "Kept", "custom title survives live title updates")
    try! m.unpin(t1.id, url: "https://one.test/elsewhere")
    check(m.workspace(ws1)?.tabs.first?.id == t1.id && m.workspace(ws1)?.tabs.first?.url == "https://one.test/elsewhere" && m.workspace(ws1)?.pinnedPages.isEmpty == true,
          "unpin returns the tab to the top of Today showing its live URL")

    // Favorites belong to the workspace that holds them
    try! m.favorite(t1.id, url: "https://one.test/elsewhere")
    check(m.favorites.map(\.id) == [t1.id] && m.workspace(ws1)?.favorites.map(\.id) == [t1.id] && m.workspace(ws1)?.tabs.contains { $0.id == t1.id } == false, "favorite leaves the tab list for its workspace's favorites")
    check(m.selectedID == t1.id, "a selected tab stays selected when favorited")
    try! m.selectWorkspace(ws2)
    check(m.currentFavorites.isEmpty && !m.select(t1.id), "another workspace shows no tile for it and can't select it")
    try! m.selectWorkspace(ws1)
    check(m.selectedID == t1.id, "the owning workspace remembered its favorite selection")
    try! m.move(t1.id, to: ws2)
    check(m.location(of: t1.id) == .favorite && m.favoriteOwner(of: t1.id) == ws2 && m.workspace(ws1)?.favorites.isEmpty == true, "a favorite can move to another workspace and stays a favorite")
    check(m.workspace(ws1)?.selectedID != t1.id, "the workspace it left drops a selection that no longer exists")
    try! m.selectWorkspace(ws2)
    try! m.unfavorite(t1.id, url: nil)
    check(m.favorites.isEmpty && m.workspace(ws2)?.tabs.contains { $0.id == t1.id } == true, "unfavorite returns it to the workspace that held it")

    // Close
    try! m.addTab(tab("https://a.test"), select: true); try! m.addTab(tab("https://b.test"), select: true)
    let order = m.currentWorkspace.tabs.map(\.id)
    check(m.removeTab(order.last!) && m.selectedID == order[order.count - 2], "closing the selected last tab selects the previous one")

    // Delete with disposition
    var d = BrowserModel.fresh()
    let home = d.workspaces[0].id
    let other = try! d.addWorkspace(name: "Other", icon: nil, color: .orange)
    try! d.selectWorkspace(other)
    let k1 = tab("https://k1.test"), k2 = tab(nil), k3 = tab("https://k3.test")
    for t in [k1, k2, k3] { try! d.addTab(t, select: true) }
    try! d.pin(k3.id, url: "https://k3.test")
    var moved = d
    let discarded = try! moved.deleteWorkspace(other, .moveTabs(to: home))
    check(discarded == [k2.id], "moving discards only blank tabs")
    check(moved.workspaces.count == 1 && moved.selectedWorkspaceID == home, "deleting the current workspace selects the destination")
    check(moved.workspace(home)?.tabs.map(\.id) == [k1.id] && moved.workspace(home)?.pinnedPages.map(\.id) == [k3.id], "tabs and pins move with identity")
    var closed = d
    let gone = Set(try! closed.deleteWorkspace(other, .closeTabs))
    check(gone == [k1.id, k2.id, k3.id] && closed.workspaces.map(\.id) == [home] && closed.workspace(home)?.tabs.isEmpty == true, "closing disposition removes every tab")
    do { var x = d; try x.deleteWorkspace(other, .moveTabs(to: other)); check(false, "self move") } catch { check(error as? ModelError == .unknownWorkspace, "can't move tabs into the workspace being deleted") }

    // Limits are refused, not silently truncated
    var capped = BrowserModel.fresh()
    for _ in 1..<BrowserModel.maxWorkspaces { _ = try? capped.addWorkspace(name: "w", icon: nil, color: .blue) }
    do { _ = try capped.addWorkspace(name: "one too many", icon: nil, color: .blue); check(false, "workspace cap") } catch {
        if case .limitReached? = error as? ModelError { check(true, "") } else { check(false, "workspace cap error type") }
    }

    // Sanitizing: uniqueness across workspaces, credentials, source URLs, selection repair, minimum one workspace
    let shared = UUID()
    let wsA = Workspace(id: UUID(), name: "A", icon: nil, color: .blue, selectedID: shared, pinTree: [], tabs: [
        TabRecord(id: shared, url: "https://user:secret@a.test/p?x=1&y=2#frag", title: "A\u{0007}\nTitle"),
        TabRecord(id: shared, url: "https://dup.test/", title: "Duplicate id"),
        TabRecord(id: UUID(), url: "javascript:alert(1)", title: "Evil"),
        TabRecord(id: UUID(), url: "file:///etc/passwd", title: "File"),
    ])
    let wsB = Workspace(id: wsA.id, name: "  ", icon: "xx", color: .teal, selectedID: UUID(), pinTree: [
        .page(SavedPage(id: shared, url: "https://pin.test/", title: "Pin", customTitle: "  ")),
        .page(SavedPage(id: UUID(), url: "data:text/html,x", title: "bad pin", customTitle: nil)),
    ], tabs: [TabRecord(id: UUID(), url: nil, title: "Blank")])
    let dirty = BrowserModel(selectedWorkspaceID: UUID(), workspaces: [wsA, wsB],
                             favorites: [SavedPage(id: shared, url: "https://fav.test/?q=1", title: "Fav", customTitle: nil)])
    let clean = dirty.sanitized()
    check(Set(clean.workspaces.map(\.id)).count == 2, "workspace IDs made unique")
    check(Set(clean.allTabIDs).count == clean.allTabIDs.count, "tab IDs unique across workspaces, pins and favorites")
    check(clean.workspaces[0].tabs.count == 4 && clean.workspaces[0].tabs[1].url == "https://dup.test/", "colliding tabs keep their pages under fresh IDs")
    check(clean.workspaces[0].tabs[0].url == "https://a.test/p?x=1&y=2#frag", "credentials stripped, query and fragment preserved")
    check(clean.workspaces[0].tabs[0].title == "ATitle", "control characters stripped from titles")
    check(clean.workspaces[0].tabs[2].url == nil && clean.workspaces[0].tabs[3].url == nil, "javascript:/file: URLs dropped")
    check(clean.workspaces[0].selectedID == shared, "selection stays with the first holder of an ID")
    check(clean.workspaces[1].pinnedPages.count == 1 && clean.workspaces[1].pinnedPages[0].customTitle == nil, "unusable pin dropped, blank custom title cleared")
    check(clean.workspaces[1].name == "Workspace 2" && clean.workspaces[1].icon == nil, "blank name replaced, bad icon dropped")
    check(clean.workspaces[1].selectedID == clean.workspaces[1].tabs.first?.id || clean.workspaces[1].selectedID == clean.workspaces[1].pinnedPages.first?.id, "dangling selection repaired")
    check(clean.selectedWorkspaceID == clean.workspaces[0].id, "dangling workspace selection repaired")
    check(clean.favorites.count == 2 && clean.favorites[0].id != shared && clean.workspaces.allSatisfy { $0.favorites.count == 1 }, "a legacy global favorite is copied into each workspace; the copy colliding with a tab gets a fresh ID")
    check(BrowserModel(selectedWorkspaceID: UUID(), workspaces: [], favorites: []).sanitized().workspaces.count == 1, "an empty model sanitizes to one workspace")
}

// MARK: Persistence

private func persistenceTests(root: URL) {
    let dir = freshDirectory(root, "session-v2")
    let store = SessionStore(directory: dir)
    check(store.load() == .none, "missing session -> none")

    var m = BrowserModel.fresh()
    let home = m.workspaces[0].id
    let t1 = tab("https://one.test/a?x=1"), t2 = tab("https://two.test/")
    try! m.addTab(t1, select: false); try! m.addTab(t2, select: true)
    try! m.pin(t1.id, url: "https://one.test/a?x=1")
    try! m.rename(t1.id, to: "Pinned One")
    let study = try! m.addWorkspace(name: "Study", icon: "📚", color: .green)
    try! m.selectWorkspace(study)
    let t3 = tab("https://three.test/")
    try! m.addTab(t3, select: true)
    try! m.favorite(t3.id, url: "https://three.test/")
    try! m.addTab(tab(nil), select: true)

    do { try store.save(m) } catch { check(false, "save failed: \(error)") }
    check((try? FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue == 0o600, "session file is 0600")
    if case .restored(let loaded) = SessionStore(directory: dir).load() {
        check(loaded == m.sanitized(), "workspaces, order, pins, favorites and selections round-trip exactly")
        check(loaded.workspaces.map(\.name) == ["Home", "Study"] && loaded.selectedWorkspaceID == study, "workspace order and selection persist")
        check(loaded.workspaces[0].pinnedPages.first?.customTitle == "Pinned One" && loaded.favorites.map(\.url) == ["https://three.test/"], "pin rename and favorites persist")
        check(loaded.workspace(home)?.selectedID == t2.id, "per-workspace selection persists")
    } else { check(false, "expected restored v2 session") }
    check(files(in: dir) == ["session.json"], "a normal v2 save creates no backups: \(files(in: dir))")
}

// MARK: v1 migration

private let v1Bytes = """
{
  "selectedTabID" : "00000000-0000-0000-0000-00000000000B",
  "tabs" : [
    { "id" : "00000000-0000-0000-0000-00000000000A", "title" : "A", "url" : "https://user:secret@example.com/a?x=1&y=%20z#frag" },
    { "id" : "00000000-0000-0000-0000-00000000000B", "title" : "B", "url" : "https://b.test/path?q=hello%20world" },
    { "id" : "00000000-0000-0000-0000-00000000000A", "title" : "Same ID, different page", "url" : "https://dup.test/" },
    { "id" : "00000000-0000-0000-0000-00000000000C", "title" : "Evil", "url" : "javascript:alert(1)" },
    { "id" : "00000000-0000-0000-0000-00000000000D", "title" : "Blank" }
  ],
  "version" : 1
}
"""

private func migrationTests(root: URL) {
    let dir = freshDirectory(root, "session-v1")
    let store = SessionStore(directory: dir)
    write(v1Bytes, to: store.fileURL)
    let original = Data(v1Bytes.utf8)

    guard case .migrated(let m, let from) = store.load() else { check(false, "valid v1 must migrate, not be treated as unsupported"); return }
    check(from == 1, "reports the source version")
    check(bytes(store.fileURL) == original && files(in: dir) == ["session.json"], "loading a v1 file writes nothing")
    check(m.workspaces.count == 1 && m.workspaces[0].name == "Home", "v1 tabs land in one default workspace")
    let tabs = m.workspaces[0].tabs
    check(tabs.count == 5, "no v1 tab is lost (got \(tabs.count))")
    check(tabs[0].url == "https://example.com/a?x=1&y=%20z#frag", "credentials stripped, query and fragment kept verbatim: \(tabs[0].url ?? "nil")")
    check(tabs[1].url == "https://b.test/path?q=hello%20world", "source query URL preserved")
    check(tabs[2].url == "https://dup.test/" && tabs[2].id != tabs[0].id, "a repeated v1 ID keeps its page under a fresh ID")
    check(tabs[3].url == nil && tabs[4].url == nil, "non-http URL and blank tab carry no URL")
    check(m.workspaces[0].selectedID == tabs[1].id && tabs[1].title == "B", "v1 selection preserved")
    check(Set(m.allTabIDs).count == m.allTabIDs.count, "identities unique after migration")

    // The first write backs the original up; nothing else ever touches it.
    do {
        let report = try store.save(m)
        let backup = dir.appendingPathComponent(SessionStore.v1BackupName)
        check(report.preservedOriginal == backup && bytes(backup) == original, "first migrated write backs up the exact v1 bytes")
        if case .restored(let again) = SessionStore(directory: dir).load() { check(again == m, "v2 file reloads as the migrated model") } else { check(false, "second load should be a plain v2 restore") }
        _ = try store.save(m)
        _ = try store.save(m)
        check(files(in: dir) == ["session.json", SessionStore.v1BackupName], "later saves make no more backups: \(files(in: dir))")
    } catch { check(false, "migrated save failed: \(error)") }

    // Backups are never overwritten, even if a stale one is present.
    let dir2 = freshDirectory(root, "session-v1-stale")
    write("precious older backup", to: dir2.appendingPathComponent(SessionStore.v1BackupName))
    write(v1Bytes, to: dir2.appendingPathComponent("session.json"))
    let s2 = SessionStore(directory: dir2)
    if case .migrated(let m2, _) = s2.load() { _ = try? s2.save(m2) }
    check(bytes(dir2.appendingPathComponent(SessionStore.v1BackupName)) == Data("precious older backup".utf8), "an existing backup is never replaced")
    check(files(in: dir2).count == 3 && bytes(dir2.appendingPathComponent("session.v1.backup-2.json")) == original, "the new backup gets its own name: \(files(in: dir2))")

    // A migration whose backup cannot be written must not write the new format.
    let dir3 = freshDirectory(root, "session-v1-blocked")
    write(v1Bytes, to: dir3.appendingPathComponent("session.json"))
    let s3 = SessionStore(directory: dir3)
    if case .migrated(let m3, _) = s3.load() {
        try? FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: dir3.path)
        var threw = false
        do { try s3.save(m3) } catch { threw = true }
        try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir3.path)
        check(threw && bytes(dir3.appendingPathComponent("session.json")) == original, "failed backup aborts the write and leaves v1 untouched")
    }

    // Unknown versions and malformed files are preserved, never quietly replaced.
    for (name, text, expectedReason) in [("future", #"{"version":99,"workspaces":[{"x":1}]}"#, "99"),
                                         ("garbage", "{not json", "not a JSON object"),
                                         ("v2-broken", #"{"version":2,"workspaces":"nope"}"#, "version 2"),
                                         ("v1-broken", #"{"version":1,"tabs":"nope"}"#, "version 1"),
                                         ("no-version", #"{"tabs":[]}"#, "missing")] {
        let d = freshDirectory(root, "session-\(name)")
        let s = SessionStore(directory: d)
        write(text, to: s.fileURL)
        if case .unreadable(let why) = s.load() { check(why.contains(expectedReason), "\(name): reason mentions \(expectedReason) (\(why))") }
        else { check(false, "\(name) should be unreadable") }
        check(bytes(s.fileURL) == Data(text.utf8), "\(name): load leaves the file untouched")
        let report = try? s.save(BrowserModel.fresh())
        let kept = report?.preservedOriginal
        check(kept != nil && bytes(kept!) == Data(text.utf8) && kept!.lastPathComponent.hasPrefix("session.preserved-"), "\(name): bytes preserved before overwrite")
        check(!files(in: d).contains(SessionStore.v1BackupName), "\(name): never treated as a v1 backup")
    }
}
