import AppKit
import SwiftUI

/// Chromium presentation of Flare's shared archive: closed and auto-archived tabs, newest first and grouped by day, each with Restore.
/// The panel reads the canonical layout owner and restores through the parent window's native path, which binds a new
/// live page to the archived identity. It keeps no copy of the archive.
@MainActor
enum ChromiumArchivePanel {
    private static var panels: [UUID: ChromiumArchiveWindow] = [:]

    /// One panel per browser window. `restore` returns nil on success or a message to show.
    static func show(windowID: UUID, parent: NSWindow, entries: @escaping () -> [ArchivedTab], restore: @escaping (UUID) -> String?) {
        if let open = panels[windowID] { open.reload(); open.window.makeKeyAndOrderFront(nil); return }
        let panel = ChromiumArchiveWindow(windowID: windowID, parent: parent, entries: entries, restore: restore)
        panels[windowID] = panel
        panel.window.center()
        panel.window.makeKeyAndOrderFront(nil)
    }

    static func didClose(_ panel: ChromiumArchiveWindow) {
        if panels[panel.windowID] === panel { panels.removeValue(forKey: panel.windowID) }
    }

    static func closeAll() {
        for panel in Array(panels.values) { panel.window.close() }
    }
}

@MainActor
final class ChromiumArchiveModel: ObservableObject {
    @Published var entries: [ArchivedTab] = []
    @Published var query = ""
    @Published var problem: String?
    var visible: [ArchivedTab] {
        let needle = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let sorted = entries.sorted { $0.archivedAt > $1.archivedAt }
        guard !needle.isEmpty else { return sorted }
        return sorted.filter { $0.displayTitle.lowercased().contains(needle) || $0.url.lowercased().contains(needle) || $0.workspaceName.lowercased().contains(needle) }
    }
}

@MainActor
final class ChromiumArchiveWindow: NSObject, NSWindowDelegate {
    let windowID: UUID
    let window: NSWindow
    let model = ChromiumArchiveModel()
    private let entries: () -> [ArchivedTab]
    private let restore: (UUID) -> String?
    private var observer: NSObjectProtocol?

    init(windowID: UUID, parent: NSWindow, entries: @escaping () -> [ArchivedTab], restore: @escaping (UUID) -> String?) {
        self.windowID = windowID
        self.entries = entries
        self.restore = restore
        // The Space theme of the browser window it was opened from (the key window when the request came).
        PanelSpaceTheme.shared.refresh()
        let theme = PanelSpaceTheme.shared.theme
        window = PanelChrome.make(.list, theme: theme)
        super.init()
        window.title = "Archive"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = PanelWindow.hosting(ChromiumArchiveView(model: model, theme: theme, restore: { [weak self] id in self?.perform(id) }))
        ChromiumKeyLoop.configure(window)
        reload()
        // The panel belongs to its browser window; closing that window closes it.
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.window.close() }
        }
    }

    func reload() { model.entries = entries() }

    private func perform(_ id: UUID) {
        if let problem = restore(id) { model.problem = problem } else { model.problem = nil }
        reload()
    }

    func windowWillClose(_ notification: Notification) {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        ChromiumArchivePanel.didClose(self)
    }
}

/// The same Archived Tabs page the Library shows (grouped by day, Restore on each row), over the Space theme in the kit's
/// transparent-title-bar window; the header sits under the traffic lights' row.
private struct ChromiumArchiveView: View {
    @ObservedObject var model: ChromiumArchiveModel
    let theme: WorkspaceTheme?
    let restore: (UUID) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            LibraryPageHeader(title: "Archived Tabs", detail: model.entries.isEmpty ? nil : "\(model.entries.count)") {
                LibrarySearchField(placeholder: LibrarySearchField.placeholder(for: "Archived Tabs"), text: $model.query, width: 220)
            }
            ArchivePage(entries: model.entries, query: model.query, problem: model.problem, dismissProblem: { model.problem = nil }, restore: restore)
        }
        .padding(.horizontal, 18).padding(.top, PanelChrome.titleBarHeight + 8)
        .panelThemedRoot(theme: theme)
    }
}
