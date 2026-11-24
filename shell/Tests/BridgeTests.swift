import AppKit
import Foundation

// UI tests: the layout owner's new operations and the Library/Settings bridges, through the real
// `flareLayoutCreate`/`flareLayoutExecute` bridge. Windowless: never opens Chromium, a panel or a window.

/// A connection of its own, so the Library and Settings projections can be read from the same handle.
private final class FlareConnection {
    let handle: UnsafeMutableRawPointer
    init(_ directory: URL) {
        handle = Array(directory.path.utf8).withUnsafeBufferPointer { flareLayoutCreate($0.baseAddress, $0.count) }!
    }
    deinit { flareLayoutDestroy(handle) }
    func request(_ operation: String, _ window: UUID, _ fields: [String: Any] = [:]) -> [String: Any] {
        var input = fields
        input["operation"] = operation; input["window"] = window.uuidString
        let bytes = Array(try! JSONSerialization.data(withJSONObject: input))
        return bytes.withUnsafeBufferPointer { buffer in
            guard let text = flareLayoutExecute(handle, buffer.baseAddress, buffer.count) else { return [:] }
            defer { flareLayoutFreeString(text) }
            return (try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8))) as? [String: Any] ?? [:]
        }
    }
}

private func flareModel(_ reply: [String: Any]) -> BrowserModel? {
    guard let layout = reply["layout"] else { return nil }
    return try? FlareJSON.decoder().decode(BrowserModel.self, from: JSONSerialization.data(withJSONObject: layout))
}
private func flareID(_ reply: [String: Any]) -> UUID? { (reply["id"] as? String).flatMap(UUID.init(uuidString:)) }
private func flareOK(_ reply: [String: Any]) -> Bool { reply["ok"] as? Bool == true }
private func flareCode(_ reply: [String: Any]) -> String? { (reply["error"] as? [String: Any])?["code"] as? String }
private func flareAssignments(_ connection: FlareConnection) -> [String: String] {
    ((connection.request("profiles", UUID())["profiles"] as? [String: Any])?["assignments"] as? [String: String]) ?? [:]
}

@MainActor
func runBridgeTests(root: URL) {
    flarePureRuleTests()
    flareCreateWorkspaceTests(root: root.appendingPathComponent("flare-bridge-create", isDirectory: true))
    flareClearTodayTests(root: root.appendingPathComponent("flare-bridge-clear", isDirectory: true))
    flareSidebarFieldTests(root: root.appendingPathComponent("flare-bridge-sidebar", isDirectory: true))
    flareLibraryTests(root: root.appendingPathComponent("flare-bridge-library", isDirectory: true))
    flareSettingsTests(root: root.appendingPathComponent("flare-bridge-settings", isDirectory: true))
    flareLibraryInlineTests(root: root.appendingPathComponent("flare-bridge-library-inline", isDirectory: true))
    flareProfileEditingTests(root: root.appendingPathComponent("flare-bridge-profile-editing", isDirectory: true))
    flareSpaceIconTests()
}

@MainActor
private func flarePureRuleTests() {
    let a = UUID(), b = UUID()
    check(ChromiumSpaceProfileRule.resolve(requested: a, defaultProfile: true, window: b) == a, "a named profile wins over Default and the window's")
    check(ChromiumSpaceProfileRule.resolve(requested: nil, defaultProfile: true, window: b) == nil, "defaultProfile makes a Default Space from a profile window")
    check(ChromiumSpaceProfileRule.resolve(requested: nil, defaultProfile: false, window: b) == b, "with no choice a Space takes the window's profile")
    check(ChromiumSpaceProfileRule.resolve(requested: nil, defaultProfile: false, window: nil) == nil, "a Default window makes Default Spaces")

    let command = KeyBinding(key: "t", command: true)
    let hints = ChromiumShortcutHints.hints(
        defaults: ["IDC_NEW_TAB": command, "newSpace:": KeyBinding(key: "e", shift: true, control: true), "newSplit:": .none, "newBoost:": KeyBinding(key: "b", command: true)],
        overrides: ["newBoost:": .none, "newFolder:": KeyBinding(key: "f", command: true)])
    check(hints == ["newTab": "⌘T", "newSpace": "⌃⇧E"], "hints follow the effective binding: removed and unbound commands have none, unknown overrides are ignored")
    check(ChromiumShortcutHints.hints(defaults: [:], overrides: [:]).isEmpty, "an uncaptured menu gives no hints")

    check(ChromiumLibraryProjection.section(nil) == .spaces && ChromiumLibraryProjection.section("media") == .media
          && ChromiumLibraryProjection.section("nonsense") == .spaces, "showLibrary decodes a LibrarySection raw value, Spaces otherwise")
    check(ChromiumLibraryProjection.actionText(Data(#"{"operation":"selectWorkspace","workspace":"x"}"#.utf8)) != nil, "a Library action object is forwarded")
    check(ChromiumLibraryProjection.actionText(Data("[1]".utf8)) == nil && ChromiumLibraryProjection.actionText(Data()) == nil
          && ChromiumLibraryProjection.actionText(Data([0x7b, 0x00, 0x7d])) == nil && ChromiumLibraryProjection.actionText(Data([0xff, 0xfe])) == nil,
          "Library actions that are not one JSON object, or carry NUL or invalid UTF-8, are dropped")
    check(ChromiumSettingsRules.openNames == ["profiles", "shortcuts", "siteSearch", "import", "downloads", "defaultBrowser"], "Settings may open only the contract's panels")
    let engineNames = ["chromeSettings", "chromePasswords", "chromeAutofill", "chromePrivacy", "chromeSiteSettings", "chromeCookies",
                       "chromeDownloads", "chromeLanguages", "chromeSystem", "chromeExtensions", "chromeFlags"]
    check(engineNames.allSatisfy { ChromiumSettingsRules.openTarget($0)?.hasPrefix("chrome://") == true }
          && ChromiumSettingsRules.openTarget("chromePasswords") == "chrome://password-manager/passwords"
          && ChromiumSettingsRules.openTarget("profiles") == "profiles" && ChromiumSettingsRules.openTarget("chrome://settings/") == nil
          && ChromiumSettingsRules.openTarget("nonsense") == nil, "Settings opens Chrome pages by name as their chrome:// address and refuses anything else")

    let current = AppSettings().sanitized()
    var trimmed = current; trimmed.displayName = "  Explorer  "
    check((try? ChromiumSettingsRules.accept(trimmed, current: current))?.displayName == "Explorer", "a value the sanitizer only tidies is saved tidied")
    var badHome = current; badHome.homepage = "javascript:alert(1)"
    check((try? ChromiumSettingsRules.accept(badHome, current: current)) == nil, "a start page that is not a web address is refused")
    var badShortcut = current; badShortcut.shortcutOverrides = ["IDC_NEW_TAB": KeyBinding(key: "t")]
    check((try? ChromiumSettingsRules.accept(badShortcut, current: current)) == nil, "a shortcut that would replace typing is refused")
    var badFolder = current; badFolder.downloadFolder = "relative/folder"
    check((try? ChromiumSettingsRules.accept(badFolder, current: current)) == nil, "a relative download folder is refused")
    var badEndpoint = current; badEndpoint.assistantEndpoint = "http://example.com:11434"
    check((try? ChromiumSettingsRules.accept(badEndpoint, current: current)) == nil, "a non-loopback assistant endpoint is refused")
}

@MainActor
private func flareCreateWorkspaceTests(root: URL) {
    let connection = FlareConnection(root)
    let window = UUID()
    guard let home = flareModel(connection.request("openWindow", window))?.selectedWorkspaceID else { check(false, "bridge window opens"); return }
    let work = flareID(connection.request("createProfile", UUID(), ["name": "Work"]))
    check(work != nil, "bridge profile is created")
    guard let work else { return }

    // Every field in one change; the Space is the window's (Default), so it is selected here.
    let theme = WorkspaceTheme.presets.first!.theme
    let themeJSON = try! JSONSerialization.jsonObject(with: FlareJSON.encoder().encode(theme))
    let glyph = WorkspaceGlyph.allCases.first!
    let full = connection.request("createWorkspace", window, ["name": "Studio", "icon": "🎨", "glyph": glyph.rawValue, "theme": themeJSON])
    let fullID = flareID(full)
    let made = fullID.flatMap { flareModel(connection.request("snapshot", window))?.workspace($0) }
    check(flareOK(full) && made?.name == "Studio" && made?.icon == "🎨" && made?.glyph == glyph && made?.theme == theme.sanitized(),
          "createWorkspace saves name, icon, glyph and theme together")
    check(full["workspace"] as? String == fullID?.uuidString, "a Space of the window's profile is selected in that window")
    check(fullID.map { flareAssignments(connection)[$0.uuidString] == nil } ?? false, "a Space made in a Default window stays Default")

    // A Space for another profile: assigned, not selected here, so the shell can hand it off.
    let foreign = connection.request("createWorkspace", window, ["name": "Clients", "profile": work.uuidString])
    let foreignID = flareID(foreign)
    check(flareOK(foreign) && foreign["workspace"] as? String == fullID?.uuidString, "a Space of another profile leaves this window on its Space")
    check(foreignID.map { flareAssignments(connection)[$0.uuidString] == work.uuidString } ?? false, "a Space can be made directly in another profile")

    // Refusals change nothing.
    let before = flareModel(connection.request("snapshot", window))?.workspaces.count
    check(flareCode(connection.request("createWorkspace", window, ["name": "Ghost", "profile": UUID().uuidString])) == "profile", "an unknown profile is refused")
    check(flareCode(connection.request("createWorkspace", window, ["name": "Bad", "icon": "too long"])) == "icon", "an icon of more than one character is refused")
    check(flareCode(connection.request("createWorkspace", window, ["name": "Bad", "glyph": "no-such-glyph"])) == "glyph", "an unknown glyph is refused")
    check(flareCode(connection.request("createWorkspace", window, ["name": "   "])) == "request", "a blank name is refused")
    check(flareModel(connection.request("snapshot", window))?.workspaces.count == before, "refused creations add no Space")

    // From a profile window: no choice takes the window's profile, defaultProfile makes a Default Space.
    let profileWindow = flareID(connection.request("nativeWindow", UUID(), ["primary": false, "profile": work.uuidString, "target": foreignID?.uuidString ?? ""]))
    guard let profileWindow else { check(false, "bridge profile window opens"); return }
    let inherited = flareID(connection.request("createWorkspace", profileWindow, ["name": "Inherited"]))
    let defaulted = connection.request("createWorkspace", profileWindow, ["name": "Shared", "defaultProfile": true])
    let assignments = flareAssignments(connection)
    check(inherited.map { assignments[$0.uuidString] == work.uuidString } ?? false, "a Space made in a profile window keeps that profile")
    check(flareOK(defaulted) && flareID(defaulted).map { assignments[$0.uuidString] == nil } ?? false
          && defaulted["workspace"] as? String == inherited?.uuidString, "defaultProfile makes a Default Space without selecting it in the profile window")
    _ = home
}

@MainActor
private func flareClearTodayTests(root: URL) {
    let connection = FlareConnection(root)
    let window = UUID()
    guard let space = flareModel(connection.request("openWindow", window))?.selectedWorkspaceID else { check(false, "clear window opens"); return }
    let pinned = flareID(connection.request("createTab", window, ["url": "https://pinned.example/", "title": "Pinned"]))
    let favorite = flareID(connection.request("createTab", window, ["url": "https://favorite.example/", "title": "Favorite"]))
    let plain = flareID(connection.request("createTab", window, ["url": "https://plain.example/a", "title": "Plain"]))
    let blank = flareID(connection.request("createTab", window, ["title": "New Tab"]))
    guard let pinned, let favorite, let plain, let blank else { check(false, "clear tabs are created"); return }
    _ = connection.request("pin", window, ["id": pinned.uuidString, "url": "https://pinned.example/"])
    _ = connection.request("favorite", window, ["id": favorite.uuidString, "url": "https://favorite.example/"])

    let cleared = connection.request("clearToday", window, ["urls": [plain.uuidString: "https://plain.example/live"]])
    let after = flareModel(connection.request("snapshot", window))
    let closed = Set((cleared["closedPages"] as? [String]) ?? [])
    check(flareOK(cleared) && closed == [plain.uuidString, blank.uuidString], "clearToday names every ordinary tab it removed")
    check(after?.workspace(space)?.tabs.isEmpty == true, "clearToday empties the Space's ordinary tabs")
    check(after?.location(of: pinned) != nil && after?.location(of: pinned) != .archived
          && after?.location(of: favorite) != nil && after?.location(of: favorite) != .archived, "pinned pages and Favorites stay")
    check(after?.archive.first(where: { $0.id == plain })?.url == "https://plain.example/live", "a cleared tab is archived with its live address")
    check(after?.archive.contains(where: { $0.id == blank }) == false, "a tab with no address is removed, not archived")
    check(flareOK(connection.request("reopenClosed", window)) && flareModel(connection.request("snapshot", window))?.workspace(space)?.tabs.contains(where: { $0.id == plain }) == true,
          "Reopen restores a cleared tab")
    check(flareCode(connection.request("clearToday", window, ["id": UUID().uuidString])) == "model", "clearing an unknown Space is refused")
}

@MainActor
private func flareSidebarFieldTests(root: URL) {
    let connection = FlareConnection(root)
    let window = UUID()
    guard flareModel(connection.request("openWindow", window)) != nil else { check(false, "sidebar window opens"); return }
    let first = flareID(connection.request("createTab", window, ["url": "https://one.example/", "title": "One"]))
    let second = flareID(connection.request("createTab", window, ["url": "https://two.example/", "title": "Two"]))
    guard let first, let second else { check(false, "sidebar tabs are created"); return }
    let empty = connection.request("snapshot", window)["splits"]!
    let prepared = connection.request("prepareSplit", window, ["id": first.uuidString, "target": second.uuidString, "name": "right", "expectedSplits": empty])
    let placed = connection.request("placeSplit", window, ["id": first.uuidString, "target": second.uuidString, "name": "right", "expectedSplits": empty, "token": prepared["splitToken"] ?? ""])
    let document = (try? FlareJSON.decoder().decode(SplitDocument.self, from: JSONSerialization.data(withJSONObject: placed["splits"] ?? [:])))
    let sidebar = connection.request("snapshot", window, ["sidebar": true])["sidebar"] as? [String: Any]
    let groups = (sidebar?["splitGroups"] as? [[String]])?.map { $0.compactMap(UUID.init(uuidString:)) }
    check(flareOK(placed) && groups == document?.groups.map(\.tabIDs) && groups?.first.map(Set.init) == [first, second], "splitGroups lists the Space's split in pane order")
    check(sidebar?["shortcutHints"] is [String: String], "the sidebar reply carries the shortcut hints")
    let other = flareID(connection.request("createWorkspace", window, ["name": "Other"]))
    let otherSidebar = connection.request("snapshot", window, ["sidebar": true])["sidebar"] as? [String: Any]
    check(other != nil && (otherSidebar?["splitGroups"] as? [[String]] ?? []).isEmpty, "splitGroups covers only the current Space")
}

@MainActor
private func flareLibraryTests(root: URL) {
    let connection = FlareConnection(root)
    let window = UUID()
    guard let home = flareModel(connection.request("openWindow", window))?.selectedWorkspaceID else { check(false, "library window opens"); return }
    let theme = WorkspaceTheme.presets.first!.theme
    let themed = flareID(connection.request("createWorkspace", window, ["name": "Themed", "theme": try! JSONSerialization.jsonObject(with: FlareJSON.encoder().encode(theme))]))
    let work = flareID(connection.request("createProfile", UUID(), ["name": "Work"]))
    let foreign = flareID(connection.request("createWorkspace", window, ["name": "Foreign", "profile": work?.uuidString ?? ""]))
    guard let themed, let work, let foreign else { check(false, "library Spaces are created"); return }
    let data = chromiumLayoutLibraryData(connection.handle, window: window)
    check(data?.spaces.map(\.id) == [home, themed, foreign], "the Library lists every Space in sidebar order, every profile included")
    check(data?.current == themed, "the Library knows the opening window's Space")
    check(data?.spaceProfiles == [foreign: work] && data?.profiles.map(\.id) == [work], "the Library knows each Space's profile")
    check(data?.themes[themed] == theme.sanitized() && data?.themes.count == 3, "the Library has each Space's effective theme")
    _ = connection.request("closeWindow", window)
    check(chromiumLayoutLibraryData(connection.handle, window: window) == nil, "a closed window's Library loads nothing")
}

@MainActor
private func flareSettingsTests(root: URL) {
    var connection: FlareConnection? = FlareConnection(root)
    var saw = (layout: 0, shortcuts: 0)
    let layoutObserver = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumLayoutDidChange"), object: nil, queue: nil) { _ in saw.layout += 1 }
    let shortcutObserver = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumShortcutsDidChange"), object: nil, queue: nil) { _ in saw.shortcuts += 1 }
    defer { NotificationCenter.default.removeObserver(layoutObserver); NotificationCenter.default.removeObserver(shortcutObserver) }

    var next = chromiumLayoutSettings(connection!.handle)
    next.displayName = "Night Owl"
    next.homepage = "https://start.example/"
    next.shortcutOverrides = ["IDC_NEW_TAB": KeyBinding(key: "y", command: true, option: true)]
    check(chromiumLayoutSaveSettings(connection!.handle, next) == nil, "Settings saves through the layout owner")
    check(saw.layout == 1 && saw.shortcuts == 1, "a settings save publishes the layout change and the shortcut change")
    check(chromiumLayoutSettings(connection!.handle) == next.sanitized(), "the owner's settings are the saved value")
    check(chromiumLayoutSaveSettings(connection!.handle, next) == nil && saw.layout == 1, "saving the same settings writes and publishes nothing")
    let shortcuts = connection!.request("shortcuts", UUID())["shortcuts"] as? [String: Any]
    check(shortcuts?["IDC_NEW_TAB"] != nil, "other operations read the settings the window saved")

    var refused = next
    refused.homepage = "file:///etc/passwd"
    refused.displayName = "Changed"
    check(chromiumLayoutSaveSettings(connection!.handle, refused) != nil, "an invalid value is refused with a reason")
    check(chromiumLayoutSettings(connection!.handle).displayName == "Night Owl", "a refused save changes nothing")

    connection = nil
    let reopened = FlareConnection(root)
    let read = chromiumLayoutSettings(reopened.handle)
    check(read.displayName == "Night Owl" && read.homepage == "https://start.example/" && read.shortcutOverrides == next.shortcutOverrides,
          "settings saved from the Settings window survive a restart")
}

@MainActor
private func flareLibraryInlineTests(root: URL) {
    let connection = FlareConnection(root)
    let window = UUID()
    guard flareModel(connection.request("openWindow", window)) != nil else { check(false, "inline library window opens"); return }
    let empty = chromiumLayoutLibraryData(connection.handle, window: window)
    check(empty?.downloads?.isEmpty == true && empty?.archived?.isEmpty == true, "the owner supplies the Library's lists, empty when there is nothing")

    let tab = flareID(connection.request("createTab", window, ["url": "https://plain.example/a", "title": "Plain"]))
    guard let tab else { check(false, "inline library tab is created"); return }
    _ = connection.request("clearToday", window, ["urls": [tab.uuidString: "https://plain.example/live"]])
    let filled = chromiumLayoutLibraryData(connection.handle, window: window)
    check(filled?.archived?.map(\.id) == [tab] && filled?.archived?.first?.url == "https://plain.example/live",
          "a cleared tab appears in the Library's archive list with its live address")
    check(flareOK(connection.request("restoreArchived", window, ["id": tab.uuidString])), "the archive row's restore is the layout's restoreArchived")
    check(chromiumLayoutLibraryData(connection.handle, window: window)?.archived?.isEmpty == true, "a restored tab leaves the Library's archive list")

    // The download ledger, through the projection (the ledger is filled by the engine's events, which a check does not run).
    let record = DownloadRecord(id: UUID(), filename: "a.zip", sourceURL: "https://example.com/a.zip", path: "/tmp/a.zip",
                                startedAt: Date(), finishedAt: nil, state: .inProgress, detail: nil)
    let layout = BrowserModel.fresh()
    let projected = ChromiumLibraryProjection.data(layout: layout, current: layout.selectedWorkspaceID, profiles: nil, settings: AppSettings(), downloads: [record], archived: nil)
    check(projected.downloads == [record] && projected.archived == nil, "the projection carries the ledger and leaves an unprovided list nil")
    check(ChromiumLibraryProjection.data(layout: layout, current: layout.selectedWorkspaceID, profiles: nil, settings: AppSettings()).downloads == nil,
          "callers that supply no lists keep the Library's open-the-panel pages")

    // Library rows: downloads (with the ledger's facts) and Site Styles come from the owner.
    let rows = [ChromiumDownloadRow(id: record.id, filename: "a.zip", path: "/tmp/a.zip", sourceURL: record.sourceURL, state: "inProgress", detail: nil,
                                    progress: 0.5, canPause: true, canResume: false, canRetry: false, canCancel: true, exists: false)]
    let withRows = ChromiumLibraryProjection.data(layout: layout, current: layout.selectedWorkspaceID, profiles: nil, settings: AppSettings(),
                                                  downloads: [record], downloadRows: rows, boosts: [])
    check(withRows.downloadRows == rows && withRows.boosts?.isEmpty == true, "the projection carries the ledger's rows and the Site Styles")
    check(ChromiumLibraryProjection.data(layout: layout, current: layout.selectedWorkspaceID, profiles: nil, settings: AppSettings()).boosts == nil,
          "an unsupplied Site Style list stays nil")
    let owned = chromiumLayoutLibraryData(connection.handle, window: window)
    check(owned?.downloadRows?.isEmpty == true && owned?.boosts?.isEmpty == true, "the owner supplies the ledger rows and Site Styles, empty when there are none")
    for (operation, action) in ChromiumLibraryProjection.downloadActions {
        check(ChromiumLibraryProjection.rowOperations.contains(operation) && !action.isEmpty, "\(operation) is a Library row operation running the \(action) download action")
    }
    check(Set(DownloadRowAction.allCases.compactMap(\.libraryOperation)).isSubset(of: ChromiumLibraryProjection.rowOperations),
          "every operation a download row can send is one the owner answers")
    check(ChromiumLibraryProjection.rowOperations.isSuperset(of: [LibraryModel.clearDownloads, BoostsPageLogic.toggleOperation, BoostsPageLogic.editOperation]),
          "Clear, the Site Style switch and Site Style Edit are row operations")
    let boostPayload = LibraryActions.data("setBoostEnabled", record: tab, enabled: false)
    let boostFields = try? JSONSerialization.jsonObject(with: boostPayload) as? [String: Any]
    check(boostFields?["record"] as? String == tab.uuidString && boostFields?["enabled"] as? Bool == false, "the Site Style switch names its Site Style and the new state")

    for operation in ["restoreArchived", "openDownload", "revealDownload"] {
        let payload = LibraryActions.data(operation, record: tab)
        check(ChromiumLibraryProjection.rowOperations.contains(operation) && ChromiumLibraryProjection.actionText(payload) != nil
              && (try? JSONSerialization.jsonObject(with: payload) as? [String: String])?["record"] == tab.uuidString,
              "the Library's \(operation) row action is a forwardable object naming its record")
    }
}

@MainActor
private func flareProfileEditingTests(root: URL) {
    let connection = FlareConnection(root)
    var asked: [(UUID, String)] = []
    let editing = chromiumLayoutProfileEditing(connection.handle) { id, name in asked.append((id, name)); return name == "Refused" ? "Not now." : nil }
    func profiles() -> [ChromiumProfiles.Profile] { (try? FlareJSON.decoder().decode(ChromiumProfiles.self, from: JSONSerialization.data(withJSONObject: connection.request("profiles", UUID())["profiles"] ?? [:])))?.profiles ?? [] }

    check(editing.create("Work") == nil && profiles().map(\.name) == ["Work"], "Profile Settings creates a profile through createProfile")
    check(editing.create("Work") != nil && profiles().count == 1, "a duplicate name is refused with a reason and adds nothing")
    guard let work = profiles().first?.id else { check(false, "profile editing profile exists"); return }
    check(editing.rename(work, "Office") == nil && profiles().first?.name == "Office", "Profile Settings renames through renameProfile")
    check(editing.rename(UUID(), "Ghost") != nil && editing.rename(work, "   ") != nil, "renaming an unknown profile or to a blank name is refused")

    check(editing.delete(work) == nil && asked.count == 1 && asked[0] == (work, "Office"), "delete hands the profile and its name to the native flow, which owns the removal")
    check(editing.delete(UUID()) == "That profile no longer exists." && asked.count == 1, "deleting an unknown profile never reaches the native flow")
    _ = editing.create("Refused")
    let refused = profiles().first { $0.name == "Refused" }?.id
    check(refused.flatMap { editing.delete($0) } == "Not now.", "the native flow's refusal reaches the panel")

    // The default hand-off: the shell answers the notification, and with no shell listening the delete is refused.
    check(ChromiumProfileDeleteRequest.post(UUID(), "X") != nil, "with no native shell listening a delete is refused, not silently dropped")
    let observer = NotificationCenter.default.addObserver(forName: ChromiumProfileDeleteRequest.name, object: nil, queue: nil) { note in
        guard let reply = note.userInfo?["reply"] as? NSMutableDictionary else { return }
        reply["handled"] = true
        if note.userInfo?["name"] as? String == "No" { reply["error"] = "Open windows use it." }
    }
    defer { NotificationCenter.default.removeObserver(observer) }
    check(ChromiumProfileDeleteRequest.post(UUID(), "Yes") == nil && ChromiumProfileDeleteRequest.post(UUID(), "No") == "Open windows use it.",
          "the shell's reply (handled, optional refusal) is what the panel sees")
}

@MainActor
private func flareSpaceIconTests() {
    var model = BrowserModel.fresh()
    let id = model.selectedWorkspaceID
    let layout = ChromiumSidebarLayout(model: model)
    check(layout.spaces.first { $0.id == id }?.icon == model.workspace(id)?.icon, "a Space with no emoji has no icon in the sidebar layout")
    try? model.updateWorkspace(id, name: "A", icon: "🎨", color: .blue)
    let withIcon = ChromiumSidebarLayout(model: model)
    check(withIcon.spaces.first { $0.id == id }?.icon == "🎨", "the sidebar layout carries each Space's emoji")
    let plain = ChromiumSidebarLayout.Space(id: id, name: "A", badge: "A", glyph: nil)
    check(plain.icon == nil && plain.profile == nil, "existing Space initialisers compile with the icon defaulting to nil")
    check((try? JSONDecoder().decode(ChromiumSidebarLayout.Space.self, from: Data(#"{"id":"\#(id.uuidString)","name":"A","badge":"A"}"#.utf8)))?.icon == nil,
          "a layout without an icon decodes")
}
