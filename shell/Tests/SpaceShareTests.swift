import AppKit
import Foundation

// Sharing: Account button widths, the Space switcher's disc rules, the `.flarespace` codec (versioned, capped,
// hostile-input safe), and the import card's facts. Windowless.

@MainActor
func runSpaceShareTests() {
    accountLayoutTests()
    switcherRulesTests()
    spaceShareCodecTests()
    spaceShareHostileTests()
    spaceShareImportTests()
    spaceShareFormatTests()
}

private func accountLayoutTests() {
    typealias L = ChromiumAccountLayout
    for title in L.actionTitles {
        let width = L.naturalWidth(title: title)
        check(width >= 60 && width <= 110, "\(title) needs a sensible one-line width (\(width))")
    }
    check(L.naturalWidth(title: "Share") > L.naturalWidth(title: "Copy"), "a longer label asks for more width")
    check(L.rowFits(width: ChromiumIdentityCardView.cardWidth), "Copy, Save and Share fit the 270 pt card on one row")
    check(!L.rowFits(width: 150), "a card too narrow for the row says so, so the buttons stack instead of wrapping")
    check(L.minTarget >= 24, "buttons keep a 24 pt target")
}

private func switcherRulesTests() {
    typealias R = ChromiumSpaceStripRule
    check(R.dotSize(selected: true) > R.dotSize(selected: false), "the chosen disc is larger")
    check(R.dotSize(selected: false) >= 8 && R.dotSize(selected: true) <= 10, "discs are 8 to 10 pt")
    check(R.ringSize > R.dotSize(selected: true), "the ring sits outside the disc")
    check(ChromiumSpaceMark.slot >= 24, "a mark's hit target stays at least 24 pt")
    check(R.dotOpacity(selected: false, hovered: false, tinted: true) > R.dotOpacity(selected: false, hovered: false), "a themed disc is stronger at rest than the neutral one")
    check(R.dotOpacity(selected: true, hovered: false, tinted: true) == 1 && R.dotOpacity(selected: false, hovered: true) == 1, "chosen or hovered is full strength")
    check(R.tooltip(name: "Work", emoji: "🧪", profile: nil) == "🧪 Work", "the emoji lives in the tooltip")
    check(R.tooltip(name: "Work", emoji: nil, profile: "Pro") == "Work (Pro)", "a profile is named in the tooltip")
    let id = UUID()
    var space = ChromiumSidebarLayout.Space(id: id, name: "A", badge: "A", glyph: nil)
    check(space.tint == nil, "a Space with no theme has no tint")
    space.tint = "#123456"
    check(space.tint == "#123456", "a Space carries its theme colour")
}

// MARK: Codec

private func sharedWorkspace(today: Bool = true) -> Workspace {
    let page = { (title: String, url: String) in SavedPage(id: UUID(), url: url, title: title) }
    let theme = WorkspaceTheme(primary: "#112233", secondary: "#445566")
    return Workspace(id: UUID(), name: "Research", icon: "🧪", color: .gray, theme: theme, selectedID: nil,
                     pinTree: [.page(page("Docs", "https://docs.example.com/a?b=1#c")),
                               .folder(PinFolder(id: UUID(), name: "Papers", collapsed: true, children: [.page(page("One", "https://example.org/1")),
                                                                                                         .folder(PinFolder(id: UUID(), name: "Deep", collapsed: false, children: [.page(page("Two", "http://example.org/2"))]))]))],
                     tabs: today ? [TabRecord(id: UUID(), url: "https://today.example.com/", title: "Today tab"), TabRecord(id: UUID(), url: nil, title: "Blank")] : [])
}

private func decodeShared(_ data: Data) -> SharedSpace? { if case .success(let shared) = SpaceShare.decode(data) { return shared }; return nil }
private func decodeFailure(_ data: Data) -> SpaceShare.Failure? { if case .failure(let failure) = SpaceShare.decode(data) { return failure }; return nil }

private func spaceShareCodecTests() {
    let space = sharedWorkspace()
    guard let plain = SpaceShare.export(space, includeToday: false), let withToday = SpaceShare.export(space, includeToday: true) else { return check(false, "a Space exports") }
    let text = String(decoding: plain, as: UTF8.self)
    check(!text.contains("today.example.com") && !text.contains("Today tab"), "Today's tabs are left out unless asked")
    check(!text.contains(space.id.uuidString) && !text.contains("cookie") && !text.contains("history"), "no identifiers, cookies or history are written")
    check(text.contains("\"format\" : \"flarespace\"") && text.contains("\"version\" : 1"), "the file names its format and version")
    guard let back = decodeShared(plain) else { return check(false, "an exported file reads back") }
    check(back.name == "Research" && back.icon == "🧪" && back.theme?.primary == "#112233", "name, icon and theme survive")
    check(back.pinnedPageCount == 3 && back.folderCount == 2 && back.today.isEmpty, "pinned pages and folders survive, no Today tabs")
    check(decodeShared(withToday)?.today == [SharedSpace.Page(title: "Today tab", url: "https://today.example.com/")], "Today tabs come back when included; blank tabs do not")
    check(SpaceShare.suggestedFileName(for: space) == "Research.flarespace", "the file is named for the Space")
    var slashed = space; slashed.name = "A/B:C"
    check(SpaceShare.suggestedFileName(for: slashed) == "A-B-C.flarespace", "path separators never reach the file name")
}

/// One canonical `.flarespace`.
private func spaceShareFormatTests() {
    let u = { (path: String) in SpaceShare.isSpaceFile(URL(fileURLWithPath: path)) }
    check(u("/a/Research.flarespace") && u("/a/UP.FLARESPACE"), "the Space extension names a Space file, case-insensitively")
    check(!u("/a/notes.json") && !u("/a/flarespace") && !u("/a/x.flarespace.txt") && !u("/a/x.flare_space"), "other names are not Space files")
    check(SpaceShare.fileExtension == "flarespace" && SpaceShare.suggestedFileName(for: sharedWorkspace()).hasSuffix(".flarespace"), "Flare writes only .flarespace")
}

private func sharedObject(_ extra: [String: Any]) -> Data {
    var object: [String: Any] = ["format": "flarespace", "version": 1, "name": "Space"]
    for (key, value) in extra { object[key] = value }
    return (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
}

private func spaceShareHostileTests() {
    check(decodeFailure(Data("nope".utf8)) == .notSpaceFile("not a JSON object"), "garbage is refused")
    check(decodeFailure(Data("[1,2]".utf8)) == .notSpaceFile("not a JSON object"), "a JSON array is refused")
    check(decodeFailure(sharedObject(["format": "other"])) == .notSpaceFile("wrong or missing format"), "another format is refused")
    check(decodeFailure(sharedObject(["version": 2])) == .unsupportedVersion("2"), "a newer version is refused")
    check(decodeFailure(sharedObject(["version": "1"])) == .unsupportedVersion("1"), "a version of the wrong type is refused")
    check(decodeFailure(sharedObject(["name": "   "])) == .invalidName && decodeFailure(sharedObject(["name": 7])) == .invalidName, "a blank or mistyped name is refused")
    check(decodeFailure(Data(repeating: 0x20, count: SpaceShare.maxFileBytes + 1)) == .tooLarge, "an oversized file is refused before parsing")

    let bad = ["javascript:alert(1)", "file:///etc/passwd", "data:text/html,hi", "ftp://example.com/", "about:blank", "", "https://", "not a url", "chrome://settings"]
    let pages: [[String: Any]] = bad.map { ["title": "x", "url": $0] } + [["title": "ok", "url": "https://user:secret@example.com/p"], ["title": "no url"], ["url": 5]]
    guard let shared = decodeShared(sharedObject(["pinned": pages + [5, "string", NSNull()], "today": pages])) else { return check(false, "bad addresses are dropped, not fatal") }
    check(shared.pinnedPageCount == 1 && shared.today.count == 1, "only http(s) addresses survive")
    check(shared.pinned == [.page(SharedSpace.Page(title: "ok", url: "https://example.com/p"))], "credentials in an address are stripped")
    check(shared.skipped == (bad.count + 2 + 3) + (bad.count + 2), "every dropped item is counted")

    let junk = String(repeating: "\u{0007}\u{202E}", count: 10) + "Name" + String(repeating: "n", count: 500)
    let named = decodeShared(sharedObject(["name": junk, "icon": "not one emoji", "pinned": [["title": junk, "url": "https://example.com/"]]]))
    check(named?.name.count == SessionSanitizer.maxNameLength && named?.name.unicodeScalars.allSatisfy { $0.value != 7 } == true, "a name is cleaned and capped")
    check(named?.icon == nil, "an icon that is not one character is dropped")
    if case .page(let page)? = named?.pinned.first { check(page.title.count <= SessionSanitizer.maxTitleLength && !page.title.contains("\u{0007}"), "a title is cleaned and capped") }
    else { check(false, "the junk-titled page is kept") }

    let long = "https://example.com/" + String(repeating: "a", count: SessionSanitizer.maxURLBytes)
    check(decodeShared(sharedObject(["pinned": [["title": "x", "url": long]]]))?.pinnedPageCount == 0, "an address over the byte cap is dropped")

    let many = (0...BrowserModel.maxPinnedPerWorkspace).map { ["title": "p", "url": "https://example.com/\($0)"] }
    check(decodeFailure(sharedObject(["pinned": many])) == .limitExceeded("\(BrowserModel.maxPinnedPerWorkspace) pinned tabs"), "too many pinned pages is refused, not trimmed")
    let folders = (0...BrowserModel.maxFoldersPerWorkspace).map { ["folder": "f\($0)", "children": []] }
    check(decodeFailure(sharedObject(["pinned": folders])) == .limitExceeded("\(BrowserModel.maxFoldersPerWorkspace) folders"), "too many folders is refused")
    let tabs = (0...BrowserModel.maxTabsPerWorkspace).map { ["title": "t", "url": "https://example.com/\($0)"] }
    check(decodeFailure(sharedObject(["today": tabs])) == .limitExceeded("\(BrowserModel.maxTabsPerWorkspace) open tabs"), "too many open tabs is refused")
    var nested: [String: Any] = ["folder": "leaf", "children": []]
    for level in 0..<(BrowserModel.maxFolderDepth + 2) { nested = ["folder": "f\(level)", "children": [nested]] }
    check(decodeFailure(sharedObject(["pinned": [nested]])) == .limitExceeded("folders nested \(BrowserModel.maxFolderDepth) levels deep"), "deep nesting is refused")
    var ok: [String: Any] = ["folder": "leaf", "children": []]
    for level in 0..<(BrowserModel.maxFolderDepth - 1) { ok = ["folder": "f\(level)", "children": [ok]] }
    check(decodeShared(sharedObject(["pinned": [ok]]))?.folderCount == BrowserModel.maxFolderDepth, "nesting up to the limit is accepted")
    let abyss = String(repeating: "[", count: 100_000) + String(repeating: "]", count: 100_000)
    check(decodeFailure(Data("{\"format\":\"flarespace\",\"version\":1,\"name\":\"x\",\"pinned\":\(abyss)}".utf8)) != nil, "a pathologically deep file fails without crashing")

    let theme = decodeShared(sharedObject(["theme": ["points": [["hex": "not a colour", "x": 9, "y": -4]], "intensity": 99, "finish": "bogus"]]))
    check(theme != nil && theme?.theme.map { WorkspaceTheme.intensityRange.contains($0.intensity) } ?? true, "a hostile theme is normalised or dropped, never trusted")
    check(decodeShared(sharedObject(["theme": "red", "unknown": [1]]))?.theme == nil, "a mistyped theme is dropped and unknown keys are ignored")
}

private func spaceShareImportTests() {
    guard let data = SpaceShare.export(sharedWorkspace(), includeToday: true), let shared = decodeShared(data) else { return check(false, "round trip") }
    check(SpaceShare.uniqueName("Research", existing: ["Home"]) == "Research", "a free name is kept")
    check(SpaceShare.uniqueName("Research", existing: ["research", "Research 2"]) == "Research 3", "a taken name is deduped, case-insensitively")
    let long = String(repeating: "x", count: SessionSanitizer.maxNameLength)
    check(SpaceShare.uniqueName(long, existing: [long]).count == SessionSanitizer.maxNameLength, "a deduped name stays within the name cap")

    var model = BrowserModel(selectedWorkspaceID: UUID(), workspaces: [Workspace(id: UUID(), name: "Research", icon: nil, color: .gray, selectedID: nil, pinTree: [], tabs: [])], favorites: [])
    let before = model.workspaces
    guard let id = try? model.addSharedSpace(shared) else { return check(false, "import adds a Space") }
    check(model.workspaces.count == 2 && Array(model.workspaces.prefix(1)) == before, "import is additive: existing Spaces are untouched")
    let added = model.workspace(id)
    check(added?.name == "Research 2" && added?.icon == "🧪" && added?.theme?.primary == "#112233", "the Space arrives with a deduped name, icon and theme")
    check(added?.pinnedPages.count == 3 && added?.pinTree.folderCount == 2 && added?.tabs.count == 1 && added?.selectedID == nil, "pins, folders and Today tabs arrive; nothing is selected")
    check(added.map { Set($0.entryIDs).count == 4 && Set($0.entryIDs).isDisjoint(with: sharedWorkspace().entryIDs) } == true, "every pin and tab gets its own new identity")
    let again = try? model.addSharedSpace(shared)
    check(again != nil && model.workspace(again!)?.name == "Research 3", "importing twice dedupes again")
    var full = model
    while full.workspaces.count < BrowserModel.maxWorkspaces { _ = try? full.addSharedSpace(shared) }
    check((try? full.addSharedSpace(shared)) == nil && full.workspaces.count == BrowserModel.maxWorkspaces, "the Space limit refuses an import and changes nothing")

    let card = SpaceShareCard(shared)
    check(card.name == "Research" && card.icon == "🧪", "the card shows the name and icon")
    check(card.lines == ["3 pinned tabs", "2 folders", "1 open tab"], "the card counts what will arrive (\(card.lines))")
    var odd = shared; odd.today = []; odd.skipped = 1; odd.pinned = [.page(.init(title: "a", url: "https://a.example/"))]
    check(SpaceShareCard(odd).lines == ["1 pinned tab", "0 folders", "1 item left out (not a web address)"], "singular nouns, no open-tab line, skipped noted")

    let url = FileManager.default.temporaryDirectory.appendingPathComponent("x2-\(UUID().uuidString).flarespace")
    defer { try? FileManager.default.removeItem(at: url) }
    try? data.write(to: url)
    if case .success(let loaded) = SpaceShare.load(from: url) { check(loaded == shared, "a file loads as the same Space") } else { check(false, "load a file") }
    if case .failure = SpaceShare.load(from: url.deletingLastPathComponent()) { } else { check(false, "a directory is not a Space file") }
}
