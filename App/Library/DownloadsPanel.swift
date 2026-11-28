import AppKit
import SwiftUI

/// The Downloads window of the Chromium preview: the same Downloads page the Library shows (`DownloadsPage`: rows grouped by
/// day with hover actions) and the recent-files shelf, over the Space theme when one is given. It reads the layout owner's ledger and sends every action back through `perform`, which the
/// native shell answers; it keeps no copy of its own. A private window's panel shows only the private session's list.
@MainActor
enum ChromiumDownloadsPanel {
    private static var panels: [ObjectIdentifier: ChromiumDownloadsWindow] = [:]

    /// One panel per browser window. `perform` returns nil on success or a message to show.
    /// `theme` is the window's Space theme (nil draws the kit's neutral material).
    static func show(parent: NSWindow, isPrivate: Bool, ledger: ChromiumDownloadLedger, directory: URL, theme: WorkspaceTheme? = nil,
                     perform: @escaping (String, UUID?) -> String?) {
        let key = ObjectIdentifier(parent)
        if let open = panels[key] { open.reload(); open.window.makeKeyAndOrderFront(nil); return }
        let panel = ChromiumDownloadsWindow(key: key, parent: parent, isPrivate: isPrivate, ledger: ledger, directory: directory, theme: theme, perform: perform)
        panels[key] = panel
        panel.window.center()
        panel.window.makeKeyAndOrderFront(nil)
    }

    static func didClose(_ panel: ChromiumDownloadsWindow) {
        if panels[panel.key] === panel { panels.removeValue(forKey: panel.key) }
    }

    static func closeAll() { for panel in Array(panels.values) { panel.window.close() } }
}

@MainActor
final class ChromiumDownloadsModel: ObservableObject, DownloadListing {
    enum Tab: Hashable { case downloads, recent }
    @Published private(set) var records: [DownloadRecord] = []
    @Published private(set) var progress: [UUID: Double] = [:]
    /// The ledger's facts per download (what can be paused, resumed, retried; whether the file exists).
    @Published private(set) var rows: [ChromiumDownloadRow] = []
    @Published var query = ""
    @Published var problem: String?
    @Published var tab = Tab.downloads
    let ledger: ChromiumDownloadLedger
    init(ledger: ChromiumDownloadLedger) { self.ledger = ledger; reload() }
    func reload() { records = ledger.records; progress = ledger.progress; rows = ledger.rows() }
    func canResume(_ id: UUID) -> Bool { ledger.canResume(id) }
    func canRetry(_ id: UUID) -> Bool { ledger.canRetry(id) }
    func retryNote(_ id: UUID) -> String? { ledger.retryNote(id) }
    var visible: [DownloadRecord] {
        records.reversed().filter { SearchText.matches(query, in: [$0.filename, $0.path, $0.sourceURL ?? ""]) }
    }
    /// Every row of the page, newest first; the page filters them by `query`.
    var entries: [DownloadEntry] {
        DownloadsPageLogic.entries(records: records, rows: rows, exists: { FileManager.default.fileExists(atPath: $0) }, size: DownloadsPageLogic.fileSize)
    }
}

@MainActor
final class ChromiumDownloadsWindow: NSObject, NSWindowDelegate {
    let key: ObjectIdentifier
    let window: NSWindow
    let model: ChromiumDownloadsModel
    private let perform: (String, UUID?) -> String?
    private var observers: [NSObjectProtocol] = []
    /// The Recent Files shelf's choices (which kinds of file it lists); re-read whenever the window comes forward, since
    /// Settings may have changed them while this window stayed open.
    private var settings: SettingsModel?

    init(key: ObjectIdentifier, parent: NSWindow, isPrivate: Bool, ledger: ChromiumDownloadLedger, directory: URL, theme: WorkspaceTheme?,
         perform: @escaping (String, UUID?) -> String?) {
        self.key = key
        self.perform = perform
        model = ChromiumDownloadsModel(ledger: ledger)
        window = PanelChrome.make(.list, theme: theme)
        super.init()
        window.title = isPrivate ? "Private Downloads" : "Downloads"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let media = ChromiumMediaLibrary.model(directory: directory)
        let settings = SettingsModel(store: SettingsStore(directory: directory))
        self.settings = settings
        window.contentView = PanelWindow.hosting(ChromiumDownloadsView(model: model, media: media, settings: settings, isPrivate: isPrivate, theme: theme) { [weak self] action, id in self?.run(action, id) })
        ChromiumKeyLoop.configure(window)
        observers.append(NotificationCenter.default.addObserver(forName: .chromiumDownloadsDidChange, object: ledger, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        })
        // The panel belongs to its browser window; closing that window closes it.
        observers.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.window.close() }
        })
    }

    func reload() { model.reload() }

    private func run(_ action: String, _ id: UUID?) {
        model.problem = perform(action, id)
        reload()
    }

    func windowDidBecomeKey(_ notification: Notification) { settings?.reloadFromStore() }

    func windowWillClose(_ notification: Notification) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        ChromiumDownloadsPanel.didClose(self)
    }
}

private struct ChromiumDownloadsView: View {
    @ObservedObject var model: ChromiumDownloadsModel
    let media: MediaModel
    @ObservedObject var settings: SettingsModel
    let isPrivate: Bool
    let theme: WorkspaceTheme?
    let act: (String, UUID?) -> Void
    @StateObject private var page = DownloadsPageState()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            if model.tab == .recent {
                ScrollView {
                    RecentFilesShelf(media: media, downloads: model, settings: settings, secondaryText: Color.primary.opacity(0.62)) { model.tab = .downloads }
                        .frame(maxWidth: .infinity)
                }
                .scrollIndicators(.hidden)
            } else {
                DownloadsPage(entries: model.entries, query: model.query, actions: actions, state: page, problem: model.problem, dismissProblem: { model.problem = nil })
            }
            PanelHelpText(ChromiumDownloadsCopy.footer(isPrivate: isPrivate))
        }
        .padding(.horizontal, 18).padding(.top, PanelChrome.titleBarHeight + 8).padding(.bottom, 12)
        .animation(LibraryMotion.fade(reduced), value: model.tab)
        .panelThemedRoot(theme: theme)
    }

    private var header: some View {
        LibraryPageHeader(title: isPrivate ? "Private Downloads" : "Downloads") {
            PanelPillPicker(label: "Show", options: [("Downloads", ChromiumDownloadsModel.Tab.downloads), ("Recent Files", .recent)], selection: $model.tab)
            if model.tab == .downloads {
                LibrarySearchField(placeholder: LibrarySearchField.placeholder(for: "Downloads"), text: $model.query, width: 200)
                DownloadsClearButton(state: page, enabled: DownloadsPageLogic.hasFinished(model.entries))
            }
        }
    }

    private var actions: DownloadsPageActions {
        DownloadsPageActions(perform: { action, id in
            if action == .copyLink { DownloadLinks.copy(model.records.first { $0.id == id }?.sourceURL) } else { act(action.rawValue, id) }
        }, clearFinished: { act("clear", nil) })
    }
}

/// Pure presentation rules of the Downloads window.
enum ChromiumDownloadsCopy {
    /// The short note under the list.
    static func footer(isPrivate: Bool) -> String {
        isPrivate ? "Kept for this private session only. Removing a download from the list leaves the file on disk."
            : "Your last 1,000 downloads and any still running. Removing one from the list leaves the file on disk."
    }
}
