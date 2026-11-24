import SwiftUI
import AppKit
import Foundation

// Spaces > Delete Space, a renamed tab's name through close/archive/restore, other windows after a
// Space is deleted, and one Delete Profile confirmation. Windowless: no alert is shown, no window opens.

private final class SpaceLayoutConnection {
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

private var layoutRequests: [String] = []

private func layoutModel(_ reply: [String: Any]) -> BrowserModel? {
    guard let layout = reply["layout"] else { return nil }
    return try? FlareJSON.decoder().decode(BrowserModel.self, from: JSONSerialization.data(withJSONObject: layout))
}

@MainActor
func runSpaceDeletionTests(root: URL) {
    spaceMenuTests()
    spaceRenameArchiveTests()
    spaceSelectionTests()
    spaceBridgeTests(root: root.appendingPathComponent("flare-space-deletion", isDirectory: true))
    spaceProfileAlertTests()
}

@MainActor
private func spaceMenuTests() {
    check(BrowserAction.deleteSpace.shortcutID == "deleteWorkspace", "the registry still names Delete Space deleteWorkspace")
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    check(!model.menuCommand("deleteSpace"), "Delete Space from the menu needs a layout")
    let layout = ChromiumSidebarLayout(model: .fresh())
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: true, workspaceLayout: layout)
    check(!model.menuCommand("deleteSpace"), "a private window refuses Delete Space")
    // The only Space: the menu command is handled (it says why the Space stays) and nothing is asked of the layout.
    layoutRequests = []
    let quiet = ChromiumSidebarModel(context: NSObject(), action: { request, _ in if let request { layoutRequests.append(String(cString: request)) } })
    quiet.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    check(quiet.menuCommand("deleteSpace") && !layoutRequests.contains { $0.contains("deleteWorkspace") }, "the last Space is not deleted from the menu")
}

@MainActor
private func spaceRenameArchiveTests() {
    var model = BrowserModel.fresh()
    let home = model.selectedWorkspaceID
    let tab = UUID(), other = UUID()
    try? model.addTab(TabRecord(id: tab, url: "https://docs.example/", title: "Docs"), select: true)
    try? model.addTab(TabRecord(id: other, url: "https://other.example/", title: "Other"), select: false)
    try? model.rename(tab, to: "  Reading list ")
    let entry = try? model.archive(tab, reason: .closed)
    check(entry?.customTitle == "Reading list" && entry?.displayTitle == "Reading list", "closing a renamed tab keeps its name in the Archive")
    let data = try? JSONEncoder().encode(model)
    let back = data.flatMap { try? JSONDecoder().decode(BrowserModel.self, from: $0) }
    check(back?.archived(tab)?.customTitle == "Reading list", "the name survives the saved document")
    check(back?.sanitized().archived(tab)?.customTitle == "Reading list", "and sanitizing")
    _ = try? model.restore(tab)
    check(model.workspace(home)?.tabs.first(where: { $0.id == tab })?.customTitle == "Reading list", "restoring brings the name back with the tab")
    check(model.workspace(home)?.tabs.first(where: { $0.id == tab })?.title == "Docs", "the page's own title is untouched")

    var plain = BrowserModel.fresh()
    let unnamed = UUID()
    try? plain.addTab(TabRecord(id: unnamed, url: "https://plain.example/", title: "Plain"), select: true)
    _ = try? plain.archive(unnamed, reason: .inactive)
    check(plain.archived(unnamed)?.customTitle == nil && plain.archived(unnamed)?.displayTitle == "Plain", "an unnamed tab archives as before")
    _ = try? plain.restore(unnamed)
    check(plain.workspaces[0].tabs.first?.customTitle == nil, "and restores unnamed")

    let legacy = #"{"id":"\#(UUID().uuidString)","url":"https://old.example/","title":"Old","archivedAt":0,"lastActiveAt":0,"workspaceID":"\#(UUID().uuidString)","workspaceName":"Home","reason":"closed"}"#
    check((try? FlareJSON.decoder().decode(ArchivedTab.self, from: Data(legacy.utf8)))?.customTitle == nil, "an archive saved before this field still loads")

    var hostile = model
    _ = try? hostile.rename(other, to: "Keep\u{0007}me")
    _ = try? hostile.archive(other, reason: .closed)
    check(hostile.sanitized().archived(other)?.customTitle == SessionSanitizer.cleanName("Keep\u{0007}me"), "the archived name is cleaned by the store's rule")

    var closing = BrowserModel.fresh()
    let doomed = closing.workspaces[0].id
    _ = try? closing.addWorkspace(name: "Second", icon: nil, color: .blue)
    let named = UUID()
    closing.selectedWorkspaceID = doomed
    try? closing.addTab(TabRecord(id: named, url: "https://named.example/", title: "Named"), select: true)
    try? closing.rename(named, to: "Mine")
    _ = try? closing.deleteWorkspace(doomed, .closeTabs)
    check(closing.archived(named)?.customTitle == "Mine" && closing.archived(named)?.reason == .spaceDeleted, "deleting a Space archives a renamed tab under its name")

    var launch = BrowserModel.fresh()
    let launched = UUID()
    try? launch.addTab(TabRecord(id: launched, url: "https://launch.example/", title: "Launch"), select: true)
    try? launch.rename(launched, to: "Pinned idea")
    launch.archiveRegularTabsAtLaunch()
    check(launch.archived(launched)?.customTitle == "Pinned idea", "a tab not reopened at launch keeps its name")
}

@MainActor
private func spaceSelectionTests() {
    var model = BrowserModel.fresh()
    let home = model.selectedWorkspaceID
    guard let garden = try? model.addWorkspace(name: "Garden", icon: nil, color: .green) else { check(false, "second Space"); return }
    model.selectedWorkspaceID = garden
    let there = WindowSelectionDocument(model: model)
    model.selectedWorkspaceID = home
    let here = WindowSelectionDocument(model: model)
    _ = try? model.deleteWorkspace(garden, .closeTabs)
    check(there.workspace == garden, "the other window still names the deleted Space")
    let fixed = there.reconciled(with: model, fallback: home)
    check(fixed.workspace == home && fixed.pages[garden] == nil, "it moves to the deleting window's Space and forgets the gone one's page")
    check(there.reconciled(with: model, fallback: UUID()).workspace == model.selectedWorkspaceID, "a fallback that is gone too uses the shared selection")
    check(here.reconciled(with: model, fallback: UUID()) == here, "a selection that still resolves is untouched")
}

@MainActor
private func spaceBridgeTests(root: URL) {
    let connection = SpaceLayoutConnection(root)
    let first = UUID(), second = UUID()
    guard let home = layoutModel(connection.request("openWindow", first))?.selectedWorkspaceID else { check(false, "first window opens"); return }
    _ = connection.request("openWindow", second)
    guard let garden = (connection.request("createWorkspace", first, ["name": "Garden"])["id"] as? String).flatMap(UUID.init(uuidString:)) else { check(false, "Garden is created"); return }
    _ = connection.request("selectWorkspace", second, ["id": garden.uuidString])
    check(layoutModel(connection.request("snapshot", second))?.selectedWorkspaceID == garden, "the second window shows Garden")
    _ = connection.request("selectWorkspace", first, ["id": home.uuidString])
    let deleted = connection.request("deleteWorkspace", first, ["id": garden.uuidString])
    check(deleted["ok"] as? Bool == true, "the first window deletes Garden")
    let after = layoutModel(connection.request("snapshot", second))
    check(after?.workspace(garden) == nil && after?.selectedWorkspaceID == home, "the second window is reconciled onto an existing Space")
    let reopened = SpaceLayoutConnection(root)
    _ = reopened.request("openWindow", second)
    check(layoutModel(reopened.request("snapshot", second))?.selectedWorkspaceID == home, "and its saved selection no longer names the deleted Space")
}

@MainActor
private func spaceProfileAlertTests() {
    let alert = ChromiumProfileDeleteAlert.make(name: "Work")
    check(alert.buttons.map(\.title) == ["Cancel", "Delete Profile"], "Cancel first, then Delete Profile")
    check(alert.buttons[0].keyEquivalent == "\r" && alert.buttons[1].keyEquivalent == "", "Return is Cancel; Delete Profile has no key")
    check(alert.buttons[1].hasDestructiveAction && !alert.buttons[0].hasDestructiveAction, "only Delete Profile is destructive")
    check(ChromiumProfileDeleteAlert.escapeIndex == 0 && ChromiumProfileDeleteAlert.deleteResponse == .alertSecondButtonReturn, "Escape cancels; only the second button deletes")
    check(alert.informativeText.contains("Work"), "it names the profile")
    // The native shell takes the same alert from Swift rather than building its own.
    if let raw = "Work".withCString({ flareMakeProfileDeleteAlert($0) }) {
        let shared = Unmanaged<NSAlert>.fromOpaque(raw).takeRetainedValue()
        check(shared.buttons.map(\.title) == alert.buttons.map(\.title) && shared.buttons[0].keyEquivalent == "\r" && shared.buttons[1].keyEquivalent == "" && shared.informativeText == alert.informativeText,
              "the sidebar's Delete Profile uses that same alert")
    } else { check(false, "the shared alert is made on the main thread") }
}
