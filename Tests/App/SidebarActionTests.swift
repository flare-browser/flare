import SwiftUI
import AppKit
import Foundation

// Sidebar actions: Rename for an open tab, Delete Space, and the Library landing motion. Windowless: never opens Chromium,
// an alert or a window. The model's requests go through its real action callback; the layout owner's side runs through the
// real `flareLayoutCreate`/`flareLayoutExecute` bridge.

private var actionRequests: [[String: Any]] = []

private final class ActionConnection {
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

private func actionModel(_ reply: [String: Any]) -> BrowserModel? {
    guard let layout = reply["layout"] else { return nil }
    return try? FlareJSON.decoder().decode(BrowserModel.self, from: JSONSerialization.data(withJSONObject: layout))
}
private func actionID(_ reply: [String: Any]) -> UUID? { (reply["id"] as? String).flatMap(UUID.init(uuidString:)) }
private func actionOK(_ reply: [String: Any]) -> Bool { reply["ok"] as? Bool == true }

@MainActor
func runSidebarActionTests(root: URL) {
    actionRenameRuleTests()
    actionDeletionPromptTests()
    actionModelTests()
    actionBridgeRenameTests(root: root.appendingPathComponent("flare-action-rename", isDirectory: true))
    actionBridgeDeleteTests(root: root.appendingPathComponent("flare-action-delete", isDirectory: true))
    actionLandingMotionTests()
}

@MainActor
private func actionRenameRuleTests() {
    typealias R = ChromiumTabRename
    check(R.shownTitle(custom: "Mine", live: "Live", stored: "Old") == "Mine", "a custom title wins over the live title")
    check(R.shownTitle(custom: "", live: "Live", stored: "Old") == "Live", "an empty custom title is no custom title")
    check(R.shownTitle(custom: nil, live: nil, stored: "Old") == "Old", "without a live page the saved title shows")
    check(R.outcome(draft: "  Reading list \n", custom: nil, shown: "Docs") == "Reading list", "a new name is trimmed and sent")
    check(R.outcome(draft: "Docs", custom: nil, shown: "Docs") == nil, "an unchanged name sends nothing and sets no custom title")
    check(R.outcome(draft: "Mine", custom: "Mine", shown: "Mine") == nil, "an unchanged custom name sends nothing")
    check(R.outcome(draft: "   ", custom: nil, shown: "Docs") == nil, "a blank draft without a custom title sends nothing")
    check(R.outcome(draft: "  ", custom: "Mine", shown: "Mine") == "", "a blank draft clears an existing custom title")
    check(R.outcome(draft: "A\u{0007}B", custom: nil, shown: "Docs") == SessionSanitizer.cleanName("A\u{0007}B"), "control characters are cleaned by the store's own rule")
    check(R.outcome(draft: String(repeating: "x", count: 5_000), custom: nil, shown: "Docs")?.count == SessionSanitizer.maxNameLength, "a very long name is cut at the store's limit")
}

@MainActor
private func actionDeletionPromptTests() {
    check(ChromiumSpaceDeletion.prompt(name: "Home", spaces: 1) == nil, "the last Space has no delete prompt")
    check(ChromiumSpaceDeletion.prompt(name: "Home", spaces: 0) == nil, "no Spaces, no prompt")
    guard let prompt = ChromiumSpaceDeletion.prompt(name: "Garden", spaces: 2) else { check(false, "two Spaces can delete one"); return }
    check(prompt.title.contains("Garden") && prompt.message.contains("Archive"), "the prompt names the Space and says where its pages go")
    check(prompt.buttons == ["Cancel", "Delete Space"], "Cancel is the first (default) button, then Delete Space")
    check(!prompt.confirms(.alertFirstButtonReturn) && prompt.confirms(.alertSecondButtonReturn), "only the second button confirms")
    check(!prompt.confirms(.cancel) && !prompt.confirms(.stop), "dismissing the alert never confirms")
    check(ChromiumSpaceDeletion.prompt(name: "", spaces: 3)?.title.contains("this Space") == true, "an unnamed Space still reads naturally")
    let alert = prompt.makeAlert()
    check(alert.buttons.map(\.title) == ["Cancel", "Delete Space"], "the built alert adds Cancel first, which AppKit makes the Return button")
    check(alert.buttons[1].hasDestructiveAction, "Delete Space is marked destructive")
}

@MainActor
private func actionModelTests() {
    let callback: FlareSidebarAction = { request, _ in
        guard let request, let data = String(cString: request).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if object["operation"] as? String == "newSpaceChanged" { return }
        actionRequests.append(object)
    }
    let model = ChromiumSidebarModel(context: NSObject(), action: callback)
    var layoutModel = BrowserModel.fresh()
    let tab = UUID()
    try? layoutModel.addTab(TabRecord(id: tab, url: "https://docs.example/", title: "Docs"), select: true)
    let layout = ChromiumSidebarLayout(model: layoutModel)
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)

    actionRequests = []
    model.beginTabRename(tab)
    check(model.renamingTab == tab && model.tabNameDraft == "Docs" && model.editorOpen, "Rename starts with the shown title and holds the editor open")
    model.tabNameDraft = "Reading"
    model.commitTabRename()
    check(model.renamingTab == nil && !model.editorOpen, "committing closes the inline field")
    check(actionRequests.count == 1 && actionRequests[0]["operation"] as? String == "renamePage" && actionRequests[0]["name"] as? String == "Reading"
          && actionRequests[0]["record"] as? String == tab.uuidString, "committing sends one renamePage for the tab")
    model.commitTabRename()
    check(actionRequests.count == 1, "committing twice (Return, then focus loss) sends once")

    actionRequests = []
    model.beginTabRename(tab); model.commitTabRename()
    check(actionRequests.isEmpty, "an unchanged title sends nothing")
    model.beginTabRename(tab); model.tabNameDraft = "Other"; model.cancelTabRename()
    check(actionRequests.isEmpty && model.renamingTab == nil, "Escape saves nothing")
    model.beginTabRename(tab); model.cancelTabRename(UUID())
    check(model.renamingTab == tab, "a stale row going away does not cancel another tab's edit")
    model.cancelTabRename(tab)
    check(model.renamingTab == nil, "the edited row going away cancels the edit")
    model.beginTabRename(UUID())
    check(model.renamingTab == nil, "an unknown tab cannot be renamed")

    var named = layoutModel
    try? named.rename(tab, to: "Reading")
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: ChromiumSidebarLayout(model: named))
    model.beginTabRename(tab); model.tabNameDraft = ""; model.commitTabRename()
    check(actionRequests.last?["operation"] as? String == "renamePage" && actionRequests.last?["name"] as? String == "", "a blank name sends the clear request")

    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: true, workspaceLayout: nil)
    model.beginTabRename(tab)
    check(model.renamingTab == nil, "a private window cannot rename")

    // Delete Space on the last Space: no request, no alert, a toast says why.
    actionRequests = []
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    guard let only = layout.spaces.first else { check(false, "the fresh layout has a Space"); return }
    model.requestDeleteSpace(only)
    check(actionRequests.isEmpty, "Delete Space on the last Space sends nothing")
    check(model.feedback.toast?.message == ChromiumSpaceDeletion.lastSpaceNotice && model.feedback.toast?.kind == .failure, "the last Space explains why it stays")

    let old = try? JSONDecoder().decode(TabRecord.self, from: Data(#"{"id":"\#(tab.uuidString)","url":"https://a.example/","title":"A","lastActiveAt":0}"#.utf8))
    check(old != nil && old?.customTitle == nil, "a saved tab from before Rename still decodes")
}

@MainActor
private func actionBridgeRenameTests(root: URL) {
    let connection = ActionConnection(root)
    let window = UUID()
    guard let space = actionModel(connection.request("openWindow", window))?.selectedWorkspaceID else { check(false, "action window opens"); return }
    guard let tab = actionID(connection.request("createTab", window, ["url": "https://docs.example/a", "title": "Docs"])) else { check(false, "action tab is created"); return }
    check(actionOK(connection.request("renameTab", window, ["id": tab.uuidString, "name": "  Reading \n"])), "renaming an open tab succeeds")
    var tabs = actionModel(connection.request("snapshot", window))?.workspace(space)?.tabs
    check(tabs?.first(where: { $0.id == tab })?.customTitle == "Reading" && tabs?.first(where: { $0.id == tab })?.title == "Docs", "the custom title is stored beside the page title")
    _ = connection.request("updateTab", window, ["id": tab.uuidString, "url": "https://docs.example/b", "title": "Docs, page two"])
    tabs = actionModel(connection.request("snapshot", window))?.workspace(space)?.tabs
    check(tabs?.first(where: { $0.id == tab })?.customTitle == "Reading" && tabs?.first(where: { $0.id == tab })?.title == "Docs, page two", "a live title update keeps the custom title")
    let reopened = ActionConnection(root)
    check(actionModel(reopened.request("snapshot", window))?.workspace(space)?.tabs.first(where: { $0.id == tab })?.customTitle == "Reading", "the custom title is persisted")
    check(actionOK(connection.request("renameTab", window, ["id": tab.uuidString, "name": "  "])), "a blank name is accepted")
    check(actionModel(connection.request("snapshot", window))?.workspace(space)?.tabs.first(where: { $0.id == tab })?.customTitle == nil, "a blank name returns to the page's own title")
    check(!actionOK(connection.request("renameTab", window, ["id": UUID().uuidString, "name": "x"])), "an unknown tab is refused")
}

@MainActor
private func actionBridgeDeleteTests(root: URL) {
    let connection = ActionConnection(root)
    let window = UUID()
    guard let first = actionModel(connection.request("openWindow", window))?.selectedWorkspaceID else { check(false, "delete window opens"); return }
    let lone = connection.request("deleteWorkspace", window, ["id": first.uuidString])
    check(!actionOK(lone) && (lone["error"] as? [String: Any])?["code"] as? String == "model", "the last Space is refused by the layout owner")
    check(actionModel(connection.request("snapshot", window))?.workspace(first) != nil, "the last Space is still there")

    let created = connection.request("createWorkspace", window, ["name": "Garden"])
    guard let garden = actionID(created) else { check(false, "second Space is created"); return }
    guard let page = actionID(connection.request("createTab", window, ["url": "https://garden.example/", "title": "Garden", "target": garden.uuidString])),
          let blank = actionID(connection.request("createTab", window, ["title": "New Tab", "target": garden.uuidString])) else { check(false, "Garden tabs are created"); return }
    let deleted = connection.request("deleteWorkspace", window, ["id": garden.uuidString])
    let after = actionModel(connection.request("snapshot", window))
    check(actionOK(deleted) && Set((deleted["closedPages"] as? [String]) ?? []) == [page.uuidString, blank.uuidString], "Delete Space names the pages whose live tabs close")
    check(after?.workspace(garden) == nil && after?.workspace(first) != nil, "the Space is removed and the other stays")
    check(after?.selectedWorkspaceID == first, "the window moves to the remaining Space")
    check(after?.archive.contains(where: { $0.id == page && $0.workspaceName == "Garden" }) == true, "its web pages are archived with the Space's name")
    check(after?.archive.contains(where: { $0.id == blank }) == false, "a blank tab is discarded, not archived")
    check(!actionOK(connection.request("deleteWorkspace", window, ["id": garden.uuidString])), "deleting it again is refused")
    check(actionModel(ActionConnection(root).request("snapshot", window))?.workspace(garden) == nil, "the deletion is persisted")
}

@MainActor
private func actionLandingMotionTests() {
    typealias M = ChromiumSpaceDragMetrics
    check(M.landingIn(true) == .easeOut(duration: 0.15) && M.landingOut(true) == .easeOut(duration: 0.2), "Reduce Motion lands with a fade, not a spring")
    check(M.landingIn(false) != M.landingIn(true) && M.landingOut(false) != M.landingOut(true), "otherwise the landing springs")
    check(M.landingScale > 1 && M.landingScale < 1.1 && M.landingHold > 0 && M.landingHold < 2, "the settle is small and brief")
}
