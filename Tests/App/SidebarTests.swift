import SwiftUI
import AppKit
import Foundation

// UI tests. Windowless: never opens Chromium or a window. Pure logic behind the Create a Space panel,
// the "+" menu, the split pill, the Tidy | Clear divider, the sidebar address field and theme-driven contrast, plus the
// sidebar model's requests through its real action callback.

/// Requests the sidebar model sent through its C callback during these tests.
private var flareSidebarRequests: [[String: Any]] = []

private func flareSidebarJSON(_ action: ChromiumSidebarAction) -> [String: Any] {
    guard let data = try? JSONEncoder().encode(action), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
    return object
}

@MainActor
func runSidebarTests(root: URL) {
    flareNewSpaceDraftTests()
    flareCreateMenuTests()
    flareSplitPlanTests()
    flareDividerAndAddressTests()
    flareThemeContrastTests()
    flareSidebarModelTests()
    flareThemeContrastMatrixTests()
    flareSidebarChromeTests()
    flareSidebarDismissTests()
}

@MainActor
private func flareNewSpaceDraftTests() {
    let work = ChromiumProfiles.Profile(id: UUID(), name: "Work", icon: nil)
    var fields = ChromiumNewSpaceFields()
    check(!fields.canCreate && fields.request(profiles: [work]) == nil, "an empty name cannot create a Space")
    fields.name = "   \n "
    check(!fields.canCreate, "a blank name cannot create a Space")
    fields.name = "  Trips\u{0007} "
    let trimmed = fields.request(profiles: [work])
    check(trimmed?.name == "Trips", "the request carries the sanitized name")
    check(trimmed?.operation == .createWorkspace, "Create Space sends createWorkspace")

    fields.setIcon("✈️")
    check(fields.iconIsValid && fields.request(profiles: [])?.icon == "✈️", "one emoji is a valid icon")
    fields.setGlyph(.travel)
    check(fields.icon == nil && fields.glyph == .travel, "choosing a glyph clears the emoji")
    fields.setIcon("🏠")
    check(fields.glyph == nil && fields.icon == "🏠", "choosing an emoji clears the glyph")
    fields.setIcon("ab")
    check(!fields.iconIsValid && !fields.canCreate && fields.request(profiles: []) == nil, "two characters are not an icon, so Create Space is disabled")
    fields.setIcon(nil)
    check(fields.canCreate, "no icon is fine")
    check(ChromiumNewSpaceDraft.emoji.allSatisfy { SessionSanitizer.cleanIcon($0) == $0 }, "every offered emoji passes the store's icon check")
    check(Set(ChromiumNewSpaceDraft.emoji).count == ChromiumNewSpaceDraft.emoji.count, "no emoji is offered twice")

    // Profile rule (contract section A): window = no field; Default = defaultProfile; a known profile = profile.
    var json = flareSidebarJSON(fields.request(profiles: [work])!)
    check(json["profile"] == nil && json["defaultProfile"] == nil, "the window's profile sends no profile field")
    check(json["icon"] == nil && json["theme"] == nil && json["glyph"] == nil, "absent choices are omitted from the JSON")
    check(json["operation"] as? String == "createWorkspace" && json["name"] as? String == "Trips", "the JSON names the operation and the Space")
    fields.profile = .defaultProfile
    json = flareSidebarJSON(fields.request(profiles: [work])!)
    check(json["defaultProfile"] as? Bool == true && json["profile"] == nil, "Default chosen explicitly sends defaultProfile")
    fields.profile = .profile(work.id)
    json = flareSidebarJSON(fields.request(profiles: [work])!)
    check(json["profile"] as? String == work.id.uuidString && json["defaultProfile"] == nil, "a known profile is sent as an uppercase UUID")
    fields.profile = .profile(UUID())
    json = flareSidebarJSON(fields.request(profiles: [work])!)
    check(json["profile"] == nil && json["defaultProfile"] == nil, "a profile that no longer exists falls back to the window's")
    check(fields.profileName(profiles: [work], windowProfile: work.id) == ProfileDocument.defaultName, "an unknown chosen profile shows Default on the chip")
    fields.profile = .window
    check(fields.profileName(profiles: [work], windowProfile: work.id) == "Work", "the chip starts with the window's profile")
    check(fields.profileName(profiles: [work], windowProfile: nil) == ProfileDocument.defaultName, "a Default window's chip says Default")

    // Themes: none, a colour (two points), a preset, an unknown preset.
    check(ChromiumNewSpaceTheme.none.theme == nil, "no theme leaves the Space on the app default")
    let blue = ChromiumNewSpaceTheme.color(.blue).theme
    check(blue?.points.count == 2 && blue?.points.first?.hex == "#4080FF", "a colour dot makes a two-point theme starting at its colour")
    check(ChromiumNewSpaceTheme.preset("moss").theme == WorkspaceTheme.presets.first { $0.id == "moss" }?.theme, "a preset is used as given")
    check(ChromiumNewSpaceTheme.preset("no-such-preset").theme == nil, "an unknown preset gives no theme")
    check(WorkspaceColor.allCases.allSatisfy { WorkspaceTheme.rgb(ChromiumNewSpaceTheme.hex($0)) != nil }, "every colour dot has a valid hex")
    check(ChromiumNewSpaceTheme.darker("#FFFFFF", by: 0.5) == "#808080", "darkening mixes toward black")
    check(ChromiumNewSpaceTheme.darker("nope", by: 0.5) == "nope", "an unparseable colour comes back unchanged")
    fields.theme = .preset("dune")
    json = flareSidebarJSON(fields.request(profiles: [])!)
    check((json["theme"] as? [String: Any])?["points"] != nil, "the theme is sent as a WorkspaceTheme JSON object")
    if let data = try? JSONEncoder().encode(fields.request(profiles: [])!),
       let decoded = try? JSONDecoder().decode(ChromiumSidebarAction.self, from: data) {
        check(decoded.theme == fields.theme.theme && decoded.name == "Trips", "the request round-trips through JSON")
    } else { check(false, "the request round-trips through JSON") }

    // The dispatcher's checks for the new requests.
    var request = ChromiumSidebarAction(operation: .createWorkspace)
    request.name = "Home"
    check(ChromiumSidebarRequestCheck.createWorkspace(request, profiles: [work]), "a named request passes")
    request.icon = "xy"
    check(!ChromiumSidebarRequestCheck.createWorkspace(request, profiles: [work]), "an invalid icon is refused")
    request.icon = nil; request.profile = UUID()
    check(!ChromiumSidebarRequestCheck.createWorkspace(request, profiles: [work]), "an unknown profile is refused")
    request.profile = work.id; request.defaultProfile = true
    check(!ChromiumSidebarRequestCheck.createWorkspace(request, profiles: [work]), "a profile and Default together are refused")
    request.defaultProfile = nil; request.name = " "
    check(!ChromiumSidebarRequestCheck.createWorkspace(request, profiles: [work]), "a blank name is refused")
    var library = ChromiumSidebarAction(operation: .showLibrary)
    check(ChromiumSidebarRequestCheck.panelName(library), "showLibrary without a section is allowed")
    library.name = LibrarySection.spaces.rawValue
    check(ChromiumSidebarRequestCheck.panelName(library), "showLibrary names a Library section")
    library.name = "nowhere"
    check(!ChromiumSidebarRequestCheck.panelName(library), "an unknown Library section is refused")
    var settings = ChromiumSidebarAction(operation: .showSettings)
    settings.name = ChromiumSettingsPane.profiles.rawValue
    check(ChromiumSidebarRequestCheck.panelName(settings), "showSettings names a Settings pane")
    var split = ChromiumSidebarAction(operation: .newSplit)
    split.name = "x"
    check(!ChromiumSidebarRequestCheck.panelName(split), "newSplit takes no name")
}

@MainActor
private func flareCreateMenuTests() {
    let order = ChromiumCreateMenu.groups.flatMap { $0 }
    check(order == [.newSpace, .newFolder, .newBoost, .newSplit, .newTab], "the + menu lists New Space, Folder, Site Style, Split, Tab in that order")
    check(ChromiumCreateMenu.groups.map(\.count) == [2, 1, 2], "the + menu has three groups")
    check(Set(order).count == ChromiumCreateItem.allCases.count, "every item appears exactly once")
    check(Set(order.map(\.rawValue)) == ["newTab", "newSplit", "newSpace", "newFolder", "newBoost"], "item keys are the snapshot's shortcutHints keys")
    let hints = ["newTab": "⌘T", "newSpace": "⌃⇧E", "newSplit": "   ", "newBoost": ""]
    check(ChromiumCreateMenu.hint(for: .newTab, in: hints) == "⌘T", "a hint comes from the snapshot")
    check(ChromiumCreateMenu.hint(for: .newSpace, in: hints) == "⌃⇧E", "a user's remapped key shows as given")
    check(ChromiumCreateMenu.hint(for: .newFolder, in: hints) == nil, "a missing key shows no hint")
    check(ChromiumCreateMenu.hint(for: .newSplit, in: hints) == nil && ChromiumCreateMenu.hint(for: .newBoost, in: hints) == nil, "an empty hint shows nothing")
    check(ChromiumCreateMenu.hint(for: .newTab, in: [:]) == nil, "no hints at all shows none")
    check(ChromiumCreateMenu.hint(for: .newTab, in: ["newTab": String(repeating: "⌘", count: 40)]) == nil, "an implausibly long hint is dropped")
    check(ChromiumCreateMenu.spaced("⌃⇧E") == "⌃\u{2009}⇧\u{2009}E", "hints are drawn one key at a time")
    check(ChromiumCreateItem.newSpace.operation == nil, "New Space opens the sidebar's panel instead of sending")
    check(ChromiumCreateItem.newTab.operation == .new && ChromiumCreateItem.newFolder.operation == .createFolder, "New Tab and New Folder reuse existing actions")
    check(ChromiumCreateItem.newBoost.operation == .newBoost && ChromiumCreateItem.newSplit.operation == .newSplit, "Site Style and Split send the contract's operations")
    for item in ChromiumCreateItem.allCases {
        check(NSImage(systemSymbolName: item.symbol, accessibilityDescription: nil) != nil, "the \(item.title) symbol exists")
    }
}

@MainActor
private func flareSplitPlanTests() {
    let (a, b, c, d, x) = (UUID(), UUID(), UUID(), UUID(), UUID())
    check(ChromiumSplitPlan.rows(tabs: [a, b, c], groups: []) == [.tab(a), .tab(b), .tab(c)], "without splits every tab is its own row")
    check(ChromiumSplitPlan.rows(tabs: [a, b, c, d], groups: [[c, a]]) == [.split([c, a]), .tab(b), .tab(d)],
          "a split is one pill at its first member's place, panes in split order")
    check(ChromiumSplitPlan.rows(tabs: [a, b, c], groups: [[a, x]]) == [.tab(a), .tab(b), .tab(c)],
          "a split with one member in the Space stays a lone row")
    check(ChromiumSplitPlan.rows(tabs: [a, b, c], groups: [[a, x, b]]) == [.split([a, b]), .tab(c)],
          "a member missing from the Space is left out of the pill")
    check(ChromiumSplitPlan.rows(tabs: [a, b, c], groups: [[a, b], [b, c]]) == [.split([a, b]), .tab(c)],
          "a tab claimed by one split is not listed by another")
    check(ChromiumSplitPlan.rows(tabs: [a, b, c, d], groups: [[a, b], [c, d]]) == [.split([a, b]), .split([c, d])], "two splits make two pills")
    check(ChromiumSplitPlan.rows(tabs: [a, a, b], groups: [[a, a, b]]) == [.split([a, b])], "repeated ids never draw a row twice")
    check(ChromiumSplitPlan.rows(tabs: [], groups: [[a, b]]).isEmpty, "unknown members invent no rows")
    let tabs = (0..<12).map { _ in UUID() }
    let rows = ChromiumSplitPlan.rows(tabs: tabs, groups: [[tabs[3], tabs[9]], [tabs[0], x], [tabs[5], tabs[6], tabs[7]]])
    check(rows.flatMap(\.ids).sorted { $0.uuidString < $1.uuidString } == tabs.sorted { $0.uuidString < $1.uuidString }, "every tab appears in exactly one row")
    check(Set(rows.map(\.id)).count == rows.count, "row identities are unique")
}

@MainActor
private func flareDividerAndAddressTests() {
    typealias Divider = ChromiumTodayDivider
    check(Divider.state(pinned: 0, tabs: 0, canUndoTidy: false) == nil, "an empty Space shows no divider")
    check(Divider.state(pinned: 1, tabs: 0, canUndoTidy: false) == Divider.Plan(tidy: .tidy, canTidy: false, canClear: false), "pins alone show Tidy and Clear, both disabled")
    check(Divider.state(pinned: 0, tabs: 1, canUndoTidy: false) == Divider.Plan(tidy: .tidy, canTidy: false, canClear: true), "one tab can be cleared; Tidy stays visible but disabled")
    check(Divider.state(pinned: 2, tabs: 3, canUndoTidy: false) == Divider.Plan(tidy: .tidy, canTidy: true, canClear: true), "two or more tabs enable Tidy and Clear")
    check(Divider.state(pinned: 0, tabs: 3, canUndoTidy: true) == Divider.Plan(tidy: .undo, canTidy: true, canClear: true), "after tidying, Undo replaces Tidy")
    check(Divider.state(pinned: 0, tabs: 0, canUndoTidy: true) == Divider.Plan(tidy: .undo, canTidy: true, canClear: false), "Undo stays reachable after clearing")
    let single = Divider.state(pinned: 0, tabs: 1, canUndoTidy: false)!
    check(Divider.tidyHelp(single, byTopic: true).contains("two or more"), "a disabled Tidy says why")
    let ready = Divider.state(pinned: 0, tabs: 2, canUndoTidy: false)!
    check(Divider.tidyHelp(ready, byTopic: false).contains("by website") && Divider.tidyHelp(ready, byTopic: false).contains("Group by topic"),
          "without the local model Tidy groups by website and its tooltip names the setting that adds topics")
    check(Divider.tidyHelp(ready, byTopic: true).contains("by topic"), "with the local model Tidy groups by topic")
    check(Divider.clearHelp(Divider.state(pinned: 1, tabs: 0, canUndoTidy: false)!) != Divider.clearHelp(single), "a disabled Clear says why")

    typealias Completion = ChromiumCommandCompletion
    func item(_ kind: String, _ id: String, title: String = "T", subtitle: String) -> ChromiumPaletteItem {
        ChromiumPaletteItem(id: id, kind: kind, label: kind, title: title, subtitle: subtitle, shortcut: nil, symbol: "globe", intent: "Switch",
                            step: .init(operation: "openPage"))
    }
    let github = item("tab", "tab:1", subtitle: "Home · https://www.github.com/apple")
    check(Completion.suffix(query: "git", item: github) == "hub.com", "a tab's host completes the typed prefix, without www.")
    check(Completion.suffix(query: "GIT", item: github) == "hub.com", "the prefix match ignores case")
    check(Completion.suffix(query: "www.git", item: github) == "hub.com", "a typed www. keeps the www. host")
    check(Completion.suffix(query: "github.com", item: github) == nil, "a host typed in full has nothing to add")
    check(Completion.suffix(query: "hub", item: github) == nil && Completion.suffix(query: "git hub", item: github) == nil
          && Completion.suffix(query: "", item: github) == nil, "only a plain prefix of the host completes")
    check(Completion.suffix(query: "git", item: item("search", "search:git", subtitle: "https://www.github.com")) == nil, "a search result never completes")
    check(Completion.suffix(query: "ex", item: item("history", "history:1", subtitle: "https://example.org/a")) == "ample.org", "history completes from a bare address")
    let keyword = item("siteSearch", "site:\(UUID().uuidString)", title: "Search YouTube", subtitle: "Press Tab or Space, then type your search")
    let chip = Completion(query: "yt", chosen: keyword, first: keyword, selection: 0, count: 3)
    check(chip.chip == "Search YouTube" && chip.suffix == nil, "a keyword-only site search shows its Tab chip")
    check(Completion(query: "yt ", chosen: keyword, first: keyword, selection: 0, count: 3).chip == nil, "after the keyword is completed the chip goes")
    let search = item("siteSearch", "site:\(UUID().uuidString):cats", title: "Search YouTube for cats", subtitle: "yt")
    check(Completion(query: "yt cats", chosen: search, first: search, selection: 0, count: 1).chip == nil, "a site search with a query has no chip")
    let other = item("tab", "tab:2", subtitle: "Home · https://gitlab.com/x")
    let moved = Completion(query: "git", chosen: other, first: github, selection: 1, count: 2)
    check(moved.suffix == "lab.com" && moved.chip == nil, "the ghost follows the highlighted row, the one Return opens")

    typealias Address = ChromiumAddressDisplay
    check(Address.text(url: nil, title: "", host: "") == nil, "a page with no address shows the placeholder")
    check(Address.text(url: "about:blank", title: "New Tab", host: "") == nil, "a blank page shows the placeholder")
    check(Address.text(url: "chrome://newtab/", title: "New Tab", host: "") == nil, "Chrome's new tab page shows the placeholder")
    check(Address.text(url: "https://example.com/a", title: "Example", host: "example.com") == "example.com", "a web page shows its host")
    check(Address.text(url: "file:///tmp/a.pdf", title: "a.pdf", host: "") == "a.pdf", "a page without a host shows its title")
    check(ChromiumAddressSecurity("https://example.com") == .secure && ChromiumAddressSecurity("http://example.com") == .insecure, "the security mark follows the scheme")
}

@MainActor
private func flareThemeContrastTests() {
    typealias Contrast = ChromiumThemeContrast
    check(Contrast.scheme(for: nil, inherited: .light) == .light && Contrast.scheme(for: nil, inherited: .dark) == .dark, "no theme follows the window")
    var forced = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#14213D")], intensity: 0.3, finish: .gradient)
    forced.appearance = .dark
    check(Contrast.scheme(for: forced, inherited: .light) == .dark, "a theme's chosen appearance wins while it reads")
    let navy = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#14213D")], intensity: 0.85, finish: .solid)
    check(Contrast.scheme(for: navy, inherited: .light) == .dark, "a strong dark theme gets light text even in a light window")
    let butter = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#FFF3B0")], intensity: 0.85, finish: .solid)
    check(Contrast.scheme(for: butter, inherited: .dark) == .light, "a strong pastel theme gets dark text even in a dark window")
    let faint = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#14213D")], intensity: 0.05, finish: .gradient)
    check(Contrast.scheme(for: faint, inherited: .light) == .light && Contrast.scheme(for: faint, inherited: .dark) == .dark, "a faint theme keeps the window's scheme")
    for preset in WorkspaceTheme.presets {
        let light = Contrast.scheme(for: preset.theme, inherited: .light)
        let settled = Contrast.scheme(for: preset.theme, inherited: light)
        check(settled == light, "the \(preset.name) preset settles on one scheme")
    }
    var forcedPastel = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#FFF3B0")], intensity: 0.85, finish: .solid)
    forcedPastel.appearance = .dark
    check(Contrast.scheme(for: forcedPastel, inherited: .dark) == .light, "a chosen appearance that cannot be read on the colour gives way")
    check(abs(Contrast.luminance((1, 1, 1)) - 1) < 0.0001 && Contrast.luminance((0, 0, 0)) == 0, "luminance spans black to white")
}

@MainActor
private func flareSidebarModelTests() {
    let callback: FlareSidebarAction = { request, _ in
        guard let request, let data = String(cString: request).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        // The panel's open and close notices are checked in CreateSpaceTests; here only the requests that change data count.
        if object["operation"] as? String == "newSpaceChanged" { return }
        flareSidebarRequests.append(object)
    }
    let model = ChromiumSidebarModel(context: NSObject(), action: callback)
    flareSidebarRequests = []
    check(!model.beginNewSpace() && model.newSpace == nil, "without a layout the Create a Space panel does not open")
    var layout = ChromiumSidebarLayout(model: .fresh())
    layout.shortcutHints = ["newTab": "⌘T"]
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    check(model.chromeTheme == layout.effectiveTheme, "the window draws the Space's theme")
    check(model.beginNewSpace() && model.newSpace != nil && model.editorOpen, "the panel opens for a saved window")
    let revision = model.themeRevision
    model.newSpace?.fields.theme = .preset("ember")
    check(model.chromeTheme == ChromiumNewSpaceTheme.preset("ember").theme, "the window draws the draft's theme while the panel is open")
    check(model.themeRevision != revision, "a draft theme cross-fades the window background")
    model.createNewSpace()
    check(flareSidebarRequests.isEmpty && model.newSpace != nil, "an unnamed draft sends nothing and stays open")
    model.newSpace?.fields.name = "Garden"
    model.newSpace?.fields.setIcon("🌿")
    model.createNewSpace()
    let created = flareSidebarRequests.last
    check(created?["operation"] as? String == "createWorkspace" && created?["name"] as? String == "Garden" && created?["icon"] as? String == "🌿",
          "Create Space sends one createWorkspace with the name and icon")
    check((created?["theme"] as? [String: Any]) != nil, "the chosen theme is part of the same request")
    check(model.newSpace == nil && model.chromeTheme == layout.effectiveTheme, "creating closes the panel and the Space's theme returns")

    flareSidebarRequests = []
    model.create(.newTab)
    model.create(.newSplit)
    model.create(.newBoost)
    check(flareSidebarRequests.compactMap { $0["operation"] as? String } == ["new", "newSplit", "newBoost"], "+ menu items send their operations")
    model.create(.newSpace)
    check(flareSidebarRequests.count == 3 && model.newSpace != nil, "New Space opens the panel without sending")
    model.cancelNewSpace()
    check(model.newSpace == nil && !model.editorOpen, "Cancel closes the panel")

    model.beginNewSpace()
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: true)
    check(model.newSpace == nil, "the panel closes when the window loses its layout")
    check(!model.beginNewSpace(), "a private window cannot create a Space")
    flareSidebarRequests = []
}

/// Themes spanning what a Space can look like; the contrast engine must make every one of them readable.
@MainActor
private func flareThemeContrastMatrixTests() {
    typealias Contrast = ChromiumThemeContrast
    func point(_ hex: String, _ x: Double = 0.5, _ y: Double = 0.5) -> ThemeColorPoint { ThemeColorPoint(id: UUID(), x: x, y: y, hex: hex) }
    func two(_ a: String, _ b: String) -> [ThemeColorPoint] { [point(a, 0.2, 0.2), point(b, 0.8, 0.85)] }
    var pastelDark = WorkspaceTheme(points: two("#FBE4D8", "#F9D5E5"), intensity: 0.7, finish: .gradient)
    pastelDark.appearance = .dark
    var pastelTextured = WorkspaceTheme(points: two("#FBE4D8", "#F9D5E5"), intensity: 0.6, finish: .gradient, pattern: .dots, textureStrength: 1)
    pastelTextured.appearance = .light
    let themes: [(String, WorkspaceTheme)] = [
        ("dark navy", WorkspaceTheme(points: two("#16213E", "#0F3460"), intensity: 0.5, finish: .gradient)),
        ("light pastel", WorkspaceTheme(points: two("#FBE4D8", "#F9D5E5"), intensity: 0.5, finish: .gradient)),
        ("strong pastel", WorkspaceTheme(points: two("#FBE4D8", "#F9D5E5"), intensity: 0.85, finish: .solid)),
        ("saturated red orange", WorkspaceTheme(points: two("#E5192F", "#FF8A00"), intensity: 0.6, finish: .gradient)),
        ("saturated blue mint", WorkspaceTheme(points: two("#0057FF", "#00E5A0"), intensity: 0.6, finish: .gradient)),
        ("mid mono", WorkspaceTheme(points: [point("#808080")], intensity: 0.85, finish: .solid)),
        ("white mono", WorkspaceTheme(points: [point("#FFFFFF")], intensity: 0.85, finish: .solid)),
        ("black mono", WorkspaceTheme(points: [point("#000000")], intensity: 0.85, finish: .solid)),
        ("glass default", WorkspaceTheme()),
        ("glass pastel", WorkspaceTheme(points: two("#FBE4D8", "#F9D5E5"), intensity: 0.45, finish: .glass)),
        ("pastel forced dark", pastelDark),
        ("pastel textured", pastelTextured),
    ] + WorkspaceTheme.presets.map { ("\($0.name) preset", $0.theme) }
    check(themes.count >= 6, "the matrix covers at least six themes")
    for (name, theme) in themes {
        for inherited in [ColorScheme.light, .dark] {
            let scheme = Contrast.scheme(for: theme, inherited: inherited)
            let scrim = Contrast.scrim(theme, scheme: scheme)
            let rating = Contrast.rating(theme, scheme: scheme, scrim: scrim)
            check(rating.text >= Contrast.textRatio, "\(name) in a \(inherited) window: text reaches 4.5:1 (\(String(format: "%.2f", rating.text)), scrim \(String(format: "%.2f", scrim)))")
            check(rating.icon >= Contrast.iconRatio, "\(name) in a \(inherited) window: icons reach 3:1 (\(String(format: "%.2f", rating.icon)))")
            check(scrim >= 0 && scrim <= Contrast.maxScrim, "\(name): the scrim stays within its cap")
            check(Contrast.scheme(for: theme, inherited: scheme) == scheme, "\(name): the chosen scheme is stable")
        }
    }
    let pastel = themes[1].1
    check(Contrast.scheme(for: pastel, inherited: .dark) == .light && Contrast.scheme(for: pastel, inherited: .light) == .light, "a light pastel gets dark text and icons in either window")
    check(Contrast.scrim(pastel, scheme: .light) == 0, "a pastel that reads needs no scrim")
    let navy = themes[0].1
    check(Contrast.scheme(for: navy, inherited: .light) == .dark, "a dark theme gets light text in a light window")
    let wash = Contrast.scrim(pastel, scheme: .dark)
    check(wash > 0 && wash <= Contrast.maxScrim, "light text forced onto a pastel gets a scrim")
    check(Contrast.rating(pastel, scheme: .dark).margin < 1, "white text on a pastel is rated unreadable")
    check(Contrast.surfaces(pastelTextured, scheme: .light).count > Contrast.surfaces(WorkspaceTheme(points: two("#FBE4D8", "#F9D5E5"), intensity: 0.6, finish: .gradient, pattern: .dots, textureStrength: 0), scheme: .light).count,
          "texture ink and grain widen the sampled surfaces")
    check(Contrast.baseLevels(WorkspaceTheme(), scheme: .light).count == 2, "the glass material is a range, not one grey")
    check(Contrast.ratio(1, 0) == 21, "WCAG contrast of white on black is 21")
}

@MainActor
private func flareSidebarChromeTests() {
    typealias Address = ChromiumAddressDisplay
    check(Address.text(url: "chrome-untrusted://new-tab-page/one-google-bar?paramsencoded=", title: "", host: "new-tab-page") == nil, "the untrusted new tab page shows the placeholder, never its host")
    check(Address.text(url: "chrome://newtab/", title: "New Tab", host: "newtab") == nil, "a new tab host is never shown")
    check(Address.text(url: "chrome://new-tab-page/", title: "new-tab-page", host: "") == nil, "a new tab page title is never shown")
    check(Address.text(url: nil, title: "", host: "example.com") == "example.com", "a page whose address is not known yet still shows its host")
    check(Address.paletteSeed(url: "chrome://newtab/") == "" && Address.paletteSeed(url: nil) == "", "a new page opens the command bar empty")
    check(Address.paletteSeed(url: " https://example.com/a ") == "https://example.com/a", "a web page opens the command bar with its address")
    check(Address.placeholder == "Search or enter address", "the placeholder reads naturally")

    typealias Layout = ChromiumExtensionLayout
    check(Layout.visiblePinned(pinned: 3, others: 0, width: 120) == 3, "pinned extensions that fit all show")
    check(Layout.visiblePinned(pinned: 5, others: 0, width: 120) == 3, "an overflow gives one slot to the menu")
    check(Layout.visiblePinned(pinned: 3, others: 1, width: 120) == 3, "a menu for the others fits beside three buttons in four slots")
    check(Layout.visiblePinned(pinned: 4, others: 1, width: 120) == 3, "the menu for the others takes a slot")
    check(Layout.visiblePinned(pinned: 2, others: 0, width: 10) == 0 && Layout.visiblePinned(pinned: 0, others: 4, width: 200) == 0, "no room or nothing pinned shows no buttons")

    check(ChromiumSpaceMark.slot >= 24, "a Space mark is at least 24 pt")
    check(ChromiumSpaceMark.emoji("🌿") == "🌿" && ChromiumSpaceMark.emoji(" ✈️ ") == "✈️", "a Space's emoji replaces its letter")
    check(ChromiumSpaceMark.emoji(nil) == nil && ChromiumSpaceMark.emoji("") == nil && ChromiumSpaceMark.emoji("H") == nil && ChromiumSpaceMark.emoji("7") == nil,
          "no icon, or a plain letter or digit, keeps the letter mark")
    check(ChromiumSpaceMark.emoji("two words") == nil, "an icon that is not one emoji is not drawn")

    var fields = ChromiumNewSpaceFields()
    check(fields.isPristine, "a new draft holds nothing")
    fields.name = "  "
    check(fields.isPristine, "a blank name is still nothing")
    fields.theme = .color(.teal)
    check(!fields.isPristine && ChromiumNewSpaceTheme.color(.teal).title == "Teal", "a chosen theme is something to keep, and is named")
    check(ChromiumNewSpaceTheme.none.title == "App Default" && ChromiumNewSpaceTheme.preset("ember").title == "Ember", "the theme row names the choice")
    check(!ChromiumNewSpaceFields().canCreate, "Create stays disabled until a name is entered")
}

@MainActor
private func flareSidebarDismissTests() {
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    let layout = ChromiumSidebarLayout(model: .fresh())
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    model.openPalette("swift")
    check(model.paletteOpen, "the command bar opens")
    model.send(.selectWorkspace, workspace: layout.workspace.id)
    check(!model.paletteOpen, "choosing a Space closes the command bar")
    model.openPalette("")
    model.send(.newSplit)
    check(!model.paletteOpen, "splitting closes the command bar")
    model.beginNewSpace()
    model.openPalette("")
    model.send(.selectWorkspace, workspace: layout.workspace.id)
    check(!model.paletteOpen && model.newSpace == nil, "switching Space closes the command bar and the Create a Space panel")

    model.beginNewSpace()
    model.newSpace?.fields.name = "Garden"
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: ChromiumSidebarLayout(model: .fresh()))
    check(model.newSpace == nil, "a Space that appears under the panel closes it")
    model.openPalette("")
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    check(!model.paletteOpen, "a Space change from native closes the command bar")

    var splitting = layout
    splitting.splitGroups = [[UUID(), UUID()]]
    model.beginNewSpace()
    model.newSpace?.fields.name = "Garden"
    model.openPalette("")
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: splitting)
    check(!model.paletteOpen && model.newSpace == nil, "a split that begins (a shortcut the engine handled) closes the command bar and the Create a Space panel")
    model.beginNewSpace()
    model.openPalette("")
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    check(!model.paletteOpen && model.newSpace == nil, "a split that ends closes both too")
    model.beginNewSpace()
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 1, isPrivate: false, workspaceLayout: layout)
    check(model.newSpace != nil, "a snapshot that changes neither the Space nor its splits keeps the Create a Space panel")
    model.cancelNewSpace()

    model.openPalette("")
    model.beginNewSpace()
    model.appDeactivated()
    check(!model.paletteOpen && model.newSpace == nil, "leaving the app closes the command bar and an empty Create a Space panel")
    model.beginNewSpace()
    model.newSpace?.fields.name = "Garden"
    model.appDeactivated()
    check(model.newSpace?.fields.name == "Garden", "leaving the app keeps a half-made Space")
    model.cancelNewSpace()
}
