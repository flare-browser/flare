import AppKit
import Foundation

// UI tests. Windowless: never opens Chromium or a window. Pure projection, routing, action JSON, drag
// tokens and tint of the Library (App/Library/LibraryPanel.swift, LibrarySpacesView.swift).
@MainActor
func runLibraryTests(root: URL) {
    func page(_ title: String, _ url: String = "https://example.com/") -> SavedPage { SavedPage(id: UUID(), url: url, title: title) }
    func tab(_ title: String, _ url: String? = "https://tab.example/x") -> TabRecord { TabRecord(id: UUID(), url: url, title: title) }
    var model = BrowserModel.fresh()
    let spaceA = model.workspaces[0].id
    let pinA = page("Alpha pin", "https://alpha.example/"), pinB = page("Beta pin", "https://beta.example/")
    let folder = PinFolder(id: UUID(), name: "Docs", collapsed: false, children: [.page(pinB)])
    let collapsed = PinFolder(id: UUID(), name: "Hidden", collapsed: true, children: [.page(page("Inside"))])
    model.workspaces[0].pinTree = [.page(pinA), .folder(folder), .folder(collapsed)]
    model.workspaces[0].tabs = [tab("Today one"), tab("", "https://untitled.example/path")]
    var second = model.workspaces[0]
    second.id = UUID(); second.name = "Reading"; second.pinTree = []; second.tabs = []; second.selectedID = nil
    let profile = ChromiumProfiles.Profile(id: UUID(), name: "Work", icon: nil)
    let theme = WorkspaceTheme(primary: "#FF0000", secondary: "#0000FF")
    let data = ChromiumLibraryData(spaces: [model.workspaces[0], second], current: spaceA, profiles: [profile],
                                   spaceProfiles: [second.id: profile.id], themes: [spaceA: theme])

    // Projection: pin tree rows, today tabs, empty Space, profile chips.
    let columns = LibraryProjection.columns(data, query: "")
    check(columns.count == 2 && columns[0].isCurrent && !columns[1].isCurrent, "Library builds one column per Space and marks the current one")
    check(columns[0].pinned.map(\.title) == ["Alpha pin", "Docs", "Beta pin", "Hidden"], "pinned rows follow the tree with folders open and collapsed children hidden")
    check(columns[0].pinned.map(\.depth) == [0, 0, 1, 0], "pinned rows carry folder depth")
    check(columns[0].today.map(\.title) == ["Today one", "untitled.example"], "an untitled tab shows its host")
    check(columns[0].hasToday && !columns[1].hasToday && columns[1].isEmpty && !columns[0].isEmpty, "an empty Space is empty and has nothing to clear")
    check(columns[0].profileName == "Default" && columns[1].profileName == "Work", "Spaces without an assignment use Default")
    check(LibraryProjection.profileName(of: second.id, in: ChromiumLibraryData(spaces: [], current: spaceA, profiles: [], spaceProfiles: [second.id: UUID()], themes: [:])) == "Default",
          "an assignment to a missing profile reads as Default")

    // Filtering: a Space name keeps every row; otherwise only matching pages, and Spaces with none disappear.
    check(LibraryProjection.columns(data, query: "reading").map(\.name) == ["Reading"], "a name match keeps that Space")
    let byPage = LibraryProjection.columns(data, query: "beta")
    check(byPage.count == 1 && byPage[0].pinned.map(\.title) == ["Beta pin"] && byPage[0].today.isEmpty, "a page match keeps only matching rows")
    check(LibraryProjection.columns(data, query: "zzzz").isEmpty, "no match leaves no columns")
    check(LibraryProjection.columns(data, query: "   ").count == 2, "a blank filter keeps everything")

    // Routing: rail order and where each section goes.
    check(LibraryRoute.rail == [.media, .downloads, .spaces, .boosts, .archive] && !LibraryRoute.isOnRail(.history), "rail has no History entry")
    check(LibraryRoute.of(.spaces) == .inline && LibraryRoute.of(.media) == .inline, "Spaces and Media render inline")
    check(LibraryRoute.of(.downloads) == .action("showDownloads") && LibraryRoute.of(.boosts) == .action("showBoosts") && LibraryRoute.of(.archive) == .action("showArchive"), "other sections hand off to their panels")
    check(LibraryRoute.railTitle(.archive) == "Archived Tabs" && LibraryRoute.railTitle(.media) == "Media", "the rail names the archive Archived Tabs")
    check(Set(LibraryRoute.rail + [.history]) == Set(LibrarySection.allCases), "every section is on the rail or routed")
    check(LibraryActions.route(.inline) == nil, "an inline section sends nothing")

    // Action JSON.
    func json(_ data: Data?) -> [String: String] { (data.flatMap { try? JSONSerialization.jsonObject(with: $0) } as? [String: Any])?.compactMapValues { $0 as? String } ?? [:] }
    let moved = json(LibraryActions.data("movePage", record: pinA.id, workspace: second.id))
    check(moved == ["operation": "movePage", "record": pinA.id.uuidString, "workspace": second.id.uuidString], "movePage names the record and target Space with uppercase UUIDs")
    check(json(LibraryActions.route(.action("showArchive"))) == ["operation": "showArchive"], "a hand-off sends only its operation")
    check(json(LibraryActions.route(LibraryRoute.of(.history))) == ["operation": "command", "command": "IDC_SHOW_HISTORY"], "History routes to the history command")
    check(json(LibraryActions.data("beginNewSpace")) == ["operation": "beginNewSpace"], "the plus button sends beginNewSpace with no fields")
    check(json(LibraryActions.data("assignProfile", workspace: spaceA)) == ["operation": "assignProfile", "workspace": spaceA.uuidString], "Default profile omits the profile field")
    let link = (try? JSONSerialization.jsonObject(with: LibraryActions.data("instantLink", name: "https://a.example/", newTab: true))) as? [String: Any]
    check(link?["newTab"] as? Bool == true && link?["name"] as? String == "https://a.example/", "a source page opens as a new tab")

    // Drag tokens.
    check(LibraryDrag.page(LibraryDrag.token(pinA.id)) == pinA.id, "a page token round-trips")
    let order = [UUID(), UUID(), UUID(), UUID()]
    check(LibraryDrag.space(LibraryDrag.spaceToken(order[0])) == order[0] && LibraryDrag.space(LibraryDrag.token(order[0])) == nil
          && LibraryDrag.page(LibraryDrag.spaceToken(order[0])) == nil, "Space and page tokens never mix")
    check(LibraryDrag.reorder(order[0], onto: order[2], order: order) == (order[3], true), "dragging a Space right lands after the target")
    check(LibraryDrag.reorder(order[0], onto: order[3], order: order) == (nil, true), "dragging onto the last Space moves it last")
    check(LibraryDrag.reorder(order[3], onto: order[1], order: order) == (order[1], true), "dragging left lands before the target")
    check(!LibraryDrag.reorder(order[1], onto: order[1], order: order).valid, "a Space dropped on itself stays")
    check(LibraryDrag.page(pinA.id.uuidString) == nil && LibraryDrag.page("flare.library.page:nope") == nil && LibraryDrag.page("") == nil, "foreign strings are not pages")

    // Tint: gradient stops, strength and contrast from the blended column's luminance.
    check(LibraryTint.stops(nil) == [LibraryTint.neutral, LibraryTint.neutral], "a plain Space has a neutral two-stop wash")
    check(LibraryTint.stops(theme) == ["#FF0000", "#0000FF"], "a theme's stops are its colour points")
    check(LibraryTint.stops(WorkspaceTheme(primary: "#102030", secondary: "#102030")).allSatisfy { $0 == "#102030" }, "a repeated colour stays itself")
    let plainStrength = LibraryTint.strength(nil, current: false), themed = LibraryTint.strength(theme, current: false)
    check(themed > plainStrength && LibraryTint.strength(theme, current: true) > themed && LibraryTint.strength(theme, current: true) < 1, "themed columns are stronger than plain, current stronger still, all below opaque")
    var strong = WorkspaceTheme(primary: "#FFFFFF", secondary: "#FFFFFF", intensity: 0.85)
    check(LibraryTint.strength(strong, current: false) <= 0.7 + 1e-9, "strength is capped")
    var pastel = WorkspaceTheme(primary: "#FFD6E8", secondary: "#D6F0FF", intensity: 0.5); pastel.appearance = .system
    check(LibraryTint.columnScheme(pastel, windowDark: false) == .light, "a pastel theme in a light window draws dark text")
    check(LibraryTint.columnScheme(pastel, windowDark: true) == .light, "a pastel theme stays light even in a dark system window")
    var deep = WorkspaceTheme(primary: "#101840", secondary: "#200830", intensity: 0.85); deep.appearance = .dark
    check(LibraryTint.columnScheme(deep, windowDark: false) == .dark, "a deep theme on a dark ground draws light text")
    let saturatedRed = WorkspaceTheme(primary: "#C00000", secondary: "#A00020", intensity: 0.85)
    check(LibraryTint.columnScheme(saturatedRed, windowDark: true) == .dark, "a saturated dark wash in a dark window draws light text")
    check(LibraryTint.columnScheme(nil, windowDark: true) == .dark && LibraryTint.columnScheme(nil, windowDark: false) == .light, "a plain Space follows the window")
    strong.appearance = .light
    check(LibraryTint.ground(strong, windowDark: true) > 0.9 && LibraryTint.ground(deep, windowDark: false) < 0.2, "a chosen appearance sets the ground regardless of the window")

    // Rail navigation and hosting pages.
    check(LibraryRoute.neighbor(of: .media, step: 1) == .downloads && LibraryRoute.neighbor(of: .spaces, step: -1) == .downloads, "arrow keys step along the rail")
    check(LibraryRoute.neighbor(of: .media, step: -1) == .media && LibraryRoute.neighbor(of: .archive, step: 1) == .archive, "the rail stops at its ends")
    check(LibraryRoute.neighbor(of: .history, step: 1) == nil && !LibraryRoute.isOnRail(.history) && LibraryRoute.isOnRail(.boosts), "history is not a rail entry")
    check(LibraryRoute.hosting(.downloads).button == "Open Downloads" && !LibraryRoute.hosting(.archive).message.isEmpty, "panel-backed sections say what they hold and offer one button")

    // Overlay geometry: raised to the window's top, never above the window.
    let content = NSRect(x: 100, y: 100, width: 800, height: 500), window = NSRect(x: 100, y: 100, width: 800, height: 524 + 10)
    check(LibraryGeometry.frame(content: content, window: window) == NSRect(x: 100, y: 100, width: 800, height: 534), "the overlay reaches the window's top edge, covering the toolbar band")
    check(LibraryGeometry.frame(content: content, window: NSRect(x: 100, y: 100, width: 800, height: 510)).maxY == 610, "the overlay never rises above the window")
    check(LibraryGeometry.frame(content: content, window: NSRect(x: 100, y: 100, width: 800, height: 500)).height == 500, "a window with no top inset adds nothing")

    runLibraryPageTests()
}

/// The Library's pages (Downloads, Archived Tabs and Site Styles): pure projections only.
@MainActor
private func runLibraryPageTests() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = Date(timeIntervalSince1970: 1_700_000_000 + 12 * 3600) // midday UTC
    let hour: TimeInterval = 3600

    // Day bands.
    check(LibraryDay.of(now.addingTimeInterval(-hour), now: now, calendar: calendar) == .today, "an hour ago is today")
    check(LibraryDay.of(now.addingTimeInterval(-20 * hour), now: now, calendar: calendar) == .yesterday, "the previous calendar day is yesterday")
    check(LibraryDay.of(now.addingTimeInterval(-50 * hour), now: now, calendar: calendar) == .earlier, "two days ago is earlier")
    check(LibraryDay.of(now.addingTimeInterval(5 * hour), now: now, calendar: calendar) == .today, "a future date (clock change) counts as today")
    let banded = LibraryDay.group([3, 1, 2], date: { now.addingTimeInterval(-Double($0) * 20 * hour) }, now: now, calendar: calendar)
    check(banded.map(\.day) == [.yesterday, .earlier] && banded[1].items == [3, 2], "bands come in day order, keep item order and skip empty days")
    check(LibraryHost.of("https://www.Example.com/a") == "example.com" && LibraryHost.of("not a url") == nil && LibraryHost.of(nil) == nil, "hosts drop www and need an address")

    // Downloads: row state from the ledger's facts, newest first, filter, bands.
    func record(_ name: String, _ ago: TimeInterval, _ state: DownloadState, source: String? = "https://www.files.example/x") -> DownloadRecord {
        DownloadRecord(id: UUID(), filename: name, sourceURL: source, path: "/tmp/flare-test/\(name)", startedAt: now.addingTimeInterval(-ago), finishedAt: nil, state: state)
    }
    let done = record("report.pdf", hour, .completed), running = record("movie.mp4", 60, .inProgress), old = record("tool.dmg", 60 * hour, .failed, source: nil)
    func row(_ r: DownloadRecord, progress: Double = 0, pause: Bool = false, resume: Bool = false, retry: Bool = false, cancel: Bool = false, exists: Bool = true) -> ChromiumDownloadRow {
        ChromiumDownloadRow(id: r.id, filename: r.filename, path: r.path, sourceURL: r.sourceURL, state: r.state.rawValue, detail: r.detail, progress: progress,
                            canPause: pause, canResume: resume, canRetry: retry, canCancel: cancel, exists: exists)
    }
    let rows = [row(done), row(running, progress: 0.42, pause: true, cancel: true), row(old, exists: false)]
    let entries = DownloadsPageLogic.entries(records: [old, done, running], rows: rows, exists: { _ in false }, size: { _ in 2_048 })
    check(entries.map(\.filename) == ["movie.mp4", "report.pdf", "tool.dmg"], "download rows list the latest ledger entry first")
    check(entries[0].phase == .active(0.42) && entries[0].actions == [.pause, .cancel, .copyLink], "a running download offers Pause, Cancel and Copy Link, never Remove")
    check(entries[1].phase == .done && entries[1].actions == [.open, .reveal, .copyLink, .remove] && entries[1].size == 2_048 && entries[1].canDrag,
          "a finished file opens, shows in Finder, drags out and reports its size from disk")
    check(entries[1].host == "files.example" && DownloadsPageLogic.detail(entries[1]).hasPrefix("PDF from files.example"), "the second line names the kind and the site")
    check(entries[2].phase == .failed(nil) && entries[2].actions == [.remove], "a failed download without an address can only be removed")
    let missing = DownloadsPageLogic.entries(records: [done], rows: [row(done, exists: false)], exists: { _ in true }, size: { _ in nil })[0]
    check(missing.phase == .missing && !missing.canDrag && missing.actions == [.copyLink, .remove], "the ledger's word on a missing file wins over the record")
    let fallback = DownloadsPageLogic.entries(records: [running, record("p.zip", 10, .paused)], rows: nil, exists: { _ in false }, size: { _ in nil })
    check(fallback[1].phase == .active(nil) && fallback[1].actions == [.pause, .cancel, .copyLink], "without the ledger's rows progress is unknown and the state decides")
    check(fallback[0].phase == .paused && fallback[0].actions == [.resume, .cancel, .copyLink, .remove], "a paused record offers Resume")
    check(DownloadsPageLogic.supported([.open, .pause, .copyLink], operations: ["openDownload"]) == [.open, .copyLink], "the Library offers only operations its owner answers")
    check(DownloadRowAction.allCases.compactMap(\.libraryOperation).count == 7 && DownloadRowAction.copyLink.libraryOperation == nil, "every ledger action has a Library operation")
    check(DownloadsPageLogic.filter(entries, query: "files.example").count == 2 && DownloadsPageLogic.filter(entries, query: "movie").map(\.filename) == ["movie.mp4"],
          "downloads filter by name, path or address")
    check(DownloadsPageLogic.sections(entries, now: now, calendar: calendar).map(\.day) == [.today, .earlier], "downloads band by day")
    check(DownloadsPageLogic.hasFinished(entries) && !DownloadsPageLogic.hasFinished([entries[0]]), "Clear Finished needs something that has ended")
    check(DownloadsPageLogic.kind("a.ZIP").label == "Archive" && DownloadsPageLogic.kind("x").label == "File" && DownloadsPageLogic.kind("a.xyz").label == "XYZ", "file kinds come from the extension")
    check(DownloadsPageLogic.detail(entries[0]) == "Downloading · 42%", "a running row shows its percentage")

    // Archived tabs: newest first, filter, bands, detail.
    func archived(_ title: String, _ space: String, _ ago: TimeInterval) -> ArchivedTab {
        ArchivedTab(id: UUID(), url: "https://www.a.example/\(title)", title: title, archivedAt: now.addingTimeInterval(-ago), lastActiveAt: now, workspaceID: UUID(), workspaceName: space, reason: .closed)
    }
    let tabs = [archived("First", "Work", 60 * hour), archived("Second", "Home", hour)]
    check(ArchivePageLogic.rows(tabs, query: "").map(\.title) == ["Second", "First"], "archived tabs list newest first")
    check(ArchivePageLogic.rows(tabs, query: "work").map(\.title) == ["First"], "archived tabs filter by Space name")
    check(ArchivePageLogic.sections(tabs, query: "", now: now, calendar: calendar).map(\.day) == [.today, .earlier], "archived tabs band by day")
    check(ArchivePageLogic.detail(tabs[0]) == "a.example · Work", "an archived row names its site and Space")

    // Site Styles: cards, order, filter, operations JSON.
    func boost(_ name: String, _ origin: String, on: Bool, script: Bool = false) -> ChromiumBoostInfo {
        var info = ChromiumBoostInfo(Boost(id: UUID(), name: name, origin: origin, css: "body{}", enabled: on))
        info.enabled = on; info.hasScript = script; info.runsScript = false
        return info
    }
    let cards = BoostsPageLogic.cards([boost("Zed", "https://zed.example", on: false), boost("Calm", "https://www.calm.example", on: true, script: true)], query: "")
    check(cards.map(\.name) == ["Calm", "Zed"] && cards[0].site == "calm.example", "switched-on Site Styles come first, then by name, with their host")
    check(cards[0].badges == ["Styles", "Script off"], "a Site Style card says what it changes")
    check(BoostsPageLogic.cards([boost("Calm", "https://calm.example", on: true)], query: "zed").isEmpty, "Site Styles filter by name and site")
    let toggle = (try? JSONSerialization.jsonObject(with: LibraryActions.data(BoostsPageLogic.toggleOperation, record: cards[0].id, enabled: false))) as? [String: Any]
    check(toggle?["enabled"] as? Bool == false && toggle?["record"] as? String == cards[0].id.uuidString, "switching a Site Style sends its record and the new state")
}
