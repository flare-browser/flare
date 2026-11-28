import SwiftUI
import AppKit
import Foundation

// Sidebar actions that were missing: Rename for an open tab (inline in its row) and Delete Space (a confirmation that
// defaults to Cancel). The rules are pure so the layout suite can check them; the layout owner (LayoutBridge) applies the
// change: `renamePage` stores a custom title on the tab, `deleteWorkspace` archives the Space's pages and removes it.

/// Rename for an open tab. The custom title wins over the page's own title and survives title updates; a blank name
/// returns to the page's own title.
enum ChromiumTabRename {
    /// What the row shows: the custom title, else the live page's title, else the saved one.
    static func shownTitle(custom: String?, live: String?, stored: String) -> String {
        if let custom, !custom.isEmpty { return custom }
        return live ?? stored
    }
    /// What a committed draft asks the layout for: nil when nothing changes, "" to return to the page's own title,
    /// else the cleaned name.
    static func outcome(draft: String, custom: String?, shown: String) -> String? {
        guard let name = SessionSanitizer.cleanName(draft) else { return custom == nil ? nil : "" }
        return name == shown ? nil : name
    }
}

/// The confirmation before a Space is deleted. The first button is the alert's default, so Return cancels.
struct ChromiumSpaceDeletion: Equatable {
    var title: String
    var message: String
    /// Cancel first (the default), then the destructive button.
    var buttons: [String]
    static let confirmIndex = 1

    /// The last Space cannot be deleted (Flare always keeps one): nil, and the caller says so instead.
    static func prompt(name: String, spaces: Int) -> ChromiumSpaceDeletion? {
        guard spaces > 1 else { return nil }
        let shown = name.isEmpty ? "this Space" : "“\(name)”"
        return ChromiumSpaceDeletion(
            title: "Delete \(shown)?",
            message: "Its tabs, pinned pages and Favorites move to the Archive, where they can be restored. The Space itself, its theme and its folders are removed.",
            buttons: ["Cancel", "Delete Space"])
    }
    static let lastSpaceNotice = "Flare keeps at least one Space."

    func confirms(_ response: NSApplication.ModalResponse) -> Bool {
        response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue == Self.confirmIndex
    }
    @MainActor func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        for button in buttons { alert.addButton(withTitle: button) }
        if alert.buttons.indices.contains(Self.confirmIndex) { alert.buttons[Self.confirmIndex].hasDestructiveAction = true }
        return alert
    }
}

extension ChromiumSidebarModel {
    /// Rename in a tab's menu: its row turns into a text field holding the shown title.
    func beginTabRename(_ record: UUID) {
        guard !snapshot.isPrivate, let tab = snapshot.workspaceLayout?.workspace.tabs.first(where: { $0.id == record }) else { return }
        gesture.cancel()
        tabNameDraft = ChromiumTabRename.shownTitle(custom: tab.customTitle, live: livePage(record)?.title, stored: tab.title)
        renamingTab = record
    }
    /// Return (or leaving the field) saves the name once; an unchanged name sends nothing.
    func commitTabRename() {
        guard let record = renamingTab else { return }
        renamingTab = nil
        guard let tab = snapshot.workspaceLayout?.workspace.tabs.first(where: { $0.id == record }) else { return }
        let shown = ChromiumTabRename.shownTitle(custom: tab.customTitle, live: livePage(record)?.title, stored: tab.title)
        if let name = ChromiumTabRename.outcome(draft: tabNameDraft, custom: tab.customTitle, shown: shown) { send(.renamePage, record: record, name: name) }
    }
    /// Escape, or the row going away mid-edit: nothing is saved.
    func cancelTabRename(_ record: UUID? = nil) {
        guard renamingTab != nil, record == nil || renamingTab == record else { return }
        renamingTab = nil
    }
    /// Delete Space…: confirms (Cancel is the default), then asks the layout owner. The last Space says why it stays.
    func requestDeleteSpace(_ space: ChromiumSidebarLayout.Space) {
        guard !snapshot.isPrivate, let layout = snapshot.workspaceLayout else { return }
        guard let prompt = ChromiumSpaceDeletion.prompt(name: space.name, spaces: layout.spaces.count) else {
            feedback.show(ChromiumSpaceDeletion.lastSpaceNotice, kind: .failure)
            return
        }
        let id = space.id
        let alert = prompt.makeAlert()
        let finish: (NSApplication.ModalResponse) -> Void = { [weak self] response in
            if prompt.confirms(response) { self?.send(.deleteWorkspace, workspace: id) }
        }
        if let window = NSApp.keyWindow { alert.beginSheetModal(for: window, completionHandler: finish) }
        else { finish(alert.runModal()) }
    }
}

/// The row's title while it is being renamed.
struct ChromiumInlineTabName: View {
    @ObservedObject var model: ChromiumSidebarModel
    let record: UUID
    @FocusState private var focused: Bool
    var body: some View {
        TextField("Tab name", text: $model.tabNameDraft)
            .textFieldStyle(.plain)
            .font(SidebarMetrics.selectedTitleFont)
            .focused($focused)
            .onSubmit { model.commitTabRename() }
            .onExitCommand { model.cancelTabRename() }
            .onAppear { focused = true }
            .onChange(of: focused) { now in if !now { model.commitTabRename() } }
            .onDisappear { model.cancelTabRename(record) }
            .accessibilityLabel("Tab name")
    }
}
