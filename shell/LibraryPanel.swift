import AppKit
import SwiftUI

// The Library as a borderless child window over the parent's content area. Rail on the left (Media,
// Downloads, Spaces, Site Styles, Archived Tabs); every section draws inline over the Space theme when its data is
// available (pages in Library*Page.swift), else a page that opens its panel through `act`. Called only by
// LayoutBridge.swift. No @State (use Flag/@StateObject); macOS 13.

/// What the Library shows, projected by the layout owner on every load.
struct ChromiumLibraryData {
    /// Every Space in sidebar order.
    var spaces: [Workspace]
    /// The Space the opening window shows.
    var current: UUID
    var profiles: [ChromiumProfiles.Profile]
    /// Space ID to profile ID; a Space not listed uses Default.
    var spaceProfiles: [UUID: UUID] = [:]
    /// Each Space's effective theme (its own, else inherited); a Space not listed draws plain (Monochrome).
    var themes: [UUID: WorkspaceTheme]
    /// The owner's download ledger and archive, when it supplies them: the Library then lists them inline. nil (the default)
    /// means "not provided"; the section then shows a page that opens the existing panel.
    var downloads: [DownloadRecord]? = nil
    var archived: [ArchivedTab]? = nil
    /// The ledger's facts for those downloads (`ChromiumDownloadLedger.rows()`): progress and what can be paused, resumed,
    /// retried or cancelled. nil: the rows offer only what each record's state allows, with unknown progress.
    var downloadRows: [ChromiumDownloadRow]? = nil
    /// The Site Styles, when the owner supplies them; nil keeps the page that opens the Site Styles window.
    var boosts: [ChromiumBoostInfo]? = nil
    /// Whether the Tidy Powerup is on: the Library offers Tidy only then, as the sidebar does.
    var tidyEnabled = true
}

/// Where the overlay sits: the parent's content area, raised to the window's top edge so it fully covers the toolbar band
/// (traffic lights, navigation icons, address text) instead of leaving them half-cut along its edge. The Library's own
/// Escape and close paths dismiss it.
enum LibraryGeometry {
    static func frame(content: NSRect, window: NSRect) -> NSRect {
        let extra = max(0, window.maxY - content.maxY)
        return NSRect(x: content.minX, y: content.minY, width: content.width, height: content.height + extra)
    }
}

@MainActor
enum ChromiumLibraryPanel {
    private static var session: LibrarySession?

    /// Shows (or brings forward and switches the section of) the Library over `parent`'s page area. `load` returns nil once
    /// the window is gone; `act` receives sidebar action JSON bytes for that window. A section that lives in another panel
    /// (Downloads, Site Styles, Archived Tabs, History) opens that panel instead, and closes the Library if it was open.
    static func show(section: LibrarySection, parent: NSWindow, load: @escaping () -> ChromiumLibraryData?, act: @escaping (Data) -> Void) {
        // History has no page here: it opens its own panel, and the Library gets out of the way.
        if !LibraryRoute.isOnRail(section), let data = LibraryActions.route(LibraryRoute.of(section)) {
            closeAll()
            act(data)
            return
        }
        if let session, session.parent === parent {
            session.model.reload()
            session.model.go(section)
            session.window.makeKeyAndOrderFront(nil)
            return
        }
        closeAll()
        guard let data = load() else { return }
        let created = LibrarySession(parent: parent, section: section, data: data, load: load, act: act)
        session = created
        created.present()
        // The Library stays up and on screen; a section that lives in another panel opens it on top.
        created.model.openPanelIfNeeded()
    }

    static func closeAll() {
        guard let closing = session else { return }
        session = nil
        closing.teardown()
    }

    fileprivate static func didEnd(_ ended: LibrarySession) {
        if session === ended { session = nil }
    }
}

// MARK: - Model

@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var section: LibrarySection
    @Published private(set) var data: ChromiumLibraryData
    @Published var query = ""
    /// Why the last Archive restore did not happen; cleared by the next restore or by dismissing the banner.
    @Published var archiveProblem: String?
    @Published private(set) var media: MediaModel?
    let downloadsPage = DownloadsPageState()
    private let load: () -> ChromiumLibraryData?
    private let act: (Data) -> Void
    /// The row operations the owner answers (`ChromiumLibraryProjection.rowOperations`); a row offers only these.
    let operations: Set<String>
    var dismiss: () -> Void = {}

    init(section: LibrarySection, data: ChromiumLibraryData, load: @escaping () -> ChromiumLibraryData?, act: @escaping (Data) -> Void,
         operations: Set<String> = ChromiumLibraryProjection.rowOperations) {
        self.section = section; self.data = data; self.load = load; self.act = act; self.operations = operations
        media = Self.model()
    }

    private static func model() -> MediaModel? {
        ChromiumMediaLibrary.directory.map { ChromiumMediaLibrary.model(directory: $0) }
    }

    /// Shows `next` if it is on the rail (history and unknown sections are ignored).
    func select(_ next: LibrarySection) {
        guard LibraryRoute.isOnRail(next) else { return }
        if next != section { query = "" }
        section = next
        if media == nil { media = Self.model() }
    }

    /// Whether the section draws its own content in the Library (else it is a page that opens its panel).
    func embeds(_ candidate: LibrarySection) -> Bool {
        switch candidate {
        case .media, .spaces: return true
        case .downloads: return data.downloads != nil
        case .archive: return data.archived != nil
        case .boosts: return data.boosts != nil
        case .history: return false
        }
    }

    /// A rail click or request: show the section, and open its panel on top when the Library cannot show it itself.
    /// The Library stays where it is; only leaving it (Escape, Back, a page or Space choice) closes it.
    func go(_ next: LibrarySection) {
        select(next)
        openPanelIfNeeded()
    }

    /// The page's own button: always opens the section's panel.
    func openPanelNow() {
        guard let payload = LibraryActions.route(LibraryRoute.of(section)) else { return }
        perform(payload, dismiss: false)
    }

    func openPanelIfNeeded() {
        guard !embeds(section), let payload = LibraryActions.route(LibraryRoute.of(section)) else { return }
        perform(payload, dismiss: false)
    }

    /// Arrow keys: move the selection along the rail without opening panels.
    func step(_ delta: Int) {
        if let next = LibraryRoute.neighbor(of: section, step: delta) { select(next) }
    }

    func reload() {
        guard let fresh = load() else { dismiss(); return }
        data = fresh
    }

    func perform(_ payload: Data, dismiss leaves: Bool) {
        if leaves {
            // Leave first so focus is back on the window before it handles the action.
            DispatchQueue.main.async { [weak self] in self?.dismiss(); self?.act(payload) }
        } else {
            act(payload)
        }
    }

    var theme: WorkspaceTheme? { data.themes[data.current] }
    var columns: [LibraryColumn] { LibraryProjection.columns(data, query: query) }
    var boardActions: LibraryBoardActions { LibraryBoardActions { [weak self] payload, leaves in self?.perform(payload, dismiss: leaves) } }
    func openURL(_ url: URL) { perform(LibraryActions.data("instantLink", name: url.absoluteString, newTab: true), dismiss: true) }

    // MARK: Downloads

    var downloadEntries: [DownloadEntry] {
        DownloadsPageLogic.entries(records: data.downloads ?? [], rows: data.downloadRows,
                                   exists: { FileManager.default.fileExists(atPath: $0) }, size: DownloadsPageLogic.fileSize)
            .map { entry in var copy = entry; copy.actions = DownloadsPageLogic.supported(entry.actions, operations: operations); return copy }
    }

    var downloadActions: DownloadsPageActions {
        DownloadsPageActions(perform: { [weak self] action, id in self?.download(action, id) },
                             clearFinished: operations.contains(LibraryModel.clearDownloads) ? { [weak self] in self?.perform(LibraryActions.data(LibraryModel.clearDownloads), dismiss: false) } : nil)
    }

    /// The Library operation that clears finished downloads (no record).
    static let clearDownloads = "clearDownloads"

    private func download(_ action: DownloadRowAction, _ id: UUID) {
        if action == .copyLink { DownloadLinks.copy(data.downloads?.first { $0.id == id }?.sourceURL); return }
        guard let operation = action.libraryOperation, operations.contains(operation) else { return }
        perform(LibraryActions.data(operation, record: id), dismiss: false)
    }

    // MARK: Archive, Site Styles

    /// The owner answers `restoreArchived` through the fire-and-forget action channel, so the result is read back from its
    /// archive: an entry still listed afterwards was not restored.
    func restoreArchived(_ id: UUID) {
        perform(LibraryActions.data("restoreArchived", record: id), dismiss: false)
        reload()
        archiveProblem = ArchivePageLogic.restoreProblem(id, archive: data.archived)
    }

    var boostActions: BoostsPageActions {
        BoostsPageActions(
            toggle: operations.contains(BoostsPageLogic.toggleOperation) ? { [weak self] id, on in
                self?.perform(LibraryActions.data(BoostsPageLogic.toggleOperation, record: id, enabled: on), dismiss: false)
            } : nil,
            edit: operations.contains(BoostsPageLogic.editOperation) ? { [weak self] id in
                self?.perform(LibraryActions.data(BoostsPageLogic.editOperation, record: id), dismiss: false)
            } : nil,
            openPanel: { [weak self] in self?.openPanelNow() })
    }

}

// MARK: - Window

private final class LibraryWindow: NSWindow {
    var onCancel: () -> Void = {}
    var onStep: (Int) -> Void = { _ in }
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel() }
    /// Up and Down walk the rail unless a text field is being edited (arrow keys then belong to the field).
    override func keyDown(with event: NSEvent) {
        let plain = event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty
        if plain, !(firstResponder is NSText) {
            if event.keyCode == 125 { onStep(1); return }
            if event.keyCode == 126 { onStep(-1); return }
        }
        super.keyDown(with: event)
    }
}

@MainActor
private final class LibrarySession {
    weak var parent: NSWindow?
    let model: LibraryModel
    let window: NSWindow
    private var tokens: [(center: NotificationCenter, token: NSObjectProtocol)] = []

    init(parent: NSWindow, section: LibrarySection, data: ChromiumLibraryData, load: @escaping () -> ChromiumLibraryData?, act: @escaping (Data) -> Void) {
        self.parent = parent
        model = LibraryModel(section: LibraryRoute.isOnRail(section) ? section : .spaces, data: data, load: load, act: act)
        let created = LibraryWindow(contentRect: Self.frame(of: parent), styleMask: [.borderless], backing: .buffered, defer: false)
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = false
        created.isReleasedWhenClosed = false
        window = created
        created.onCancel = { ChromiumLibraryPanel.closeAll() }
        created.onStep = { [model] delta in model.step(delta) }
        model.dismiss = { ChromiumLibraryPanel.closeAll() }
        let host = PanelWindow.hosting(LibraryRootView(model: model))
        host.wantsLayer = true
        host.layer?.cornerRadius = 12
        host.layer?.masksToBounds = true
        created.contentView = host
    }

    static func frame(of parent: NSWindow) -> NSRect {
        LibraryGeometry.frame(content: parent.convertToScreen(parent.contentLayoutRect), window: parent.frame)
    }

    func present() {
        guard let parent else { return }
        parent.addChildWindow(window, ordered: .above)
        observe(parent)
        // A short fade in instead of a pop; none under Reduce Motion.
        let animate = !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.alphaValue = animate ? 0 : 1
        window.makeKeyAndOrderFront(nil)
        if animate { NSAnimationContext.runAnimationGroup { $0.duration = 0.16; window.animator().alphaValue = 1 } }
    }

    private func observe(_ parent: NSWindow) {
        let center = NotificationCenter.default
        add(center, NSWindow.didResizeNotification, parent) { [weak self] in
            guard let self, let parent = self.parent else { return }
            self.window.setFrame(Self.frame(of: parent), display: true)
        }
        for name in [NSWindow.willCloseNotification, NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            add(center, name, parent) { ChromiumLibraryPanel.closeAll() }
        }
        add(NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification, nil) { ChromiumLibraryPanel.closeAll() }
        add(center, Notification.Name("FlareChromiumLayoutDidChange"), nil) { [weak self] in self?.model.reload() }
        add(center, .chromiumDownloadsDidChange, nil) { [weak self] in self?.model.reload() }
    }

    private func add(_ center: NotificationCenter, _ name: Notification.Name, _ object: AnyObject?, _ body: @escaping @MainActor () -> Void) {
        let token = center.addObserver(forName: name, object: object, queue: .main) { _ in MainActor.assumeIsolated { body() } }
        tokens.append((center, token))
    }

    func teardown() {
        for entry in tokens { entry.center.removeObserver(entry.token) }
        tokens.removeAll()
        parent?.removeChildWindow(window)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        ChromiumLibraryPanel.didEnd(self)
        if let parent, parent.isVisible { parent.makeKeyAndOrderFront(nil) }
    }
}


// MARK: - Views

private struct LibraryRootView: View {
    @ObservedObject var model: LibraryModel
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 0) {
            LibraryRail(section: model.section, go: model.go, close: model.dismiss, settings: openSettings)
            VStack(alignment: .leading, spacing: 10) {
                LibraryTopBar(model: model)
                LibrarySectionContent(model: model)
                    .id(model.section)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .transition(.opacity)
            }
            .padding(.top, 16).padding(.horizontal, PanelKitMetric.gutter)
        }
        .animation(LibraryMotion.fade(reduced), value: model.section)
        .background(ChromiumThemeScrim(theme: model.theme))
        .background(ChromiumWorkspaceBackground(theme: model.theme))
        .workspaceThemeAppearance(model.theme)
        // Text and icons follow the Space theme's luminance, not the system appearance.
        .chromiumThemeContrast(model.theme)
        .foregroundStyle(Color.primary)
        .onExitCommand { model.dismiss() }
    }

    private func openSettings() { model.perform(LibraryActions.data("showSettings"), dismiss: true) }
}

/// One section's page. Sections without their data show a page that opens their own window.
private struct LibrarySectionContent: View {
    @ObservedObject var model: LibraryModel

    var body: some View {
        switch model.section {
        case .media: media
        case .spaces: spaces
        case .downloads where model.embeds(.downloads):
            DownloadsPage(entries: model.downloadEntries, query: model.query, actions: model.downloadActions, state: model.downloadsPage)
        case .archive where model.embeds(.archive):
            ArchivePage(entries: model.data.archived ?? [], query: model.query, problem: model.archiveProblem,
                        dismissProblem: { model.archiveProblem = nil }, restore: model.restoreArchived)
        case .boosts where model.embeds(.boosts):
            BoostsPage(cards: BoostsPageLogic.cards(model.data.boosts ?? [], query: model.query), filtering: !SearchText.tokens(model.query).isEmpty,
                       actions: model.boostActions)
        default: LibraryHostedPage(section: model.section, open: model.openPanelNow)
        }
    }

    private var spaces: some View {
        LibrarySpacesBoard(columns: model.columns, themes: model.data.themes, spaces: model.data.spaces.map { ($0.id, $0.name) },
                           profiles: model.data.profiles, filter: model.query, clearFilter: { model.query = "" }, actions: model.boardActions,
                           tidyEnabled: model.data.tidyEnabled)
            // The board scrolls edge to edge and insets its own columns by the same gutter.
            .padding(.horizontal, -PanelKitMetric.gutter)
    }

    @ViewBuilder private var media: some View {
        if let media = model.media {
            MediaLibraryView(model: media, query: model.query, openURL: model.openURL).padding(.bottom, 16)
        } else {
            LibraryEmptyState(symbol: "photo.on.rectangle", title: "Media isn’t ready yet", message: "It appears once Flare has finished loading its data folder.")
        }
    }
}

/// A section whose content lives in its own window: Flare's drawing, what the section is for, and one button.
private struct LibraryHostedPage: View {
    let section: LibrarySection
    let open: () -> Void
    var body: some View {
        let hosting = LibraryRoute.hosting(section)
        LibraryEmptyPage(art: Self.art(section), title: LibraryRoute.railTitle(section), message: hosting.message, button: hosting.button, action: open)
    }

    static func art(_ section: LibrarySection) -> LibraryArt {
        switch section {
        case .downloads: return .downloads
        case .boosts: return .boosts
        default: return .archive
        }
    }
}

/// The section's title, its count, the search field every page shares, and the page's own action.
private struct LibraryTopBar: View {
    @ObservedObject var model: LibraryModel
    var body: some View {
        LibraryPageHeader(title: LibraryRoute.railTitle(model.section)) {
            accessory
            if model.embeds(model.section) {
                LibrarySearchField(placeholder: LibrarySearchField.placeholder(for: LibraryRoute.railTitle(model.section)), text: $model.query)
            }
        }
    }

    @ViewBuilder private var accessory: some View {
        switch model.section {
        case .downloads where model.embeds(.downloads):
            DownloadsClearButton(state: model.downloadsPage,
                                 enabled: model.downloadActions.clearFinished != nil && DownloadsPageLogic.hasFinished(model.downloadEntries))
        case .boosts where model.embeds(.boosts):
            LibraryPillButton(title: "Manage Site Styles", symbol: "paintbrush.pointed") { model.openPanelNow() }
        default: EmptyView()
        }
    }
}

private struct LibraryRail: View {
    let section: LibrarySection
    let go: (LibrarySection) -> Void
    let close: () -> Void
    let settings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 12)
            VStack(spacing: 6) {
                ForEach(LibraryRoute.rail, id: \.self) { entry in
                    LibraryRailItem(entry: entry, selected: entry == section) { go(entry) }
                }
            }
            Spacer(minLength: 12)
            HStack {
                IconButton(symbol: "arrow.left", help: "Back to Page", action: close).flareFocusRing(radius: FlareChrome.Radius.control)
                Spacer(minLength: 0)
                IconButton(symbol: "gearshape", help: "Settings", action: settings).flareFocusRing(radius: FlareChrome.Radius.control)
            }
            .padding(.horizontal, 12).padding(.bottom, 12)
        }
        .frame(width: 112).frame(maxHeight: .infinity)
        .background(Color.primary.opacity(0.06))
        .overlay(alignment: .trailing) { Rectangle().fill(Color.primary.opacity(0.08)).frame(width: 1) }
        .accessibilityElement(children: .contain).accessibilityLabel("Library sections")
    }
}

private struct LibraryRailItem: View {
    let entry: LibrarySection
    let selected: Bool
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: action) {
            VStack(spacing: 6) {
                Image(systemName: entry.symbol).font(.system(size: 20, weight: selected ? .semibold : .regular))
                Text(LibraryRoute.railTitle(entry)).font(.system(size: 11.5, weight: .semibold)).lineLimit(2).multilineTextAlignment(.center)
                    .minimumScaleFactor(0.85).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Color.primary.opacity(selected ? 0.95 : (hover.on ? 0.8 : 0.6)))
            .padding(.horizontal, 4)
            .frame(width: 94, height: 70)
            .background(RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous).fill(Color.primary.opacity(selected ? 0.14 : (hover.on ? 0.07 : 0))))
            .overlay(RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous).strokeBorder(Color.primary.opacity(selected ? 0.1 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(LibraryPressStyle(shape: RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous)))
        .modifier(PanelFocusRing(radius: PanelKitMetric.cardRadius)).onHover { hover.on = $0 }
        .animation(LibraryMotion.spring(reduced), value: selected)
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .help(LibraryRoute.railTitle(entry))
        .accessibilityLabel(LibraryRoute.railTitle(entry))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
