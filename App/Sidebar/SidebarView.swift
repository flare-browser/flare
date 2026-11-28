import SwiftUI
import AppKit

public typealias FlareSidebarAction = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void

struct ChromiumSidebarSnapshot: Decodable, Equatable {
    struct Page: Decodable, Equatable, Identifiable {
        var id: Int
        var title: String
        var displayHost: String
        var url: String? = nil
        var loading: Bool
        var canSave: Bool
        var record: UUID?
        var workspace: UUID?
        /// Media in the page is playing, or the person muted it: the row offers a mute button (WebKit's tab row).
        var playing: Bool? = nil
        var muted: Bool? = nil
        /// The emoji the person chose for a pinned page or Favorite.
        var customIcon: String? = nil
        /// A saved page with no live Chromium page behind it (unloaded by the idle sweep): its row is dimmed. The WebKit app has no
        /// such style (it frees pages only through Auto-Archive), so this uses reduced opacity.
        var unloaded: Bool? = nil
        /// Chromium's navigation history for the page; nil (an older snapshot) means the buttons stay enabled.
        var canGoBack: Bool? = nil
        var canGoForward: Bool? = nil
        var showsMute: Bool { playing == true || muted == true }
    }
    /// A Chrome extension's toolbar action for the selected page, as Chromium's toolbar model reports it.
    struct Extension: Decodable, Equatable, Identifiable {
        var id: String
        var name: String
        var title: String
        var enabled: Bool
        var pinned: Bool
        var icon: String? = nil
    }
    var pages: [Page]
    var selected: Int
    /// The media row: the page (a Chromium browser identifier) whose media plays or was paused from the row.
    struct Media: Decodable, Equatable {
        var browser: Int
        var title: String
        var playing: Bool
        var muted: Bool
        var hasVideo: Bool
    }
    var media: Media? = nil
    var extensions: [Extension]? = nil
    var isPrivate: Bool
    /// A blank window (File ▸ New Blank Window): like a private one it has no saved layout, only its live pages.
    var isBlank: Bool? = nil
    /// Every page of this saved window is closed: native keeps a placeholder tab behind the empty-state cover (`ChromiumEmptyWindow`).
    var emptyWindow: Bool? = nil
    var workspaceLayout: ChromiumSidebarLayout? = nil
    var problem: String? = nil
    /// The selected page's saved site permissions ("ask", "allow" or "block"), from the layout owner's store; nil for a page
    /// that is not on the web. Read by Page Tools' Settings rows.
    struct SitePermissions: Decodable, Equatable {
        var origin: String? = nil
        var camera: String? = nil
        var microphone: String? = nil
        var notifications: String? = nil
        var geolocation: String? = nil
    }
    var sitePermissions: SitePermissions? = nil
    /// Whether Developer Tools are open for the selected page (Chromium's own answer at the last refresh).
    var developerToolsOpen: Bool? = nil
}

struct ChromiumSidebarAction: Codable {
    enum Operation: String, Codable {
        case select, close, new, toggle, command, unload, importData, exportBookmarks, showArchive, showDownloads, showBoosts, showBoostEditor, installStoreItem, clearSiteData, emulateDevice, showSiteSettings, translatePage, translateSelection
        case mediaToggle, mediaMute, mediaPip, mediaClose
        case selectPage, closePage, pinPage, favoritePage, unpinPage, unfavoritePage, movePage, reorderPage, placePage, splitPage, splitFromSpace, separateSplit
        case selectWorkspace, createWorkspace, renameWorkspace, deleteWorkspace, dismissProblem, toggleFolder, editWorkspaceTheme, setWorkspaceGlyph, setWorkspaceIcon, moveWorkspace
        case tidyTabs, undoTidy, tidyTitles, undoTidyTitles, createFolder, renameFolder, deleteFolder, setPageIcon, renamePage, moveToSavedWindow, openInNewWindow
        case resetPinnedTab, resetSpacePinned
        case assignProfile, createProfile, renameProfile, deleteProfile
        case navigate, copyPageLink, pasteAndGo, toggleToolbar, toggleSplitExpansion, dropPages, pinPages, favoritePages, movePages, splitPages, newDocument, instantLink, setSidebarWidth
        case newBoost, newSplit, clearToday, showLibrary, showSettings, beginNewSpace
    }
    enum Command: String, Codable {
        case find = "IDC_FIND", downloads = "IDC_SHOW_DOWNLOADS", history = "IDC_SHOW_HISTORY"
        case extensions = "IDC_MANAGE_EXTENSIONS", webStore = "IDC_EXTENSIONS_SUBMENU_VISIT_CHROME_WEB_STORE", developer = "IDC_DEV_TOOLS"
        case reopenClosed = "IDC_RESTORE_TAB"
        case printPage = "IDC_PRINT", privateWindow = "IDC_NEW_INCOGNITO_WINDOW"
        case back = "IDC_BACK", forward = "IDC_FORWARD", reload = "IDC_RELOAD", stop = "IDC_STOP"
    }
    var operation: Operation
    var id: Int? = nil
    var command: Command? = nil
    var record: UUID? = nil
    var workspace: UUID? = nil
    var name: String? = nil
    var folder: UUID? = nil
    var glyph:WorkspaceGlyph? = nil
    var anchor: UUID? = nil
    /// For assignProfile: the profile, or nil for Default.
    var profile: UUID? = nil
    /// For dropPages: the dragged rows in sidebar order, and whether the copy modifier was held. `anchor` is the row
    /// dropped on and `name` where on it: before, after or into.
    var records: [UUID]? = nil
    var copy: Bool? = nil
    /// For setSidebarWidth: where a drag of the sidebar's edge ended, in points.
    var width: Double? = nil
    /// For createWorkspace: one emoji, the starting theme, and Default chosen explicitly (`profile` absent).
    var icon: String? = nil
    var theme: WorkspaceTheme? = nil
    var defaultProfile: Bool? = nil
}

@MainActor
final class ChromiumSidebarModel: ObservableObject {
    @Published var snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false) {
        didSet {
            liveIndex = Self.index(snapshot)
            if let workspace = snapshot.workspaceLayout?.workspace { multi.prune(to: workspace.entryIDs) } else { multi.clear() }
            // Another page is showing: the last search's outcome means nothing for it (WebKit's `FindModel.tabChanged`).
            if oldValue.selected != snapshot.selected { find.tabChanged() }
            if oldValue.workspaceLayout?.effectiveTheme != snapshot.workspaceLayout?.effectiveTheme { themeRevision &+= 1 }
            // A private, blank or layout-less window cannot create a Space: the panel closes with the layout.
            if newSpace != nil && !canCreateSpace { cancelNewSpace() }
            // Another Space is showing, or a split began or ended (also from a shortcut the engine handles, which never passes
            // through `send`): the command bar and the Create a Space panel close, so neither floats over the new panes.
            if let before = oldValue.workspaceLayout, let after = snapshot.workspaceLayout,
               before.workspace.id != after.workspace.id || before.splitGroups != after.splitGroups { dismissTransients() }
        }
    }
    /// Flare's find bar (Flare's own window): the shared model over this window's Chromium page.
    let find = FindModel()
    let findPage = ChromiumFindPage()
    /// The bar's frame in the host view (top-left origin), so a click on it is not handed to the page underneath.
    var findFrame = CGRect.zero
    /// The toast bubbles over the page, so the host lets their clicks through to the SwiftUI view.
    var toastFrames: [CGRect] = []
    /// Rows chosen with ⌘-click and ⇧-click. View state only, as in the WebKit app.
    @Published var multi = SidebarMultiSelection()
    // The native context is a box with a weak window-controller reference.
    // Keep the box alive while SwiftUI can deliver an action, never the window.
    let feedback = FeedbackModel()
    /// The drag of a page between Spaces, while one is in progress (SpaceDrag.swift).
    let spaceDrag = ChromiumSpaceDragSession()
    @Published var workspaceName = ""
    @Published var editingWorkspace: UUID?
    /// Set while the name editor renames a pinned folder instead of a Space.
    @Published var editingFolder: UUID?
    /// Set while the editor chooses the emoji icon of a pinned page or Favorite.
    @Published var editingIcon: UUID?
    /// Set while the name editor renames a pinned page or Favorite (empty goes back to the page's own title).
    @Published var editingPage: UUID?
    /// The open tab whose row is a text field (Rename in its menu), and what has been typed so far (SidebarActions.swift).
    @Published var renamingTab: UUID?
    @Published var tabNameDraft = ""
    /// Set while the name editor renames a profile.
    @Published var editingProfile: UUID?
    @Published var nameEditorOpen = false
    /// The Create a Space panel's draft while the panel replaces the sidebar's tabs; nil when closed.
    @Published var newSpace: ChromiumNewSpaceDraft?
    /// The theme the panel's draft would give the new Space; the window draws it while the panel is open.
    @Published var newSpacePreview: WorkspaceTheme?
    /// Bumped whenever the drawn theme changes, so the window background cross-fades between themes.
    @Published private(set) var themeRevision = 0
    /// The name editor or the Create a Space panel is open: swipes and the hover reveal leave the sidebar alone.
    var editorOpen: Bool { nameEditorOpen || newSpace != nil || renamingTab != nil }
    /// The theme the window and sidebar draw: the panel's draft while it is open (Flare's dark draft surface until a theme is
    /// chosen), else the Space's.
    var chromeTheme: WorkspaceTheme? {
        if newSpace != nil { return newSpacePreview ?? ChromiumNewSpaceTheme.draftSurface }
        return ChromiumThemePreviewRule.drawn(saved: snapshot.workspaceLayout?.effectiveTheme, shown: snapshot.workspaceLayout?.workspace.id, preview: themePreview)
    }
    /// The theme the Space's theme panel is editing, drawn in this window only and never saved (`ChromiumThemePreviewRule`).
    @Published private(set) var themePreview: ChromiumThemePreview?
    func applyThemePreview(_ change: ChromiumThemePreviewChange, workspace: UUID) {
        let next = ChromiumThemePreviewRule.apply(change, workspace: workspace, to: themePreview, fallback: snapshot.workspaceLayout?.effectiveTheme)
        if next != themePreview { themePreview = next }
    }
    /// The Create a Space panel covers the page card with the draft's surface (Flare's own window, sidebar shown).
    var coversPage: Bool {
        ChromiumWindowMetrics.coversPage(creating:newSpace != nil || snapshot.emptyWindow == true,sidebar:windowFrame,immersive:immersive)
            || ChromiumWindowMetrics.coversEmptyWindow(snapshot.emptyWindow == true && newSpace == nil,sidebar:windowFrame)
    }
    /// Flare's own window (--flare-tabbed-views): this view covers the window and draws Flare's frame around the page.
    /// The value is the sidebar width (0 when hidden); nil in an attached side panel.
    /// Not published itself: a slide changes it on every frame, and only the window chrome and the toast layer draw the exact
    /// width (they observe `frameState`). Everything else reads only whether it is nil or zero, and the model announces
    /// those changes.
    var windowFrame: Double? = nil {
        willSet { if ChromiumWindowFrame.kind(newValue) != ChromiumWindowFrame.kind(windowFrame) { objectWillChange.send() } }
        didSet {
            if frameState.width != windowFrame { frameState.width = windowFrame }
            if windowFrame != 0 { endPeek() }
        }
    }
    let frameState = ChromiumWindowFrame()
    /// The window is in macOS full screen (Flare's own window only), and the pointer is near its top-left corner.
    @Published var fullScreen = false
    @Published var nearCorner = false
    /// The collapsed sidebar is revealed over the page because the pointer is at the left edge.
    @Published var peek = false
    /// Where the peek card starts below the window's top: under the strip while one shows (ChromiumTopStripRule.peekCardTop).
    @Published var peekTop: CGFloat = ChromiumWindowMetrics.peekPadding
    /// Whether the selected page gets the Developer Mode bar (not counting a per-host dismissal, which only leaves a little more room).
    var showsDeveloperBar: Bool {
        let url = snapshot.pages.first { $0.id == snapshot.selected }?.url
        return DeveloperModeBarRule.host(url: url, enabled: snapshot.workspaceLayout?.developerModeBar != false, dismissed: []) != nil
    }
    /// Where the card starts for a window in `fullScreen` with the strip's top `band`: below the strip and the Developer Mode bar.
    func peekTop(fullScreen: Bool, band: CGFloat) -> CGFloat {
        ChromiumTopStripRule.peekCardTop(sidebarHidden:true,fullScreen:fullScreen,autoHide:snapshot.workspaceLayout?.fullScreenStripAutoHides ?? false,band:band,developerBar:showsDeveloperBar)
    }
    /// The window's own answer for `peekTop` (the host, which knows the window); every reveal asks it, however it was triggered.
    var peekTopSource: (() -> CGFloat)?
    private var peekHide: Task<Void, Never>?
    /// The saved sidebar width, as the revealed sidebar uses.
    var peekWidth: Double { SidebarWidthRule.clamped(snapshot.workspaceLayout?.sidebarWidth ?? AppSettings.defaultSidebarWidth) }
    /// Shows the revealed sidebar at once; hides it shortly after the pointer leaves so a brief exit does not flicker.
    func peekPointer(_ point: CGPoint) {
        let wants = ChromiumWindowMetrics.peekWants(point,shown:peek,width:peekWidth)
        if wants, let top = peekTopSource?(), peekTop != top { peekTop = top }
        if wants { peekHide?.cancel(); peekHide = nil; if !peek && windowFrame == 0 && !editorOpen { peek = true }; return }
        guard peek, peekHide == nil else { return }
        peekHide = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds:250_000_000)
            guard !Task.isCancelled, let self else { return }
            self.peekHide = nil
            if !self.editorOpen { self.peek = false }
        }
    }
    func endPeek() { peekHide?.cancel(); peekHide = nil; if peek { peek = false } }
    /// Full screen with the sidebar hidden: the page meets the screen edges, with only a small button to bring the sidebar back.
    var immersive: Bool { ChromiumWindowMetrics.isImmersive(fullScreen:fullScreen,sidebar:windowFrame) }
    /// The strip's chrome around the page while the sidebar is hidden (nil while it shows); the same rule the views host lays out by.
    var hiddenChrome: ChromiumWindowMetrics.HiddenChrome? {
        ChromiumTopStripRule.pageInsets(fullScreen:fullScreen,sidebar:windowFrame,autoHide:snapshot.workspaceLayout?.fullScreenStripAutoHides ?? false,top:0)
    }
    /// The page in this view's top-left coordinates.
    func pageRect(size: CGSize) -> CGRect {
        ChromiumWindowMetrics.page(size:size,sidebar:CGFloat(windowFrame ?? 0),bar:snapshot.workspaceLayout?.toolbarVisible ?? true,immersive:immersive,hidden:hiddenChrome)
    }
    /// Where a drag of the sidebar's edge is, before it ends; the sidebar resizes or collapses on release, as the WebKit app's does.
    /// Not published: every pointer move changes it, and nothing draws it (the width applies on release). Only the two facts
    /// the views show are published, and they change at most a few times per drag, so the sidebar is not re-rendered on
    /// every move.
    var widthDraft: Double? = nil {
        didSet {
            let resizing = widthDraft != nil, collapse = widthDraft.map(SidebarWidthRule.collapses) ?? false
            if resizing != widthResizing { widthResizing = resizing }
            if collapse != wantsCollapse { wantsCollapse = collapse }
        }
    }
    private var widthStart: Double? = nil
    @Published private(set) var widthResizing = false
    @Published private(set) var wantsCollapse = false
    func dragWidth(_ delta: Double) {
        guard delta.isFinite else { return }
        if widthStart == nil { widthStart = snapshot.workspaceLayout?.sidebarWidth ?? AppSettings.defaultSidebarWidth }
        widthDraft = (widthStart ?? AppSettings.defaultSidebarWidth) + delta
    }
    func endWidthDrag() {
        if let raw = widthDraft { send(.setSidebarWidth,width:raw) }
        widthDraft = nil; widthStart = nil
    }
    /// Flare's command bar (Flare's own window): its query, the results the layout ranked for it, and the highlighted row.
    @Published var paletteOpen = false { didSet { if !paletteOpen { suggestions.cancel() } } }
    /// Search suggestions for the typed text: the layout says whether and where to ask; this fetches off the main thread.
    let suggestions = ChromiumSuggestionLoader()
    /// The command bar's per-keystroke state (query, results, highlighted row) lives in its own object, observed only by the
    /// command bar: as published properties of this model each keystroke re-rendered every sidebar row behind the bar.
    let paletteState = ChromiumPaletteState()
    var paletteQuery: String { get { paletteState.query } set { paletteState.query = newValue } }
    var palette: [ChromiumPaletteItem] { get { paletteState.items } set { paletteState.items = newValue } }
    var paletteSelection: Int { get { paletteState.selection } set { paletteState.selection = newValue } }
    var paletteFocus: Int { get { paletteState.focus } set { paletteState.focus = newValue } }
    /// The sidebar search field's text: filters the rows already in the sidebar (never opens the command bar).
    @Published var sidebarFilter = ""
    @Published var sidebarFilterFocus = 0
    /// The command bar's results belong to this typed text; results for any other text are stale and never shown.
    var paletteResultsQuery: String? { get { paletteState.resultsQuery } set { paletteState.resultsQuery = newValue } }
    /// Opened with ⌘T: an address or search opens in a new tab, as in Flare.app.
    @Published var paletteNewTab = false
    let gesture = WorkspaceSwipeModel()
    /// Bumped when a site icon arrives, so rows that read `favicon(_:)` redraw.
    @Published var faviconRevision = 0
    private var lastFaviconBump = Date.distantPast
    private var faviconBumpScheduled = false
    /// At most one `faviconRevision` change per 100 ms: the first is immediate, the rest collapse into one trailing bump.
    func bumpFaviconRevision() {
        let wait = 0.1 - Date().timeIntervalSince(lastFaviconBump)
        if wait <= 0 { lastFaviconBump = Date(); faviconRevision += 1; return }
        guard !faviconBumpScheduled else { return }
        faviconBumpScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.faviconBumpScheduled = false
                self.lastFaviconBump = Date()
                self.faviconRevision += 1
            }
        }
    }
    private nonisolated(unsafe) var faviconObserver: NSObjectProtocol?
    private nonisolated(unsafe) var deactivateObserver: NSObjectProtocol?
    deinit {
        if let faviconObserver { NotificationCenter.default.removeObserver(faviconObserver) }
        if let deactivateObserver { NotificationCenter.default.removeObserver(deactivateObserver) }
    }
    /// The site's icon for a page address, loaded after a real visit (or kept from the last one); nil shows the monogram.
    func favicon(_ address: String?) -> NSImage? {
        _ = faviconRevision
        return ChromiumFavicons.shared.image(for: address, isPrivate: snapshot.isPrivate)
    }
    /// The site icon a command-bar result shows, for results that open a page (tabs, history, addresses, archived); nil keeps the symbol.
    func paletteIcon(_ item: ChromiumPaletteItem) -> NSImage? {
        guard let kind = PaletteKind(rawValue: item.kind) else { return nil }
        switch (kind, item.step.operation) {
        case (.address, "navigate"), (.history, "navigate"), (.archived, "navigate"), (.suggestion, "navigate"): return favicon(item.step.name)
        case (.tab, "openPage"), (.favorite, "openPage"), (.pinned, "openPage"):
            guard let record = item.step.record else { return nil }
            let saved = snapshot.workspaceLayout.flatMap { layout in
                layout.workspace.tabs.first { $0.id == record }?.url ?? layout.workspace.favorites.first { $0.id == record }?.url
            }
            return favicon(livePage(record)?.url ?? saved)
        default: return nil
        }
    }
    var pageWidth = 216.0
    let context: AnyObject
    let action: FlareSidebarAction
    init(context: AnyObject, action: @escaping FlareSidebarAction) {
        self.context = context; self.action = action
        deactivateObserver = NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDeactivated() }
        }
        faviconObserver = NotificationCenter.default.addObserver(forName: ChromiumFavicons.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.bumpFaviconRevision() }
        }
        // The Chromium window stacks up to three toasts; the WebKit app keeps one at a time.
        feedback.stackLimit = 3
        // Flare's sound effects setting, as in the WebKit app: feedback toasts play a cue when it is on.
        feedback.onShow = { [weak self] kind in
            let on = self?.snapshot.workspaceLayout?.soundEffects == true
            // Runtime checks (--flare-test-controls) read the cue from the log instead of listening.
            if CommandLine.arguments.contains("--flare-test-controls") { FileHandle.standardError.write(Data("Flare: feedback \(kind == .success ? "success" : "failure"), sound effects \(on ? "on" : "off")\n".utf8)) }
            if on {
                if CommandLine.arguments.contains("--flare-test-controls") { FileHandle.standardError.write(Data("Flare: sound cue \(kind == .success ? "success" : "failure")\n".utf8)) }
                SoundEffects.play(kind == .success ? .success : .failure)
            }
        }
        find.host = findPage
        findPage.hasPage = { [weak self] in
            guard let self, self.windowFrame != nil else { return false }
            return self.snapshot.pages.contains { $0.id == self.snapshot.selected }
        }
        findPage.askPageEnabled = { [weak self] in self?.snapshot.workspaceLayout?.askPage == true }
        findPage.late = { [weak self] in self?.find.adopt($0) }
        findPage.send = { [weak self] request in
            struct Request: Encodable { let operation = "find"; let kind: String; var name: String? = nil; var backwards: Bool? = nil; var restart: Bool? = nil }
            switch request {
            case .find(let text, let backwards, let restart): self?.sendRaw(Request(kind:"find",name:text,backwards:backwards,restart:restart))
            case .stop: self?.sendRaw(Request(kind:"stop"))
            case .selection: self?.sendRaw(Request(kind:"selection"))
            case .focusPage: self?.sendRaw(Request(kind:"focusPage"))
            case .askPage(let draft): self?.sendRaw(Request(kind:"askPage",name:draft))
            }
        }
        gesture.context = { [weak self] in
            guard let self, !self.snapshot.isPrivate, !self.editorOpen,
                  let layout = self.snapshot.workspaceLayout, let index = layout.spaces.firstIndex(where:{$0.id == layout.workspace.id}), self.pageWidth > 0 else { return nil }
            return WorkspaceSwipeContext(space:layout.workspace.id,index:index,count:layout.spaces.count,width:self.pageWidth)
        }
        gesture.commit = { [weak self] index,current in
            guard let self, let layout = self.snapshot.workspaceLayout, layout.workspace.id == current.space,
                  layout.spaces.indices.contains(index) else { return }
            self.send(.selectWorkspace,workspace:layout.spaces[index].id)
        }
    }
    func send(_ operation: ChromiumSidebarAction.Operation, id: Int? = nil, command: ChromiumSidebarAction.Command? = nil, record: UUID? = nil, workspace: UUID? = nil, name: String? = nil, folder: UUID? = nil, glyph:WorkspaceGlyph? = nil, anchor: UUID? = nil, profile: UUID? = nil, records: [UUID]? = nil, copy: Bool? = nil, width: Double? = nil) {
        send(ChromiumSidebarAction(operation:operation,id:id,command:command,record:record,workspace:workspace,name:name,folder:folder,glyph:glyph,anchor:anchor,profile:profile,records:records,copy:copy,width:width))
    }
    func send(_ request: ChromiumSidebarAction) {
        // Every New Tab entry (sidebar row, Create menu, area menu) opens the command bar over the current page instead.
        if request.operation == .new && requestNewTab() { return }
        // Switching Space, splitting and creating a Space leave nothing open over the new state.
        switch request.operation {
        case .selectWorkspace, .newSplit, .createWorkspace: dismissTransients()
        default: break
        }
        guard let bytes = try? JSONEncoder().encode(request), let text = String(data:bytes,encoding:.utf8) else { return }
        text.withCString { action($0,Unmanaged.passUnretained(context).toOpaque()) }
    }
    private func sendRaw<Request: Encodable>(_ request: Request) {
        guard let bytes = try? JSONEncoder().encode(request), let text = String(data:bytes,encoding:.utf8) else { return }
        text.withCString { action($0,Unmanaged.passUnretained(context).toOpaque()) }
    }
    /// Frames of page bar controls that popups anchor to, by extension id. Read only on a press, so not published.
    var anchors: [String: CGRect] = [:]
    static let extensionMenuAnchor = ""
    /// Runs an extension's action as its button does: the popup is anchored to the button, or to the menu's
    /// button for one in the menu. False when neither is in the page bar.
    @discardableResult
    func pressExtension(_ id: String) -> Bool {
        guard let frame = anchors[id] ?? anchors[Self.extensionMenuAnchor] else { return false }
        struct Request: Encodable { let operation = "runExtension"; let name: String; let x, y, width, height: Double }
        sendRaw(Request(name:id,x:frame.minX,y:frame.minY,width:frame.width,height:frame.height))
        return true
    }
    /// Whether a dragged id is a pinned folder rather than a page.
    func isFolder(_ id: UUID) -> Bool {
        if case .folder? = snapshot.workspaceLayout?.workspace.pinTree.node(id) { return true }
        return false
    }
    /// What a drag of `id` carries: every chosen row when it is one of several, otherwise just itself.
    func dragGroup(for id: UUID) -> [UUID] {
        multi.dragGroup(for: id, order: snapshot.workspaceLayout?.workspace.selectableIDs ?? [id])
    }
    /// A click on a tab or pinned row. Returns true when it changed the multiple selection instead of selecting a page.
    func clickRow(_ record: UUID) -> Bool {
        guard let workspace = snapshot.workspaceLayout?.workspace else { return false }
        let flags = NSEvent.modifierFlags
        return multi.click(record, order: workspace.entryIDs, selected: workspace.selectedID, command: flags.contains(.command), shift: flags.contains(.shift))
    }
    /// Closes every chosen tab (ordinary tabs go to the Archive; pinned tabs unload).
    func closeChosen() {
        let ids = multi.chosen
        multi.clear()
        close(ids)
    }
    /// Closes one row from its close button or Close Page, with the same toast (and Undo) as closing several.
    func close(record: UUID) { close([record]) }
    /// Closes several rows at once (a split pill's Close Split), with one toast.
    func closeRecords(_ ids: [UUID]) { close(ids) }
    private func close(_ ids: [UUID]) {
        // One ordinary tab goes to the Archive, where Reopen Closed Tab restores it; pinned tabs only unload, so no Undo.
        let undoable = ids.count == 1 && ids.allSatisfy { id in snapshot.workspaceLayout?.workspace.tabs.contains { $0.id == id } == true }
        for id in ids { send(.closePage, record: id) }
        if !ids.isEmpty {
            feedback.show(ids.count == 1 ? "Closed 1 tab" : "Closed \(ids.count) tabs",
                          action: undoable ? FeedbackModel.Toast.Action(title: "Undo") { [weak self] in self?.send(.command, command: .reopenClosed) } : nil)
        }
    }
    /// Pins, favorites or moves every chosen tab in one change; the selection ends when it is done.
    func actOnChosen(_ operation: ChromiumSidebarAction.Operation, workspace: UUID? = nil) {
        let ids = multi.chosen
        multi.clear()
        if !ids.isEmpty { send(operation, workspace: workspace, records: ids) }
    }
    /// Drops `id`, or the rows it stands for, on a row. A copy duplicates only the page dragged.
    func drop(_ id: UUID, on target: UUID, intent: DropIntent, copy: Bool) {
        let name: String
        switch intent { case .before: name = "before"; case .after: name = "after"; case .into: name = "into" }
        send(.dropPages, name: name, anchor: target, records: copy ? [id] : dragGroup(for: id), copy: copy)
    }
    /// The one New Tab entry point (⌘T, File ▸ New Tab, the sidebar row, the Create menu): the command bar opens
    /// over the current page and no tab exists until an address is committed (`openInNewTab`) or an open tab is chosen.
    /// False, creating nothing, when the window has no page to stay over, is private, or has no sidebar view; the caller
    /// then makes the blank start-page tab.
    @discardableResult
    func requestNewTab() -> Bool {
        guard windowFrame != nil, !snapshot.isPrivate, !snapshot.pages.isEmpty || snapshot.emptyWindow == true else { return false }
        dismissTransients()
        openPalette("", newTab: true)
        return true
    }
    /// The sidebar's New Tab row shows selected while the bar is open in new-tab mode.
    var newTabRowSelected: Bool { paletteOpen && paletteNewTab }
    func openPalette(_ text: String, newTab: Bool = false) {
        gesture.cancel()
        paletteNewTab = newTab
        paletteQuery = text
        paletteSelection = 0
        paletteOpen = true
        paletteFocus += 1
        suggestions.cancel()
        sendRaw(["operation":"paletteQuery","name":text])
    }
    func setPaletteQuery(_ text: String) {
        paletteQuery = text
        paletteSelection = 0
        suggestions.cancel()
        sendRaw(["operation":"paletteQuery","name":text])
    }
    /// The layout allowed a suggestion request for `query`: fetch it unless the text or the window has moved on.
    func suggestionSource(query: String, url: URL) {
        guard paletteOpen, !snapshot.isPrivate, paletteQuery == query else { return }
        suggestions.begin(query: query, url: url, isCurrent: { [weak self] in
            guard let self else { return false }
            return self.paletteOpen && !self.snapshot.isPrivate && self.paletteQuery == query
        }, deliver: { [weak self] list in
            struct Query: Encodable { let operation = "paletteQuery"; let name: String; let suggestions: [String] }
            self?.sendRaw(Query(name: query, suggestions: list))
        })
    }
    /// Tab in the command bar stays in the bar: it completes a typed site-search keyword, otherwise it walks the results
    /// (Shift-Tab backwards), wrapping at the ends. It never moves focus to the page behind the bar.
    func tabPalette(backwards: Bool) -> Bool {
        let first = palette.first.map { (kind: $0.kind, id: $0.id) }
        switch ChromiumKeyLoop.paletteTab(query: paletteQuery, first: first, selection: paletteSelection, count: palette.count, backwards: backwards) {
        case .completeKeyword(let text): setPaletteQuery(text)
        case .select(let index): paletteSelection = index
        case .none: break
        }
        return true
    }
    func movePalette(by step: Int) {
        guard !palette.isEmpty else { return }
        paletteSelection = min(max(0,paletteSelection+step),palette.count-1)
    }
    /// What choosing the item does here: in new-tab mode an address or search opens in a new tab.
    func step(for item: ChromiumPaletteItem) -> ChromiumPaletteItem.Step {
        var step = item.step
        if paletteNewTab && step.operation == "navigate" { step.operation = "openInNewTab" }
        return step
    }
    func intent(for item: ChromiumPaletteItem) -> String {
        paletteNewTab && item.step.operation == "navigate" ? "Open in new tab" : item.intent
    }
    func choose(_ item: ChromiumPaletteItem) {
        // The "New Tab" command is this bar already in new-tab mode; from a navigate bar it switches the bar to that mode.
        if item.step.operation == "new" {
            if !paletteNewTab && !requestNewTab() { paletteOpen = false; sendRaw(item.step) }
            return
        }
        paletteOpen = false
        sendRaw(step(for: item))
    }
    /// Shift-Return with Instant Links on opens the top result for the typed searches, or makes a folder of them; for an
    /// address, or with the setting off, it is an ordinary Return.
    private var instantLinksApply: Bool {
        snapshot.workspaceLayout?.instantLinks == true && !snapshot.isPrivate
            && AddressResolver.address(paletteQuery.trimmingCharacters(in: .whitespacesAndNewlines)) == nil
    }
    var offersInstantLinks: Bool { instantLinksApply && (ResultFolderRequest.subject(in: paletteQuery) != nil || (try? InstantLink.batch(paletteQuery).get()) != nil) }
    var instantLinksFooter: String? {
        guard offersInstantLinks else { return nil }
        if ResultFolderRequest.subject(in: paletteQuery) != nil { return "⇧↵  Create result folder" }
        return InstantLink.queries(in: paletteQuery).count > 1 ? "⇧↵  Create result folder" : "⇧↵  Top result"
    }
    func submitPalette(shift: Bool = false) {
        if shift, instantLinksApply, !paletteQuery.isEmpty {
            struct Request: Encodable { let operation = "instantLink"; let name: String; let newTab: Bool }
            paletteOpen = false
            sendRaw(Request(name: paletteQuery, newTab: paletteNewTab))
            return
        }
        if palette.indices.contains(paletteSelection) { choose(palette[paletteSelection]) }
        else if !paletteQuery.isEmpty {
            paletteOpen = false
            sendRaw(ChromiumPaletteItem.Step(operation: paletteNewTab ? "openInNewTab" : "navigate", name: paletteQuery))
        }
    }
    /// A page listed by a Space's hover preview: its Space is shown first, then the page (the command bar's `openPage`).
    func openSpacePage(_ record: UUID) {
        struct Request: Encodable { let operation = "openPage"; let record: String }
        sendRaw(Request(record: record.uuidString))
    }
    /// The web address a sidebar row stands for: the live page's, else the one the layout keeps (`ChromiumRowAddress`).
    func address(of record: UUID) -> String? {
        ChromiumRowAddress.address(live: livePage(record)?.url, workspace: snapshot.workspaceLayout?.workspace, record: record)
    }
    /// Copy URL from a row's menu: the row's own address, not the selected page's.
    func copyAddress(of record: UUID) {
        guard let address = address(of: record) else { NSSound.beep(); return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(address, forType: .string)
        feedback.show("Copied link")
    }
    /// Duplicate from a row's menu: the row's address in a new tab of this Space.
    func duplicate(_ record: UUID) {
        guard let address = address(of: record) else { NSSound.beep(); return }
        struct Request: Encodable { let operation = "openInNewTab"; let name: String }
        sendRaw(Request(name: address))
    }
    /// Whether a row can move to a new window (`WindowsPlan`); the native side opens its address there and closes the tab.
    func canOpenInNewWindow(_ record: UUID) -> Bool {
        WindowsPlan.canMoveToNewWindow(isPrivate: snapshot.isPrivate, address: address(of: record),
                                       pageCount: snapshot.workspaceLayout?.workspace.selectableIDs.count ?? 0)
    }
    func openInNewWindow(_ record: UUID) {
        guard canOpenInNewWindow(record) else { NSSound.beep(); return }
        send(.openInNewWindow, record: record)
    }
    /// Record → its live page (the selected one when several show it), rebuilt once per snapshot: rows look it up several
    /// times per render, and scanning every page each time made the sidebar O(rows × pages).
    private var liveIndex: [UUID: ChromiumSidebarSnapshot.Page] = [:]
    private static func index(_ snapshot: ChromiumSidebarSnapshot) -> [UUID: ChromiumSidebarSnapshot.Page] {
        var out: [UUID: ChromiumSidebarSnapshot.Page] = [:]
        for page in snapshot.pages { guard let record = page.record else { continue }
            if out[record] == nil || page.id == snapshot.selected { out[record] = page } }
        return out
    }
    func livePage(_ record: UUID) -> ChromiumSidebarSnapshot.Page? { liveIndex[record] }
    /// Whether a pinned page is loaded at an address other than the one it keeps (same comparison as the WebKit app).
    func hasLeftSavedPage(_ record: UUID, saved: String) -> Bool {
        guard let live = livePage(record)?.url, let current = SessionSanitizer.persistableURL(URL(string:live)) else { return false }
        return current != saved
    }
    func editName(_ workspace: ChromiumSidebarLayout.Space? = nil) {
        gesture.cancel()
        editingIcon = nil
        editingPage = nil
        workspaceName = workspace?.name ?? ""
        editingWorkspace = workspace?.id
        editingFolder = nil
        editingProfile = nil
        nameEditorOpen = true
    }
    func editFolder(_ folder: PinFolder) {
        gesture.cancel()
        editingIcon = nil
        editingPage = nil
        workspaceName = folder.name
        editingWorkspace = nil
        editingFolder = folder.id
        editingProfile = nil
        nameEditorOpen = true
    }
    func editIcon(_ page: SavedPage) {
        gesture.cancel()
        workspaceName = page.customIcon ?? ""
        editingWorkspace = nil
        editingFolder = nil
        editingProfile = nil
        editingPage = nil
        editingIcon = page.id
        nameEditorOpen = true
    }
    func editPage(_ page: SavedPage) {
        gesture.cancel()
        workspaceName = page.customTitle ?? ""
        editingWorkspace = nil
        editingFolder = nil
        editingProfile = nil
        editingIcon = nil
        editingPage = page.id
        nameEditorOpen = true
    }
    /// What the icon editor would save is acceptable: one emoji, or nothing to return to the site's icon.
    var iconDraftIsValid: Bool {
        workspaceName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || SessionSanitizer.cleanIcon(workspaceName) != nil
    }
    func editProfile(_ profile: ChromiumProfiles.Profile) {
        gesture.cancel()
        editingIcon = nil
        editingPage = nil
        workspaceName = profile.name
        editingWorkspace = nil
        editingFolder = nil
        editingProfile = profile.id
        nameEditorOpen = true
        fputs("Flare: name editor opened for a profile\n", stderr)
    }
    func saveName() {
        fputs("Flare: name editor saved\n", stderr)
        if let editingPage { send(.renamePage,record:editingPage,name:workspaceName.trimmingCharacters(in:.whitespacesAndNewlines)); self.editingPage = nil }
        else if let editingIcon { send(.setPageIcon,record:editingIcon,name:workspaceName.trimmingCharacters(in:.whitespacesAndNewlines)); self.editingIcon = nil }
        else if let editingProfile { send(.renameProfile,name:workspaceName,profile:editingProfile) }
        else if let editingFolder { send(.renameFolder,name:workspaceName,folder:editingFolder) }
        else if let editingWorkspace { send(.renameWorkspace,workspace:editingWorkspace,name:workspaceName) }
        else { send(.createWorkspace,name:workspaceName) }
        nameEditorOpen = false
    }
    /// Closes the name editor without saving (Cancel, and Escape in the field). Every `edit...` entry point resets the rest of the
    /// editing state, so closing is all it takes.
    func cancelNameEdit() { nameEditorOpen = false }

    // MARK: Create a Space and the "+" menu

    /// A saved window with a layout can create Spaces; private and blank windows cannot.
    var canCreateSpace: Bool { !snapshot.isPrivate && snapshot.isBlank != true && snapshot.workspaceLayout != nil }
    /// Opens the Create a Space panel in place of the tabs (New Space in the "+" menu, `FlareSidebarBeginNewSpace`).
    @discardableResult
    func beginNewSpace() -> Bool {
        guard canCreateSpace else { return false }
        gesture.cancel()
        nameEditorOpen = false
        if newSpace != nil { return true }
        let draft = ChromiumNewSpaceDraft()
        draft.preview = { [weak self] theme in self?.setNewSpacePreview(theme) }
        retheme { newSpacePreview = nil; newSpace = draft }
        sendNewSpaceChanged(open:true)
        fputs("Flare: create space panel opened\n", stderr)
        return true
    }
    /// Tells native that the panel opened or closed, so the hidden page gives up keyboard focus and takes it back
    /// (`newSpaceChanged` in SidebarBridge.h). The cover itself is drawn by this view.
    private func sendNewSpaceChanged(open: Bool) {
        struct Request: Encodable { let operation = "newSpaceChanged"; let open: Bool }
        sendRaw(Request(open:open))
    }
    /// Applies a change that may alter `chromeTheme`; a different theme cross-fades the window.
    private func retheme(_ change: () -> Void) {
        let before = chromeTheme
        change()
        if chromeTheme != before { themeRevision &+= 1 }
    }
    /// Closes the command bar and the Create a Space panel (a Space switch, a split, a created Space).
    func dismissTransients() {
        if paletteOpen { paletteOpen = false }
        cancelNewSpace()
    }
    /// Flare goes to the background: the command bar closes; the Create a Space panel closes only while it holds nothing the
    /// person typed or chose, so a half-made Space survives a trip to another app.
    func appDeactivated() {
        if paletteOpen { paletteOpen = false }
        if newSpace?.fields.isPristine == true { cancelNewSpace() }
    }
    func cancelNewSpace() {
        guard newSpace != nil else { return }
        retheme { newSpace = nil; newSpacePreview = nil }
        sendNewSpaceChanged(open:false)
    }
    /// Sends the draft as one `createWorkspace` and closes the panel; an empty name keeps it open.
    func createNewSpace() {
        guard let draft = newSpace, let request = draft.fields.request(profiles: snapshot.workspaceLayout?.profiles ?? []) else { NSSound.beep(); return }
        send(request)
        fputs("Flare: create space sent\n", stderr)
        cancelNewSpace()
    }
    private func setNewSpacePreview(_ theme: WorkspaceTheme?) {
        retheme { newSpacePreview = theme }
    }
    /// Bumped by Tabs ▸ Reveal Tab in Sidebar: the Space's list scrolls the selected page into view.
    @Published private(set) var revealRequest = 0
    /// A sidebar menu command (`FlareSidebarMenuCommand`); false when this window cannot run it.
    func menuCommand(_ name: String) -> Bool {
        guard canCreateSpace, let layout = snapshot.workspaceLayout else { return false }
        switch name {
        case "renameSpace":
            guard let space = layout.spaces.first(where:{$0.id == layout.workspace.id}) else { return false }
            cancelNewSpace()
            editName(space)
            return true
        case "deleteSpace":
            // Spaces ▸ Delete Space…: the same Cancel-default confirmation as the Space's own menu, then `deleteWorkspace`.
            guard let space = layout.spaces.first(where:{$0.id == layout.workspace.id}) else { return false }
            cancelNewSpace()
            requestDeleteSpace(space)
            return true
        case "revealPage":
            guard layout.workspace.selectedID != nil else { return false }
            cancelNewSpace()
            revealRequest &+= 1
            return true
        default: return false
        }
    }
    /// An item of the "+" menu.
    func create(_ item: ChromiumCreateItem) {
        if let operation = item.operation { send(operation) } else { beginNewSpace() }
    }

}

private struct ChromiumSidebar: View {
    @FocusState private var nameFocused: Bool
    @ObservedObject var model: ChromiumSidebarModel
    var framed = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// The default: no page toolbar, so the address field and extension buttons sit at the top of the sidebar.
    private var showsAddress: Bool { framed && model.snapshot.workspaceLayout.map { !$0.toolbarVisible } == true }
    private var creating: Bool { model.newSpace != nil }
    var body: some View {
        VStack(spacing: 8) {
            ChromiumSidebarTopRow(model:model,navigation:showsAddress)
            if let layout = model.snapshot.workspaceLayout, !creating {
                ChromiumSidebarSearchField(model:model)
            }
            if showsAddress && !creating { ChromiumSidebarAddressBar(model:model).transition(.opacity.combined(with:.move(edge:.top))) }
            if let problem = model.snapshot.problem {
                HStack(alignment:.top) {
                    Text(problem).font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Spacer(minLength:0)
                    Button { model.send(.dismissProblem) } label: {
                        Image(systemName:"xmark").font(.system(size:10,weight:.semibold)).foregroundStyle(.secondary)
                            .frame(width:PanelKitMetric.tile,height:PanelKitMetric.tile).contentShape(Rectangle())
                    }.buttonStyle(.plain).flareFocusRing(radius:FlareChrome.Radius.control).help("Dismiss").accessibilityLabel("Dismiss message")
                }.padding(8).background(RoundedRectangle(cornerRadius:8).fill(Color.primary.opacity(0.06)))
            }
            if model.nameEditorOpen { nameEditor }
            content
            if let media = model.snapshot.media, !creating { ChromiumMiniPlayer(model:model,media:media).transition(.opacity.combined(with:.move(edge:.top))) }
            if let layout = model.snapshot.workspaceLayout {
                // While a Space is drafted only the Space marks stay, with the draft's mark chosen.
                ChromiumSpaceBar(model:model,gesture:model.gesture,layout:layout,drafting:creating)
                    .allowsHitTesting(!creating)
            }
            if !framed {
                ChromiumPageToolsMenu(model:model,edge:.bottom) {
                    Label("Page Tools",systemImage:"slider.horizontal.3").font(.system(size:12))
                        .frame(maxWidth:.infinity,alignment:.leading).frame(height:32)
                }.padding(.bottom,10)
            } else {
                Color.clear.frame(height:2)
            }
        }.padding(.horizontal,SidebarMetrics.rowInset)
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        // Opening or closing the Create a Space panel swaps the content at once; only the theme cross-fades .
        .animation(reduced ? nil : ChromiumSidebarMotion.panel,value:showsAddress)
        .animation(FlareMotion.chrome(reduced),value:model.snapshot.media != nil && !creating)
        .modifier(ChromiumSidebarBackground(theme:model.chromeTheme,draws:!framed))
        .opacity(model.wantsCollapse ? 0.5 : 1)
        .overlay(alignment:.trailing) { if model.snapshot.workspaceLayout != nil { ChromiumSidebarResizeHandle(model:model) } }
    }

    @ViewBuilder private var content: some View {
        if let layout = model.snapshot.workspaceLayout, let draft = model.newSpace {
            ChromiumNewSpacePanel(model:model,draft:draft,layout:layout).transition(.identity)
        } else if let layout = model.snapshot.workspaceLayout {
            ChromiumSpacePager(model:model,layout:layout).transition(.identity)
        } else {
            SidebarNewTabButton(selected:model.newTabRowSelected,help:"New Tab (⌘T)") { model.send(.new) }
            ScrollView {
                LazyVStack(spacing:SidebarMetrics.rowSpacing) {
                    ForEach(model.snapshot.pages) { page in
                        ChromiumSidebarRow(page:page,selected:page.id == model.snapshot.selected,model:model)
                    }
                }.padding(.vertical,6)
            }.sidebarScrollEdges().accessibilityLabel("Open tabs")
        }
    }

    private var nameEditor: some View {
        VStack(spacing:8) {
            TextField(model.editingPage != nil ? "Name (empty uses the page title)" : model.editingIcon != nil ? "One emoji (⌃⌘Space)" : (model.editingProfile != nil ? "Profile name" : model.editingFolder == nil ? "Space name" : "Folder name"),text:$model.workspaceName).textFieldStyle(.roundedBorder).focused($nameFocused).onSubmit { model.saveName() }
                .background(FocusNameField { nameFocused = false; nameFocused = true })
            HStack {
                Button("Cancel") { model.cancelNameEdit() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(model.editingPage != nil ? "Rename" : model.editingIcon != nil ? "Set Icon" : model.editingWorkspace == nil && model.editingFolder == nil && model.editingProfile == nil ? "Create" : "Rename") { model.saveName() }
                    .disabled(model.editingPage != nil ? false : model.editingIcon != nil ? !model.iconDraftIsValid : SessionSanitizer.cleanName(model.workspaceName) == nil)
            }.font(.system(size:12))
        }.padding(.vertical,8)
        // Escape in the field leaves the editor, as Cancel does; the draft is dropped with it.
        .onExitCommand { model.cancelNameEdit() }
    }
}

/// Motion for the sidebar: soft springs for panels and sections, quick ones for small controls.
enum ChromiumSidebarMotion {
    static let panel = Animation.spring(response:0.36,dampingFraction:0.86)
    static let list = Animation.spring(response:0.3,dampingFraction:0.88)
    /// The Space switcher's selection capsule: a touch livelier, as it follows a pointer's choice.
    static let capsule = Animation.spring(response:0.32,dampingFraction:0.78)
}

/// The sidebar's first row: the private or blank badge, the page's back, forward and reload when the toolbar is hidden,
/// and Hide Sidebar.
private struct ChromiumSidebarTopRow: View {
    @ObservedObject var model: ChromiumSidebarModel
    let navigation: Bool
    /// A blank window's close, minimise and zoom buttons sit over the top-left of this row ; the blank and private badges start after them.
    private static let trafficLightInset: CGFloat = 74
    private var page: ChromiumSidebarSnapshot.Page? { model.snapshot.pages.first(where:{$0.id == model.snapshot.selected}) }
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// Back, forward and reload act on the page; a Space draft is not one.
    private var navigable: Bool { model.newSpace == nil }
    private var loading: Bool { page?.loading == true }
    var body: some View {
        HStack(spacing:2) {
            if model.snapshot.isPrivate {
                badge("Private",symbol:"eyeglasses").help("Pages in this window use temporary website data. History and tabs are not saved.")
            } else if model.snapshot.isBlank == true {
                badge("Blank Window",symbol:nil).help("This window and its tabs are not saved.")
            }
            Spacer()
            if navigation {
                // `enabled:` dims the button; `.disabled` on the group alone leaves it looking live.
                Group {
                    IconButton(symbol:"chevron.left",help:"Back",enabled:navigable) { model.send(.command,command:.back) }.flareFocusRing(radius:FlareChrome.Radius.control)
                    IconButton(symbol:"chevron.right",help:"Forward",enabled:navigable) { model.send(.command,command:.forward) }.flareFocusRing(radius:FlareChrome.Radius.control)
                    if loading { IconButton(symbol:"xmark",help:"Stop",enabled:navigable) { model.send(.command,command:.stop) }.flareFocusRing(radius:FlareChrome.Radius.control) }
                    else { IconButton(symbol:"arrow.clockwise",help:"Reload",enabled:navigable) { model.send(.command,command:.reload) }.flareFocusRing(radius:FlareChrome.Radius.control) }
                }.disabled(!navigable).transition(.opacity)
                .animation(FlareMotion.hover(reduced),value:loading)
            }
            IconButton(symbol:"sidebar.left",help:"Hide Sidebar") { model.send(.toggle) }.flareFocusRing(radius:FlareChrome.Radius.control)
        }.frame(height:22).padding(.top,8)
        // The row beside the traffic lights is where a title bar would be: its empty part moves the window (double-click zooms).
        .background(ChromiumWindowDragArea())
    }
    private func badge(_ title: String, symbol: String?) -> some View {
        Group {
            if let symbol { Label(title,systemImage:symbol) } else { Text(title) }
        }
        .font(.system(size:11,weight:.semibold))
        .padding(.horizontal,8).frame(height:20)
        .background(Capsule().fill(Color.primary.opacity(0.12)))
        .padding(.leading,Self.trafficLightInset)
    }
}

/// Media playing in a page that is not on screen, as the WebKit app's mini player shows it: the page (click to go there),
/// play or pause, mute (Chromium's own tab mute), Picture in Picture (Chrome's player) for video, and close.
private struct ChromiumMiniPlayer: View {
    @ObservedObject var model: ChromiumSidebarModel
    let media: ChromiumSidebarSnapshot.Media

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button { model.send(.select,id:media.browser) } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(media.title).font(.system(size: 12, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                        Text(media.playing ? "Playing" : "Paused").font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(1)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(.plain).flareFocusRing(radius:FlareChrome.Radius.control)
                .help("Go to \(media.title)")
                control("xmark", "Close Player") { model.send(.mediaClose,id:media.browser) }
            }
            HStack(spacing: 0) {
                control(media.playing ? "pause.fill" : "play.fill", media.playing ? "Pause" : "Play") { model.send(.mediaToggle,id:media.browser) }
                Spacer(minLength: 0)
                control(media.muted ? "speaker.slash.fill" : "speaker.wave.2.fill", media.muted ? "Unmute" : "Mute") { model.send(.mediaMute,id:media.browser) }
                if media.hasVideo {
                    Spacer(minLength: 0)
                    control("pip.enter", "Picture in Picture") { model.send(.mediaPip,id:media.browser) }
                }
            }.padding(.horizontal, 4)
        }
        .padding(.horizontal, 10).padding(.vertical, 8)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.08)))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Now playing: \(media.title)")
    }

    private func control(_ symbol: String, _ help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).frame(width: PanelKitMetric.control, height: PanelKitMetric.control).contentShape(Rectangle())
        }
        .buttonStyle(.plain).flareFocusRing(radius: FlareChrome.Radius.control)
        .foregroundStyle(.primary.opacity(0.8))
        .help(help)
        .accessibilityLabel(help)
    }
}

struct ChromiumSidebarBackground: ViewModifier {
    let theme: WorkspaceTheme?
    let draws: Bool
    func body(content: Content) -> some View {
        // The surface keeps the theme's own appearance; the content takes the scheme that reads on it (a forced appearance
        // must not override the contrast choice), over a scrim when the colour is a mid-tone neither scheme carries.
        if draws { content.background(ChromiumThemeScrim(theme:theme)).background(ChromiumWorkspaceBackground(theme:theme)).chromiumThemeContrast(theme) }
        else { content.chromiumThemeContrast(theme) }
    }
}

/// Geometry of Flare's frame in its own window, matching the WebKit app (Theme.cardInset, Theme.cornerRadius).
enum ChromiumWindowMetrics {
    /// The page card sits 5 pt from the window's top, right and bottom edges, and the sidebar
    /// panel 5 pt from its left, top and bottom. Keep equal to `kCardInset` in ViewsHost.mm and the drag strip in NativeShell.mm.
    static let inset: CGFloat = 5
    /// the toolbar row is 32 pt (was 38). Keep equal to `kPageBarHeight` in ViewsHost.mm.
    static let barHeight: CGFloat = 32
    /// Hit width of the sidebar resize handle (its drawn line is 3 pt). Inside the sidebar edge, so it stays under the 13 pt a
    /// row's close button leaves at its end (8 pt row inset plus 5 pt row padding): wider than the old 9 pt without taking that button.
    static let resizeHitWidth: CGFloat = 12
    /// The hit band is centred on the sidebar edge: half inside (under the 13 pt a row's close button leaves, so no row control
    /// is taken) and half over the page card's first points. `ChromiumSidebarHost.hitTest` keeps clicks in that outer half.
    static let resizeHitInside: CGFloat = resizeHitWidth / 2
    /// The band in the window's top-left coordinates; nil while the sidebar is hidden.
    static func resizeHitRect(sidebar: CGFloat, height: CGFloat) -> CGRect? {
        guard sidebar > 0 else { return nil }
        return CGRect(x:sidebar - resizeHitInside,y:0,width:resizeHitWidth,height:height)
    }
    /// One arrow key (or VoiceOver step) on the focused resize handle.
    static let resizeKeyStep: Double = 10
    /// Page card corner radius (about 10 pt).
    static let cornerRadius: CGFloat = 10
    /// The sidebar's floating panel: 5 pt in from the window's left, top and bottom edges, about 10 pt radius . Its
    /// rows keep `SidebarMetrics.rowInset`, which already matches 8.5 pt; the panel shows where the window around it is
    /// washed, as while a Space is drafted.
    static let sidebarRadius: CGFloat = 10
    static func sidebarPanel(height: CGFloat, sidebar: CGFloat) -> CGRect {
        CGRect(x:inset,y:inset,width:max(0,sidebar-inset),height:max(0,height-2*inset))
    }
    /// Theme cross-fade between the Space and the Create a Space draft (about 200 ms ease-out on sidebar, strip and page
    /// together, content swapped at t = 0), also used between Spaces.
    static let spaceThemeFade: Double = 0.2
    /// While a Space is drafted, the window outside the sidebar panel (page card included) is the draft's theme under this
    /// much white: a #0c0d24 sidebar against a #26263a page surface is a 10% white wash.
    static let draftWash: Double = 0.10
    /// The Create a Space panel covers the page only in Flare's own window with its frame drawn (the sidebar showing).
    static func coversPage(creating: Bool, sidebar: Double?, immersive: Bool) -> Bool {
        guard creating, let sidebar else { return false }
        return framed(sidebar:CGFloat(sidebar),immersive:immersive)
    }
    /// A window with no tabs always hides its blank placeholder page, in Flare's own window, with the sidebar hidden and in
    /// full screen too: otherwise the placeholder's blank page (black in dark mode) shows instead of the Space's theme.
    static func coversEmptyWindow(_ empty: Bool, sidebar: Double?) -> Bool { empty && sidebar != nil }
    /// The bottom bar's Space mark when the Space has no glyph or emoji: an 8 pt dot , full strength when chosen and
    /// 40% otherwise, inside the 30 pt `ChromiumSpaceMark.slot` target.
    static let spaceDot: CGFloat = 8
    static let spaceDotIdle: Double = 0.4
    /// Smallest pointer target of a sidebar or command-bar control.
    static let minTarget: CGFloat = 24
    /// Address pill inside the 32 pt bar: 28 pt high (hit target), up to 420 pt wide.
    static let addressPillHeight: CGFloat = 28
    static let addressPillMaxWidth: CGFloat = 420
    /// The page shows edge to edge while the sidebar is hidden: no inset, radius or page bar. The persisted toolbar
    /// setting is untouched; it applies again when the sidebar returns.
    static func framed(sidebar: CGFloat, immersive: Bool = false) -> Bool { !immersive && sidebar > 0 }
    /// Whether the page bar is drawn: the toolbar setting, only while Flare's frame is drawn.
    static func showsBar(_ setting: Bool, sidebar: CGFloat, immersive: Bool = false) -> Bool { setting && framed(sidebar:sidebar,immersive:immersive) }
    /// Command bar: 764 wide, opaque, radius about 16, 0.233 s fade out. Placed at 1710x1073 (top 369):
    /// a 326 pt bar centred vertically, 4 pt above centre.
    static let commandBarWidth: CGFloat = 764
    static let commandBarReferenceHeight: CGFloat = 326
    static let commandBarRaise: CGFloat = 4
    static let commandBarRadius: CGFloat = 16
    static let commandBarFadeOut: Double = 0.233
    /// Single-line result rows (a 45 pt highlight on a 50 pt pitch), header 69, section heading 24, optional footer 28.
    static let commandRowHeight: CGFloat = 45
    static let commandRowSpacing: CGFloat = 5
    static let commandBarHeader: CGFloat = 69
    static let commandSectionHeight: CGFloat = 24
    static let commandFooterHeight: CGFloat = 28
    static let commandListMax: CGFloat = 450
    /// Opens with a short fade and 1.5% settle from the top (it opens in one frame; this keeps that feel), closes with a 0.233 s fade.
    static let commandOpenDuration: Double = 0.12
    static var commandTransition: AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.985, anchor: .top)), removal: .opacity)
    }
    static func commandAnimation(open: Bool) -> Animation? {
        reduceMotion ? nil : .easeOut(duration: open ? commandOpenDuration : commandBarFadeOut)
    }
    /// Opaque command-bar fill: dark is (48,48,48); the light value is derived (a light material over a white page), not measured.
    static let commandBarDark = 48.0 / 255.0
    static let commandBarLight = 250.0 / 255.0
    static func commandBarTop(height: CGFloat) -> CGFloat {
        guard height.isFinite else { return 24 }
        return max(24, (height - commandBarReferenceHeight) / 2 - commandBarRaise)
    }
    /// Sidebar slide when hover-revealed (0.233 s).
    static let revealDuration: Double = 0.233
    static var reduceMotion: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
    /// What the top strip keeps from the page while the sidebar is hidden: the band above it and the inset on the other three
    /// sides (`ChromiumTopStripRule.pageInsets`; the views host lays Chromium's page out to the same rect).
    typealias HiddenChrome = (top: CGFloat, side: CGFloat)
    /// The page while the sidebar is hidden: the whole window, or what is left of it under the strip.
    static func hiddenRect(size: CGSize, hidden: HiddenChrome?) -> CGRect {
        guard let hidden else { return CGRect(origin:.zero,size:size) }
        return CGRect(x:hidden.side,y:hidden.top,width:max(0,size.width-2*hidden.side),height:max(0,size.height-hidden.top-hidden.side))
    }
    /// The card (bar and page) in top-left coordinates.
    static func card(size: CGSize, sidebar: CGFloat, immersive: Bool = false, hidden: HiddenChrome? = nil) -> CGRect {
        if !framed(sidebar:sidebar,immersive:immersive) { return hiddenRect(size:size,hidden:hidden) }
        let left = sidebar
        return CGRect(x:left,y:inset,width:max(0,size.width-left-inset),height:max(0,size.height-2*inset))
    }
    /// Where Chromium's page shows through: the card below the bar, or all of it when the toolbar is hidden.
    static func page(size: CGSize, sidebar: CGFloat, bar: Bool = true, immersive: Bool = false, hidden: HiddenChrome? = nil) -> CGRect {
        if !framed(sidebar:sidebar,immersive:immersive) { return hiddenRect(size:size,hidden:hidden) }
        let card = card(size:size,sidebar:sidebar)
        let top = bar ? barHeight : 0
        return CGRect(x:card.minX,y:card.minY+top,width:card.width,height:max(0,card.height-top))
    }
    /// Full screen with the sidebar hidden (WebKit's `immersive`): no bar, inset, corners or border.
    static func isImmersive(fullScreen: Bool, sidebar: Double?) -> Bool { fullScreen && sidebar == 0 }
    /// The button that brings the sidebar back, and the corner the pointer must be near for it to appear (top-left origin).
    static let cornerButton = CGRect(x:10,y:10,width:30,height:26)
    static let cornerZone = CGSize(width:72,height:60)
    static func nearCorner(_ point: CGPoint) -> Bool { point.x <= cornerZone.width && point.y <= cornerZone.height }
    /// Hover-edge reveal while the sidebar is collapsed (WebKit's `RootView`): the pointer at the window's left edge brings
    /// the sidebar over the page, and it stays until the pointer leaves the revealed sidebar. Top-left origin.
    static let peekEdge: CGFloat = 6
    /// Space around the revealed sidebar (WebKit pads it by 6 on each side).
    static let peekPadding: CGFloat = 6
    /// The area the revealed sidebar covers, shadow gap included.
    static func peekRegion(width: Double) -> CGRect { CGRect(x:0,y:0,width:CGFloat(width)+2*peekPadding,height:.greatestFiniteMagnitude) }
    /// Whether the pointer at `point` wants the sidebar shown: at the edge when hidden, inside the revealed sidebar when shown.
    static func peekWants(_ point: CGPoint, shown: Bool, width: Double) -> Bool {
        guard point.x.isFinite, point.y.isFinite, point.y >= 0 else { return false }
        return shown ? peekRegion(width:width).contains(point) : point.x >= 0 && point.x <= peekEdge
    }
}

/// The window background with the page cut out, so Chromium's page (under this view) shows through with rounded
/// lower corners.
private struct ChromiumPageHole: Shape {
    let sidebar: CGFloat
    var bar = true
    /// The sidebar is hidden and the top strip owns the chrome: the page is what it leaves, rounded when inset from the sides.
    var hidden: ChromiumWindowMetrics.HiddenChrome? = nil
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        let page = ChromiumWindowMetrics.page(size:rect.size,sidebar:sidebar,bar:bar,hidden:hidden)
        // Collapsed: the page is the whole window, square, unless the strip leaves a card.
        if !ChromiumWindowMetrics.framed(sidebar:sidebar) {
            let r = (hidden?.side ?? 0) > 0 ? ChromiumWindowMetrics.cornerRadius : 0
            path.addPath(RoundedRectangle(cornerRadius:r,style:.continuous).path(in:page)); return path
        }
        let r = ChromiumWindowMetrics.cornerRadius
        let top = bar ? 0 : r
        path.addPath(UnevenRoundedRectangle(cornerRadii:.init(topLeading:top,bottomLeading:r,bottomTrailing:r,topTrailing:top),style:.continuous).path(in:page))
        return path
    }
}

/// The empty parts of a bar move the window (Flare's window has no title bar); double-click zooms, as a title bar does.
private final class ChromiumWindowDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.flareDrag(with: event) }
    }
}
private struct ChromiumWindowDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromiumWindowDragNSView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

/// Hover surface for page-bar buttons: a 28 pt-minimum target with a soft rounded fill (0.12 s).
struct ChromiumBarHover: ViewModifier {
    var enabled = true
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius:FlareChrome.Radius.control,style:.continuous)
                .fill(Color.primary.opacity(hover.on && enabled ? (scheme == .dark ? 0.12 : 0.08) : 0)))
            .contentShape(Rectangle())
            .onHover { hover.on = $0 }
            .animation(FlareMotion.hover(reduced),value:hover.on)
    }
}

/// Indeterminate progress line along the bottom edge of the page bar while the page loads (Chromium reports no fraction to the sidebar).
/// The sweep is drawn from a timeline that lives and dies with this view. An endlessly repeating animation started with `withAnimation`
/// outlived the line once loading ended and kept the hosting view re-rendering every frame while the window sat idle.
struct ChromiumLoadingLine: View {
    /// The shown Space's accent (`ChromiumSidebarModel.spaceAccent`); the system accent where no Space owns the bar (the top strip).
    var accent: Color = .accentColor
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// Ease-in-out position (0...1) of a one-second sweep at `time`.
    static func sweep(at time: TimeInterval) -> Double {
        let t = time - time.rounded(.down)
        return t < 0.5 ? 2 * t * t : 1 - pow(-2 * t + 2, 2) / 2
    }
    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width * 0.28
            // 60 frames a second is smooth for a 2-point sweep; on a 120 Hz display an uncapped timeline re-ran this body
            // twice as often while any page loaded.
            TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduced)) { context in
                let progress = CGFloat(Self.sweep(at: context.date.timeIntervalSinceReferenceDate))
                let full: CGFloat = geometry.size.width
                let x: CGFloat = reduced ? (full - width) / 2 : (full + width) * progress - width
                Capsule().fill(accent.opacity(0.9)).frame(width:width,height:2)
                    .offset(x:x)
                    .opacity(reduced ? 0.6 : 1)
            }
        }.frame(height:2).clipped().allowsHitTesting(false).accessibilityHidden(true)
    }
}

private struct ChromiumPageBar: View {
    @ObservedObject var model: ChromiumSidebarModel
    @StateObject private var hoverAddress = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// The page shown, or nil while a Space is drafted (the cover hides it, so the strip shows the empty placeholder).
    private var page: ChromiumSidebarSnapshot.Page? { drafting ? nil : model.snapshot.pages.first(where:{$0.id == model.snapshot.selected}) }
    private var drafting: Bool { model.newSpace != nil }
    private var navigable: Bool { !drafting }
    private var loading: Bool { page?.loading == true }
    var body: some View {
        let security = ChromiumAddressSecurity(page?.url)
        let text = drafting ? nil : page.flatMap { ChromiumAddressDisplay.text(url:$0.url,title:$0.title,host:$0.displayHost) }
        HStack(spacing:4) {
            Group {
                IconButton(symbol:"chevron.left",help:"Back",enabled:navigable) { model.send(.command,command:.back) }.flareFocusRing(radius:FlareChrome.Radius.control)
                IconButton(symbol:"chevron.right",help:"Forward",enabled:navigable) { model.send(.command,command:.forward) }.flareFocusRing(radius:FlareChrome.Radius.control)
                if loading { IconButton(symbol:"xmark",help:"Stop",enabled:navigable) { model.send(.command,command:.stop) }.flareFocusRing(radius:FlareChrome.Radius.control) }
                else { IconButton(symbol:"arrow.clockwise",help:"Reload",enabled:navigable) { model.send(.command,command:.reload) }.flareFocusRing(radius:FlareChrome.Radius.control) }
            }.disabled(!navigable)
            .animation(FlareMotion.hover(reduced),value:loading)
            Spacer(minLength:8)
            Button {
                    model.openPalette(page?.url ?? "")
                } label: {
                    HStack(spacing:6) {
                        if text != nil {
                            Image(systemName:security.symbol).font(.system(size:security == .other ? 11 : 10.5,weight:.semibold))
                                .foregroundStyle(security == .insecure ? Color.orange : Color.secondary)
                                .accessibilityLabel(security.label)
                        }
                        // A new page shows a centred placeholder instead of an empty pill.
                        Text(text ?? ChromiumAddressDisplay.placeholder)
                            .font(.system(size:13,weight:text == nil ? .regular : .medium)).foregroundStyle(text == nil ? Color.secondary : Color.primary)
                            .lineLimit(1).truncationMode(.middle)
                    }.padding(.horizontal,12).frame(height:ChromiumWindowMetrics.addressPillHeight).frame(maxWidth:ChromiumWindowMetrics.addressPillMaxWidth)
                    .background(RoundedRectangle(cornerRadius:FlareChrome.Radius.control,style:.continuous)
                        .fill(Color.primary.opacity(hoverAddress.on ? (scheme == .dark ? 0.10 : 0.07) : 0)))
                    .contentShape(Rectangle())
                }.buttonStyle(FlarePressStyle()).flareFocusRing(radius:FlareChrome.Radius.control).help("Search or enter address")
                .onHover { hoverAddress.on = $0 }
                .animation(FlareMotion.hover(reduced),value:hoverAddress.on)
                .disabled(drafting)
                .accessibilityLabel("Address: \(text ?? "no page")")
                .accessibilityHint("Opens the command bar to search or enter an address")
            Spacer(minLength:8)
            Group {
                ChromiumExtensionButtons(model:model)
                ChromiumPageToolsMenu(model:model,width:32) {
                    Image(systemName:"slider.horizontal.3").font(.system(size:13)).frame(height:28)
                }.modifier(ChromiumBarHover()).help("Page Tools").accessibilityLabel("Page Tools")
            }.disabled(drafting).opacity(drafting ? 0.45 : 1)
        }
        .accessibilityElement(children:.contain).accessibilityLabel("Page toolbar")
        .padding(.horizontal,8)
        .frame(height:ChromiumWindowMetrics.barHeight)
        .background(ChromiumWindowDragArea())
        .overlay(alignment:.bottom) {
            ZStack {
                Rectangle().fill(Color.primary.opacity(FlareChrome.divider(scheme) * 0.6)).frame(height:0.5)
                if page?.loading == true { ChromiumLoadingLine(accent:model.spaceAccent).transition(.opacity) }
            }.animation(FlareChrome.disclosure(reduced),value:page?.loading == true)
        }
    }
}

/// Moves the sliding sidebar with a transform, not a layout offset (which moved the rows' visible rect on every frame of a
/// slide, so the lazy list placed all of its rows again each time). Not `visualEffect`: that drew the whole sidebar into a
/// CPU-backed layer that was repainted, and waited on, after every change of the sidebar (each tab switch).
struct ChromiumSlideShift: ViewModifier {
    let x: CGFloat
    func body(content: Content) -> some View {
        content.transformEffect(CGAffineTransform(translationX: x, y: 0))
    }
}

/// The sidebar width Flare's frame is drawn with (see `ChromiumSidebarModel.windowFrame`).
final class ChromiumWindowFrame: ObservableObject {
    @Published var width: Double? = nil
    /// While the sidebar slides: the width its contents stay laid out at (they move rather than reflow); nil otherwise.
    @Published var layoutWidth: Double? = nil
    /// What the views other than the frame read from the width: absent (side panel), hidden, or shown.
    static func kind(_ width: Double?) -> Int { width == nil ? 0 : width == 0 ? 1 : 2 }
}

/// The command bar's state that changes on each keystroke (see `ChromiumSidebarModel.paletteState`).
final class ChromiumPaletteState: ObservableObject {
    @Published var query = ""
    @Published var items: [ChromiumPaletteItem] = []
    @Published var selection = 0
    @Published var focus = 0
    /// The typed text the results belong to; results for any other text are stale and never shown.
    @Published var resultsQuery: String? = nil
}

/// Flare.app's command bar (CommandBarView), with results ranked by the same engine in the layout. Layout: single-line rows (leading
/// icon, title, inline detail, trailing action hint), sections only when results mix kinds, no footer.
private struct ChromiumCommandBar: View {
    @ObservedObject var model: ChromiumSidebarModel
    /// Observed here only: the query, results and highlight redraw the bar, not the sidebar.
    @ObservedObject var state: ChromiumPaletteState
    @Environment(\.colorScheme) private var colorScheme
    @Namespace private var selection
    /// No scrim is drawn over the page (measured: outside pixels unchanged), only a drop shadow; the bar itself is opaque.
    private var fill: Color { Color(white: colorScheme == .dark ? ChromiumWindowMetrics.commandBarDark : ChromiumWindowMetrics.commandBarLight) }
    /// A heading above the first result of each kind, only when more than one kind is listed (a plain address or search shows none).
    private var sections: Bool { Set(model.palette.map(\.kind)).count > 1 }
    private func heading(at index: Int) -> String? {
        guard sections else { return nil }
        let items = model.palette
        guard items.indices.contains(index), index == 0 || items[index - 1].kind != items[index].kind else { return nil }
        return items[index].label
    }
    /// The highlighted result's inline completion and the Tab chip (the two-tone field).
    private var completion: ChromiumCommandCompletion {
        let items = model.palette, index = model.paletteSelection
        // Results ranked for earlier text never complete or chip the text now typed.
        guard model.paletteResultsQuery == model.paletteQuery else { return ChromiumCommandCompletion(query: "", chosen: nil, first: nil, selection: 0, count: 0) }
        return ChromiumCommandCompletion(query: model.paletteQuery, chosen: items.indices.contains(index) ? items[index] : nil,
                                         first: items.first, selection: index, count: items.count)
    }
    var body: some View {
        GeometryReader { geometry in
            let top = ChromiumWindowMetrics.commandBarTop(height: geometry.size.height)
            let radius = ChromiumWindowMetrics.commandBarRadius
            let headings = model.palette.indices.filter { heading(at: $0) != nil }.count
            let footer = model.instantLinksFooter
            ZStack(alignment: .top) {
                Color.clear.contentShape(Rectangle()).onTapGesture { model.paletteOpen = false }
                    .accessibilityHidden(true)
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        Image(systemName: "magnifyingglass").font(.system(size: 16, weight: .medium)).foregroundStyle(.secondary)
                        CommandTextField(text: model.paletteQuery, focusToken: model.paletteFocus,
                                         completion: completion.suffix,
                                         placeholder: model.paletteNewTab ? ChromiumAddressDisplay.placeholder : "Navigate this tab, or search commands", fontSize: 17,
                                         onChange: { model.setPaletteQuery($0) }, onMove: { model.movePalette(by: $0) },
                                         onSubmit: { shift in model.submitPalette(shift: shift) }, onCancel: { model.paletteOpen = false },
                                         onTab: { model.tabPalette(backwards: ChromiumKeyLoop.shiftIsDown) })
                            .frame(height: 28).accessibilitySortPriority(3)
                        if let chip = completion.chip { ChromiumCommandTabChip(title: chip) }
                        Button { model.paletteOpen = false } label: {
                            Text("Esc").font(.system(size: 10.5, weight: .medium)).foregroundStyle(.secondary)
                                .padding(.horizontal, 6).padding(.vertical, 3)
                                .background(RoundedRectangle(cornerRadius: FlareChrome.Radius.chip, style: .continuous).fill(Color.primary.opacity(colorScheme == .dark ? 0.08 : 0.06)))
                                .frame(minHeight: ChromiumWindowMetrics.minTarget).contentShape(Rectangle())
                        }.buttonStyle(FlarePressStyle()).flareFocusRing(radius: FlareChrome.Radius.control).help("Dismiss (Esc)").accessibilityLabel("Dismiss command bar")
                    }.padding(.horizontal, 18).frame(height: ChromiumWindowMetrics.commandBarHeader)
                    Rectangle().fill(Color.primary.opacity(FlareChrome.divider(colorScheme))).frame(height: 0.5)
                    ScrollViewReader { proxy in
                        ScrollView {
                            LazyVStack(spacing: 0) {
                                ForEach(Array(model.palette.enumerated()), id: \.element.id) { index, item in
                                    if let title = heading(at: index) {
                                        Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 10).padding(.bottom, 3).frame(height: ChromiumWindowMetrics.commandSectionHeight, alignment: .bottom)
                                            .accessibilityAddTraits(.isHeader)
                                    }
                                    Button { model.choose(item) } label: {
                                        ChromiumCommandRow(item: item, intent: model.intent(for: item), highlighted: index == model.paletteSelection, selection: selection, icon: model.paletteIcon(item))
                                    }.buttonStyle(.plain).flareFocusRing(radius:FlareChrome.Radius.control + 2)
                                    // Every row is one block of the same pitch (highlight plus gap), so headings never change the rhythm.
                                    .frame(height: ChromiumWindowMetrics.commandRowHeight).padding(.bottom, ChromiumWindowMetrics.commandRowSpacing).id(item.id)
                                }
                                if model.palette.isEmpty {
                                    Text("No matching pages or commands").foregroundStyle(.secondary).font(.system(size: 13)).padding(24)
                                }
                            }.padding(.horizontal, 8).padding(.top, ChromiumPaletteHeight.listPadding.top).padding(.bottom, ChromiumPaletteHeight.listPadding.bottom)
                            .animation(ChromiumWindowMetrics.reduceMotion ? nil : .easeOut(duration: FlareChrome.Duration.selection), value: model.paletteSelection)
                        }.frame(height: ChromiumPaletteHeight.fitted(count: model.palette.count, headings: headings, viewportHeight: geometry.size.height, top: top, footer: footer != nil))
                            .accessibilityLabel("Results").accessibilitySortPriority(2)
                            .onChange(of: model.paletteSelection) { index in
                                if model.palette.indices.contains(index) { proxy.scrollTo(model.palette[index].id) }
                            }
                    }
                    if let footer {
                        Rectangle().fill(Color.primary.opacity(FlareChrome.divider(colorScheme))).frame(height: 0.5)
                        HStack { Text(footer); Spacer() }
                            .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 18).frame(height: ChromiumWindowMetrics.commandFooterHeight)
                    }
                }
                .frame(width: min(ChromiumWindowMetrics.commandBarWidth, max(260, geometry.size.width - 48)))
                .accessibilityElement(children: .contain).accessibilityLabel("Command bar")
                .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(fill))
                .overlay(RoundedRectangle(cornerRadius: radius, style: .continuous).strokeBorder(Color.primary.opacity(FlareChrome.hairline(colorScheme)), lineWidth: 0.5))
                .shadow(color: .black.opacity(colorScheme == .dark ? FlareChrome.Shadow.overlay.opacity : 0.18), radius: FlareChrome.Shadow.overlay.radius, y: FlareChrome.Shadow.overlay.y)
                .padding(.top, top)
            }
        }
    }
}

/// The two-tone command field: the typed text stays as typed and the rest of the highlighted page's host follows it dimmed
/// ("git" + "hub.com"), so the field shows what Return opens; a keyword-only site search shows a "Search <site>  Tab" chip, the
/// result of Tab there (`ChromiumKeyLoop.paletteTab`). Display only: the typed text is never replaced.
struct ChromiumCommandCompletion: Equatable {
    /// Results that open an existing page: their subtitle ends with the page's address.
    static let pageKinds: Set<String> = ["tab", "pinned", "favorite", "history", "archived"]
    var suffix: String?
    var chip: String?

    init(query: String, chosen: ChromiumPaletteItem?, first: ChromiumPaletteItem?, selection: Int, count: Int) {
        suffix = chosen.flatMap { Self.suffix(query: query, item: $0) }
        let tab = ChromiumKeyLoop.paletteTab(query: query, first: first.map { (kind: $0.kind, id: $0.id) }, selection: selection, count: count, backwards: false)
        if case .completeKeyword = tab { chip = first?.title } else { chip = nil }
    }

    /// The rest of the item's host after `query`, or nil when the query is not a plain prefix of it (leading space, inner
    /// space, a scheme or path typed, a host the query does not start).
    static func suffix(query: String, item: ChromiumPaletteItem) -> String? {
        guard !query.isEmpty, pageKinds.contains(item.kind), !query.contains(where: { $0.isWhitespace || $0 == "/" }) else { return nil }
        let address = item.subtitle.components(separatedBy: " · ").last ?? item.subtitle
        guard var host = URL(string: address)?.host?.lowercased() else { return nil }
        if host.hasPrefix("www."), !query.lowercased().hasPrefix("www.") { host.removeFirst(4) }
        guard host.count > query.count, host.hasPrefix(query.lowercased()) else { return nil }
        return String(host.dropFirst(query.count))
    }
}

/// "Search YouTube  Tab": what Tab does when the top result is a site-search keyword.
private struct ChromiumCommandTabChip: View {
    let title: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
            Text("Tab").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                .frame(width: 28, height: 16)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(scheme == .dark ? 0.1 : 0.07)))
                .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
        }
        .fixedSize().accessibilityElement(children: .combine).accessibilityLabel("\(title), press Tab")
    }
}

private struct ChromiumCommandRow: View {
    let item: ChromiumPaletteItem
    let intent: String
    let highlighted: Bool
    let selection: Namespace.ID
    /// The site's icon for a result that opens a page; nil keeps the kind's symbol.
    var icon: NSImage? = nil
    @StateObject private var hover = Flag()
    @Environment(\.flareReducedMotion) private var appReduced
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.colorScheme) private var scheme
    /// Either Reduce Motion source, as `IconButton` and `FlarePressStyle` resolve it.
    private var reduced: Bool { appReduced || systemReduced }
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FlareChrome.Radius.control + 2, style: .continuous)
        HStack(spacing: 12) {
            if let icon { SidebarPageIcon(host: nil, image: icon, size: 18).frame(width: 20, height: 20) }
            else {
                Image(systemName: item.symbol).font(.system(size: 14, weight: .regular))
                    .frame(width: 20, height: 20)
                    .foregroundStyle(highlighted ? Color.primary : Color.secondary)
            }
            Text(item.title).font(.system(size: 14, weight: highlighted ? .medium : .regular)).lineLimit(1)
            if !item.subtitle.isEmpty {
                Text(item.subtitle).font(.system(size: 13)).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    .layoutPriority(-1)
            }
            Spacer(minLength: 8)
            if let shortcut = ChromiumShortcuts.hint(for:item.step,supplied:item.shortcut,in:ChromiumShortcuts.registry) {
                Text(shortcut).font(.system(size: 11.5, design: .rounded)).foregroundStyle(.secondary)
            }
            if highlighted || hover.on {
                HStack(spacing: 4) {
                    Text(intent).font(.system(size: 11.5, weight: highlighted ? .medium : .regular))
                    if highlighted {
                        Image(systemName: "return").font(.system(size: 9.5, weight: .bold))
                    }
                }
                .foregroundStyle(highlighted ? Color.primary : Color.secondary)
                .padding(.horizontal, 6).padding(.vertical, 2)
                .background(RoundedRectangle(cornerRadius: 4, style: .continuous).fill(Color.primary.opacity(highlighted ? (scheme == .dark ? 0.14 : 0.08) : 0)))
            }
        }.foregroundStyle(.primary).padding(.horizontal, 10).frame(height: ChromiumWindowMetrics.commandRowHeight)
            .background {
                ZStack {
                    shape.fill(Color.primary.opacity(hover.on && !highlighted ? (scheme == .dark ? 0.06 : 0.045) : 0))
                    if highlighted {
                        shape.fill(Color.primary.opacity(scheme == .dark ? 0.18 : 0.10))
                            .overlay(shape.strokeBorder(Color.primary.opacity(scheme == .dark ? 0.25 : 0.18), lineWidth: 0.75))
                            .matchedGeometryEffect(id: "selection", in: selection)
                    }
                }
            }
            .contentShape(Rectangle()).onHover { hover.on = $0 }
            .animation(FlareMotion.hover(reduced), value: hover.on)
            .accessibilityElement(children: .combine).accessibilityAddTraits(highlighted ? .isSelected : [])
    }
}

/// Procedural film grain over the sidebar surface (luminance noise about +-3 on a flat theme colour). The tile is generated
/// at run time from a fixed seed, so it is deterministic and carries no borrowed artwork. A theme that chooses a texture
/// pattern, or sets its texture strength to zero, turns the grain off.
enum ChromiumGrain {
    /// Mean alpha of the black/white speckle; ~0.02 shifts mid-tone luminance by about 3/255 (tune here).
    static let alpha: Double = 0.02
    static let tilePixels = 128
    static let seed: UInt64 = 0x5EED_A5C1
    static func enabled(_ theme: WorkspaceTheme?) -> Bool {
        guard let theme else { return true }
        return theme.pattern == .none && theme.textureStrength > 0
    }
    static let tile: CGImage? = {
        let n = tilePixels
        var bytes = [UInt8](repeating:0,count:n*n*4)
        var state = seed
        func next() -> Double {
            state = state &* 6364136223846793005 &+ 1442695040888963407
            return Double((state >> 33) & 0xFFFFFF) / Double(0xFFFFFF)
        }
        for i in 0..<(n*n) {
            let white = next() < 0.5
            let a = min(1, max(0, 2 * alpha * next()))
            let value = UInt8(a * 255 + 0.5)
            let base = i * 4
            let c = white ? value : 0
            bytes[base] = c; bytes[base+1] = c; bytes[base+2] = c; bytes[base+3] = value
        }
        guard let provider = CGDataProvider(data:Data(bytes) as CFData) else { return nil }
        return CGImage(width:n,height:n,bitsPerComponent:8,bitsPerPixel:32,bytesPerRow:n*4,space:CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo:CGBitmapInfo(rawValue:CGImageAlphaInfo.premultipliedLast.rawValue),provider:provider,decode:nil,
                       shouldInterpolate:false,intent:.defaultIntent)
    }()
}

private struct ChromiumSidebarGrain: View {
    let theme: WorkspaceTheme?
    var body: some View {
        if ChromiumGrain.enabled(theme), let tile = ChromiumGrain.tile {
            // Scale 2: one noise pixel per device pixel on a Retina display.
            Image(decorative:tile,scale:2).resizable(resizingMode:.tile).allowsHitTesting(false).accessibilityHidden(true)
        }
    }
}

/// Flare's frame in its own window: the Space's theme everywhere except the page, the sidebar, and the page bar on
/// top of the card.
private struct ChromiumWindowChrome: View {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var frame: ChromiumWindowFrame
    var body: some View {
        let sidebar = CGFloat(frame.width ?? 0)
        let theme = model.chromeTheme
        let bar = model.snapshot.workspaceLayout?.toolbarVisible ?? true
        Group {
        if model.immersive {
            GeometryReader { geometry in
            ZStack(alignment:.topLeading) {
                if model.snapshot.emptyWindow == true && model.newSpace == nil {
                    ChromiumThemeBackdrop(theme:theme,revision:model.themeRevision)
                        .frame(width:geometry.size.width,height:geometry.size.height)
                        .allowsHitTesting(false).accessibilityHidden(true)
                    ChromiumEmptyWindowPrompt(model:model,hint:true).frame(width:geometry.size.width,height:geometry.size.height)
                }
                if model.nearCorner {
                    ChromiumImmersiveButton { model.send(.toggle) }
                        .frame(width:ChromiumWindowMetrics.cornerButton.width,height:ChromiumWindowMetrics.cornerButton.height)
                        .padding(.leading,ChromiumWindowMetrics.cornerButton.minX).padding(.top,ChromiumWindowMetrics.cornerButton.minY)
                        .transition(.opacity)
                }
                ChromiumFindOverlay(find:model.find,model:model,page:model.pageRect(size:geometry.size))
                if model.paletteOpen { ChromiumCommandBar(model:model,state:model.paletteState).transition(ChromiumWindowMetrics.commandTransition) }
            }
            .frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            .animation(.easeOut(duration:0.15),value:model.nearCorner)
            .animation(ChromiumWindowMetrics.commandAnimation(open:model.paletteOpen),value:model.paletteOpen)
            }
        } else {
        GeometryReader { geometry in
            let card = ChromiumWindowMetrics.card(size:geometry.size,sidebar:sidebar,hidden:model.hiddenChrome)
            ZStack(alignment:.topLeading) {
                ChromiumThemeBackdrop(theme:theme,revision:model.themeRevision)
                    .mask(ChromiumPageHole(sidebar:sidebar,bar:bar,hidden:model.hiddenChrome).fill(style:FillStyle(eoFill:true)))
                if sidebar > 0 {
                    ChromiumSidebarGrain(theme:theme).frame(width:sidebar,height:geometry.size.height)
                }
                ChromiumDraftCover(model:model,size:geometry.size,sidebar:sidebar,card:card)
                // While it slides the sidebar keeps its full layout and moves; its right edge follows the drawn width. Hidden, it
                // stays built (off the window, invisible and inert): removing it destroyed every row, and showing it again
                // rebuilt them all, which was most of the cost of a toggle in a Space with many tabs.
                let rest = CGFloat(model.snapshot.workspaceLayout?.sidebarWidth ?? AppSettings.defaultSidebarWidth)
                let full = max(sidebar, CGFloat(frame.layoutWidth ?? 0), sidebar > 0 ? 0 : rest)
                ChromiumSidebar(model:model,framed:true)
                    .padding(.top,ChromiumWindowMetrics.inset)
                    .frame(width:full,height:geometry.size.height)
                    .modifier(ChromiumSlideShift(x:sidebar - full))
                    .opacity(sidebar > 0 ? 1 : 0)
                    .allowsHitTesting(sidebar > 0)
                    .accessibilityHidden(sidebar == 0)
                if ChromiumWindowMetrics.showsBar(bar,sidebar:sidebar) {
                    // A slim strip: no fill of its own, so the Space's theme runs into the page card's top edge.
                    ChromiumPageBar(model:model)
                        .frame(width:card.width)
                        .offset(x:card.minX,y:card.minY)
                }
                if !model.coversPage {
                    ChromiumFindOverlay(find:model.find,model:model,page:model.pageRect(size:geometry.size))
                }
                if model.paletteOpen { ChromiumCommandBar(model:model,state:model.paletteState).transition(ChromiumWindowMetrics.commandTransition) }
            }
            .animation(ChromiumWindowMetrics.commandAnimation(open:model.paletteOpen),value:model.paletteOpen)
        }
        }
        }
        .overlay(alignment:.topLeading) {
            if model.peek && model.windowFrame == 0 && !model.paletteOpen {
                ChromiumSidebar(model:model,framed:true)
                    .padding(.top,ChromiumWindowMetrics.inset)
                    .frame(width:CGFloat(model.peekWidth),alignment:.topLeading)
                    .frame(maxHeight:.infinity)
                    .background(ChromiumThemeBackdrop(theme:theme,revision:model.themeRevision))
                    .clipShape(RoundedRectangle(cornerRadius:12,style:.continuous))
                    .shadow(color:.black.opacity(0.28),radius:18,x:4)
                    .padding(EdgeInsets(top:model.peekTop,leading:ChromiumWindowMetrics.peekPadding,bottom:ChromiumWindowMetrics.peekPadding,trailing:ChromiumWindowMetrics.peekPadding))
                    .transition(.move(edge:.leading).combined(with:.opacity))
            }
        }
        .animation(ChromiumWindowMetrics.reduceMotion ? nil : .easeOut(duration:ChromiumWindowMetrics.revealDuration),value:model.peek)
        .chromiumThemeContrast(theme)
        .ignoresSafeArea()
    }
}

/// The window's theme surface. A new theme (another Space, or the Create a Space draft) cross-fades in over the old one;
/// the animation is scoped to this view so the sidebar's rows do not ride along.
private struct ChromiumThemeBackdrop: View {
    let theme: WorkspaceTheme?
    let revision: Int
    var body: some View {
        ZStack {
            ChromiumWorkspaceBackground(theme:theme).id(revision).transition(.opacity)
            ChromiumThemeScrim(theme:theme)
        }
        .animation(ChromiumWindowMetrics.reduceMotion ? nil : .easeOut(duration:ChromiumWindowMetrics.spaceThemeFade),value:revision)
    }
}

/// While a Space is drafted the live page is hidden: the page card becomes an empty surface in the draft's theme and the window
/// around the sidebar panel takes the same light wash, so sidebar, strip and page show the new Space's look together. It fades
/// in and out with the theme (0.2 s ease-out). Drawn above Chromium's page; the host view keeps the page's clicks meanwhile.
private struct ChromiumDraftCover: View {
    @ObservedObject var model: ChromiumSidebarModel
    let size: CGSize
    let sidebar: CGFloat
    let card: CGRect
    var body: some View {
        let covered = model.coversPage
        ZStack(alignment:.topLeading) {
            if covered {
                ZStack(alignment:.topLeading) {
                    ChromiumThemeBackdrop(theme:model.chromeTheme,revision:model.themeRevision)
                        .frame(width:card.width,height:card.height)
                        .clipShape(RoundedRectangle(cornerRadius:ChromiumWindowMetrics.cornerRadius,style:.continuous))
                        .offset(x:card.minX,y:card.minY)
                    if sidebar > 0 {
                        ChromiumDraftWash(sidebar:ChromiumWindowMetrics.sidebarPanel(height:size.height,sidebar:sidebar))
                            .fill(Color.white.opacity(ChromiumWindowMetrics.draftWash),style:FillStyle(eoFill:true))
                    }
                }
                .frame(width:size.width,height:size.height,alignment:.topLeading)
                .allowsHitTesting(false).accessibilityHidden(true)
                .transition(.opacity)
                if model.snapshot.emptyWindow == true && model.newSpace == nil {
                    ChromiumEmptyWindowPrompt(model:model,hint:sidebar == 0).frame(width:card.width,height:card.height).offset(x:card.minX,y:card.minY)
                }
            }
        }
        .frame(width:size.width,height:size.height,alignment:.topLeading)
        .animation(ChromiumWindowMetrics.reduceMotion ? nil : .easeOut(duration:ChromiumWindowMetrics.spaceThemeFade),value:covered)
    }
}

/// The empty window over the blank cover: every tab is closed. With the sidebar showing, its "Drop a tab here or press ⌘T"
/// row says what to do and the page area stays blank. With the sidebar hidden or in full screen there is no such row, so a
/// quiet hint is centred on the page area instead. The area keeps an accessibility label so it is not silent to VoiceOver.
private struct ChromiumEmptyWindowPrompt: View {
    @ObservedObject var model: ChromiumSidebarModel
    var hint = false
    var body: some View {
        ZStack {
            Color.clear
            if hint {
                VStack(spacing:6) {
                    Text("No tabs open").font(.system(size:15,weight:.semibold))
                    Text("Press ⌘T for a new tab").font(.system(size:13))
                        .foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.center)
                .opacity(0.8)
                .transition(.opacity)
            }
        }
        .frame(maxWidth:.infinity,maxHeight:.infinity)
        .allowsHitTesting(false)
        .accessibilityElement().accessibilityLabel("No tabs open. Press Command T for a new tab.")
    }
}

/// The whole window except the sidebar's rounded panel.
private struct ChromiumDraftWash: Shape {
    let sidebar: CGRect
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(RoundedRectangle(cornerRadius:ChromiumWindowMetrics.sidebarRadius,style:.continuous).path(in:sidebar))
        return path
    }
}

/// Flare's find bar at the top trailing corner of the page, where the WebKit app shows it (`RootView`'s `FindOverlay`). Its
/// frame is recorded so the host view keeps clicks on it instead of handing them to Chromium's page underneath.
private struct ChromiumFindOverlay: View {
    @ObservedObject var find: FindModel
    let model: ChromiumSidebarModel
    /// The page's rect in the host view (top-left origin).
    let page: CGRect
    var body: some View {
        if find.isVisible {
            FindBar(find:find, tabStepsMatches:true, keyboardControls:true)
                .background(GeometryReader { geometry in
                    Color.clear.onAppear { model.findFrame = geometry.frame(in:.global) }
                        .onChange(of:geometry.frame(in:.global)) { value in model.findFrame = value }
                        .onDisappear { model.findFrame = .zero }
                })
                .frame(width:page.width,height:page.height,alignment:.topTrailing)
                .offset(x:page.minX,y:page.minY)
        }
    }
}

/// The only chrome over a full-screen page: a small translucent button that brings the sidebar back. It stays quiet
/// until the pointer is near it (WebKit's `ImmersiveSidebarButton`).
private struct ChromiumImmersiveButton: View {
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.flareReducedMotion) private var appReduced
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    private var reduced: Bool { appReduced || systemReduced }
    var body: some View {
        Button(action:action) {
            Image(systemName:"sidebar.left").font(.system(size:13,weight:.medium))
                .frame(width:30,height:26)
                .background(.ultraThinMaterial,in:RoundedRectangle(cornerRadius:7,style:.continuous))
                .overlay(RoundedRectangle(cornerRadius:7,style:.continuous).strokeBorder(Color.primary.opacity(0.12),lineWidth:0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain).flareFocusRing(radius:7)
        .opacity(hover.on ? 1 : 0.45)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced),value:hover.on)
        .help("Show Sidebar")
        .accessibilityLabel("Show Sidebar")
    }
}

/// The sidebar's right edge: dragging it resizes the sidebar (220–380 points) and dragging it far enough left hides it, as in
/// the WebKit app. The size applies when the drag ends, because the window's layout follows it.
private struct ChromiumSidebarResizeHandle: View {
    @ObservedObject var model: ChromiumSidebarModel
    @StateObject private var hover = Flag()
    var body: some View {
        let width = model.snapshot.workspaceLayout?.sidebarWidth ?? AppSettings.defaultSidebarWidth
        // The line stays 3 pt inside the sidebar edge; the invisible hit area is `resizeHitWidth` wide and centred on that edge.
        Color.clear.frame(width:ChromiumWindowMetrics.resizeHitWidth)
            .overlay(alignment:.leading) {
                Rectangle().fill(Color.primary.opacity(model.wantsCollapse ? 0.3 : model.widthResizing ? 0.24 : hover.on ? 0.16 : 0)).frame(width:3)
                    .padding(.leading,ChromiumWindowMetrics.resizeHitInside - 3)
            }
            .offset(x:ChromiumWindowMetrics.resizeHitInside)
            .animation(FlareChrome.disclosure(ChromiumWindowMetrics.reduceMotion),value:hover.on)
            .contentShape(Rectangle())
            .onTapGesture(count:2) { model.send(.setSidebarWidth,width:AppSettings.defaultSidebarWidth) }
            .help("Drag to resize the sidebar. Double-click to reset it.")
            .gesture(DragGesture(minimumDistance:1,coordinateSpace:.global)
                .onChanged { NSCursor.resizeLeftRight.set(); model.dragWidth($0.translation.width) }
                .onEnded { _ in model.endWidthDrag() })
            .onHover { hover.on = $0; ($0 ? NSCursor.resizeLeftRight : NSCursor.arrow).set() }
            .onDisappear { model.widthDraft = nil }
            .accessibilityLabel("Sidebar width")
            .accessibilityValue("\(Int(width)) points")
            .accessibilityAdjustableAction { direction in model.send(.setSidebarWidth,width:width + (direction == .increment ? ChromiumWindowMetrics.resizeKeyStep : -ChromiumWindowMetrics.resizeKeyStep)) }
    }
}

struct ChromiumSidebarRoot: View {
    @ObservedObject var model: ChromiumSidebarModel
    var body: some View {
        Group {
            if model.windowFrame != nil { ChromiumWindowChrome(model:model,frame:model.frameState) }
            else { ChromiumSidebar(model:model) }
        }.overlay { ChromiumToastLayer(model:model,frame:model.frameState) }
        .environment(\.chromiumReorderHaptics,model.snapshot.workspaceLayout?.reorderHaptics ?? false)
    }
}

/// Toasts sit on the page card, centred on the page rather than the whole window, below the page bar.
private struct ChromiumToastLayer: View {
    @ObservedObject var model: ChromiumSidebarModel
    /// Observed for the page's position, which follows the sidebar width.
    @ObservedObject var frame: ChromiumWindowFrame
    var body: some View {
        GeometryReader { geometry in
            let page = model.pageRect(size:geometry.size)
            FeedbackToast(model:model.feedback,topInset:page.minY + 14,interactive:true) { model.toastFrames = $0 }
                .frame(width:page.width,height:geometry.size.height)
                .offset(x:page.minX)
        }.ignoresSafeArea()
    }
}

/// How a row of a page that cannot be opened here (an internal page this window does not offer) reads: dimmed like other disabled
/// controls, without hover or press chrome, and with the reason in its tooltip and its accessibility value.
enum ChromiumUnavailableRow {
    static let opacity: Double = 0.45
    static let value = "Unavailable"
    static func help(title: String) -> String { title.isEmpty ? "This page is not available here" : "\(title) is not available here" }
}

/// A sidebar row. It observes the model only to read the few facts a row shows (its icon, the filter, rename and multi-
/// selection state); the row itself (`ChromiumSidebarRowContent`) compares those values and is redrawn only when its own
/// change: a title change in one tab, a loading flip or an icon arriving no longer redraws every row of the sidebar.
private struct ChromiumSidebarRow: View {
    let page: ChromiumSidebarSnapshot.Page
    let selected: Bool
    /// Not observed: the parent (which observes the model) builds each row with the values it shows, so a row whose values
    /// are unchanged is skipped instead of every row re-running on every change of the model.
    let model: ChromiumSidebarModel
    let directNative: Bool
    let role: String?
    let leftSaved: Bool
    let inSplit: Bool
    let icon: NSImage?
    let highlight: String
    let renaming: Bool
    let chosen: Bool
    let blankWindow: Bool
    init(page: ChromiumSidebarSnapshot.Page, selected: Bool, model: ChromiumSidebarModel, directNative: Bool = false, role: String? = nil,
         leftSaved: Bool = false, inSplit: Bool = false) {
        self.page = page; self.selected = selected; self.model = model; self.directNative = directNative; self.role = role
        self.leftSaved = leftSaved; self.inSplit = inSplit
        icon = model.favicon(page.url)
        highlight = model.sidebarFilter
        renaming = page.record != nil && !directNative && model.renamingTab == page.record
        chosen = !directNative && page.record.map(model.multi.contains) == true
        blankWindow = model.snapshot.isBlank == true
    }
    var body: some View {
        ChromiumSidebarRowContent(page:page,selected:selected,model:model,directNative:directNative,role:role,leftSaved:leftSaved,inSplit:inSplit,
            icon:icon,highlight:highlight,renaming:renaming,chosen:chosen,blankWindow:blankWindow)
            .equatable()
    }
}

private struct ChromiumSidebarRowContent: View, Equatable {
    let page: ChromiumSidebarSnapshot.Page
    let selected: Bool
    /// Not observed: the row's inputs below carry what it shows; the model is used for actions and the child views that
    /// observe it themselves (rename field, split chip, page menu).
    let model: ChromiumSidebarModel
    var directNative = false
    /// "Pinned page" for a row of the pinned tree, else nil; read out with the page's state.
    var role: String? = nil
    /// A pinned page showing something other than its saved address; its icon then returns to it.
    var leftSaved = false
    /// The page is a pane of a split: the row shows a split chip, which also separates the split.
    var inSplit = false
    let icon: NSImage?
    let highlight: String
    let renaming: Bool
    let chosen: Bool
    let blankWindow: Bool
    static func == (a: Self, b: Self) -> Bool {
        a.page == b.page && a.selected == b.selected && a.model === b.model && a.directNative == b.directNative && a.role == b.role
            && a.leftSaved == b.leftSaved && a.inSplit == b.inSplit && a.icon === b.icon && a.highlight == b.highlight
            && a.renaming == b.renaming && a.chosen == b.chosen && a.blankWindow == b.blankWindow
    }
    @StateObject private var hover = ChromiumRowHover()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    /// False for an internal page that is not available: the caller disables the row, and it then drops to the disabled look.
    @Environment(\.isEnabled) private var isEnabled
    private var titleButton: some View {
        Button {
            if let record = page.record, !directNative { if !model.clickRow(record) { model.send(.selectPage,id:page.id,record:record) } }
            else { model.send(.select,id:page.id) }
        } label: {
            SidebarPageLabel(title:page.title.isEmpty ? "New Tab" : page.title,selected:selected,host:page.displayHost,highlight:highlight) {
                if !leftSaved { SidebarPageIcon(host:page.displayHost,image:icon,customIcon:page.customIcon,isLoading:page.loading,blankTab:ChromiumFaviconRules.isBlankTab(page.url),size:SidebarMetrics.rowIcon).accessibilityHidden(true) }
            }
        }.buttonStyle(SidebarPressStyle()).flareFocusRing(radius:SidebarMetrics.rowRadius)
        .opacity(page.unloaded == true ? FlareChrome.unloadedOpacity(scheme) : 1)
    }
    /// Rename for an open tab: the icon stays, the title becomes a text field.
    private func renameField(_ record: UUID) -> some View {
        HStack(spacing:10) {
            SidebarPageIcon(host:page.displayHost,image:icon,customIcon:page.customIcon,isLoading:page.loading,blankTab:ChromiumFaviconRules.isBlankTab(page.url),size:SidebarMetrics.rowIcon).accessibilityHidden(true)
            ChromiumInlineTabName(model:model,record:record)
        }.frame(maxWidth:.infinity,maxHeight:.infinity)
    }
    var body: some View {
        HStack(spacing:0) {
            if leftSaved, let record = page.record {
                Button { model.send(.resetPinnedTab,record:record) } label: {
                    SidebarPageIcon(host:page.displayHost,image:icon,customIcon:page.customIcon,isLoading:page.loading,blankTab:ChromiumFaviconRules.isBlankTab(page.url),size:SidebarMetrics.rowIcon)
                        .overlay(alignment:.bottomTrailing) {
                            Image(systemName:"arrow.uturn.backward.circle.fill").font(.system(size:9,weight:.bold))
                                .foregroundStyle(.secondary).background(Circle().fill(.background)).offset(x:3,y:3)
                        }
                        // The mark stays 16 pt; the target is the 28 pt close slot's size, and the row's leading padding gives it room.
                        .frame(width:SidebarMetrics.closeSlot,height:SidebarMetrics.closeSlot).contentShape(Rectangle())
                }.buttonStyle(SidebarPressStyle()).flareFocusRing(radius:FlareChrome.Radius.control).help("Back to Pinned Page")
                .accessibilityLabel("Back to pinned page").padding(.leading,-6).padding(.trailing,4)
            }
            if renaming, let record = page.record { renameField(record) } else { titleButton }
            if inSplit, !directNative, let record = page.record {
                ChromiumSplitChip(model:model,record:record,title:page.title,rowHovered:hover.on || selected)
            }
            if page.showsMute {
                Button { model.send(.mediaMute,id:page.id) } label: {
                    Image(systemName:page.muted == true ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size:10.5,weight:.semibold)).foregroundStyle(page.playing == true && page.muted != true ? Color.accentColor : Color.secondary)
                        .frame(width:SidebarMetrics.closeSlot,height:SidebarMetrics.closeSlot).contentShape(Rectangle())
                }
                .buttonStyle(SidebarPressStyle())
                .help(page.muted == true ? "Unmute Tab" : "Mute Tab")
                .accessibilityLabel(page.muted == true ? "Unmute \(page.title)" : "Mute \(page.title)")
            }
            // Built only while the row is hovered: hidden, it was a whole button (hover tracker, tooltip) on every row, at zero width.
            if hover.on { CloseTabButton(visible:true,emphasized:selected,help:"Close Tab",reduced:reduced) { close() }.transition(.opacity) }
        }
        .padding(.leading,10).padding(.trailing,5).frame(height:SidebarMetrics.rowHeight)
        .background(SidebarSurface(selected:selected || chosen,hovered:hover.on && isEnabled))
        .overlay {
            // Only the chosen row draws its outline; a zero-opacity stroke was a layer on every row.
            if chosen {
                RoundedRectangle(cornerRadius:SidebarMetrics.rowRadius,style:.continuous)
                    .strokeBorder(Color.primary.opacity(SidebarPalette(scheme:scheme).outline),lineWidth:1).allowsHitTesting(false)
            }
        }
        .opacity(isEnabled ? 1 : ChromiumUnavailableRow.opacity)
        .onHover { hover.on = $0 }
        .sidebarAnimation(FlareMotion.hover,reduced:reduced,value:hover.on)
        .sidebarAnimation(FlareMotion.selection,reduced:reduced,value:selected)
        // Active while renaming too: the tooltip's first appearance rebuilds the row, which must happen with the rename field,
        // not on a later first hover that would tear the field down and cancel the rename.
        .modifier(ChromiumRowTooltip(text:isEnabled ? page.title : ChromiumUnavailableRow.help(title:page.title),active:hover.ever || renaming))
        .accessibilityLabel(page.title.isEmpty ? "New Tab" : page.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityValue([role, inSplit ? "In split view" : nil, page.unloaded == true ? "Unloaded" : nil, isEnabled ? nil : ChromiumUnavailableRow.value].compactMap { $0 }.joined(separator: ", "))
        .accessibilityAction(named:Text("Close Tab")) { close() }
        .contextMenu {
            if let record = page.record, !directNative { ChromiumPageMenu(model:model,record:record,canSave:page.canSave) }
            else if blankWindow, page.canSave { Button("Move to Saved Window") { model.send(.moveToSavedWindow,id:page.id) } }
        }
    }
    private func close() {
        if let record = page.record, !directNative { model.close(record: record) }
        else { model.send(directNative && page.record != nil ? .unload : .close,id:page.id) }
    }
}

/// Marks a row whose page is a pane of a split. At rest it is a quiet split glyph in an accent wash; pointing at the row
/// (or the chip) turns it into the "unsplit" action, which keeps the pages and only separates them (the page menu's
/// "Separate Split (Keep Pages)").
private struct ChromiumSplitChip: View {
    @ObservedObject var model: ChromiumSidebarModel
    let record: UUID
    let title: String
    let rowHovered: Bool
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let active = hover.on
        Button { model.send(.separateSplit,record:record) } label: {
            Image(systemName:active ? "rectangle.split.2x1.slash" : "rectangle.split.2x1")
                .font(.system(size:10.5,weight:.semibold))
                .foregroundStyle(active ? Color.primary : Color.secondary)
                .frame(width:22,height:20)
                .background(RoundedRectangle(cornerRadius:FlareChrome.Radius.chip + 1,style:.continuous)
                    .fill(Color.accentColor.opacity(active ? (scheme == .dark ? 0.30 : 0.22) : (scheme == .dark ? 0.16 : 0.11))))
                .overlay(RoundedRectangle(cornerRadius:FlareChrome.Radius.chip + 1,style:.continuous)
                    .strokeBorder(Color.primary.opacity(active ? FlareChrome.hairline(scheme) : 0),lineWidth:0.5))
                .frame(width:SidebarMetrics.closeSlot,height:SidebarMetrics.closeSlot)
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced:reduced)).flareFocusRing(radius:FlareChrome.Radius.chip + 1)
        .opacity(rowHovered || active ? 1 : 0.8)
        .onHover { hover.on = $0; if $0 { NSCursor.pointingHand.set() } else { NSCursor.arrow.set() } }
        .animation(FlareMotion.hover(reduced),value:active)
        .help("In Split View. Click to separate the split and keep the pages.")
        .accessibilityLabel("Separate split: \(title.isEmpty ? "New Tab" : title)")
    }
}

/// Re-renders its content when a drag starts or ends: the model does not publish the drag session's changes, so a view that
/// reads the session through the model alone keeps what it drew while the drag was still active.
private struct ChromiumWhileDragging<Content: View>: View {
    @ObservedObject var drag: ChromiumSpaceDragSession
    @ViewBuilder let content: (Bool) -> Content
    var body: some View { content(drag.state.active) }
}

/// An empty Favorites slot shown while a tab is dragged into a Space that has no Favorites yet: a faint dashed squircle.
private struct ChromiumFavoriteGhostTile: View {
    var labelled = false
    var body: some View {
        let shape = RoundedRectangle(cornerRadius:SidebarMetrics.tileRadius,style:.continuous)
        ZStack {
            shape.fill(Color.primary.opacity(0.04))
            shape.strokeBorder(Color.primary.opacity(0.22),style:StrokeStyle(lineWidth:1,dash:[4,3]))
        }
        .frame(maxWidth:.infinity).frame(height:SidebarMetrics.tileHeight)
        .accessibilityHidden(!labelled).accessibilityLabel("Drop here to favorite")
    }
}

/// A Space with no Favorites has no tile row to drop on, so dragging a tab shows a strip at the top that favorites it.
private struct ChromiumFavoritesDropStrip: View {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var drag: ChromiumSpaceDragSession
    let workspace: Workspace
    var body: some View {
        if drag.state.active {
            // Four empty squircle slots: where the Favorites row will be.
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:SidebarMetrics.tileSpacing),count:SidebarMetrics.tileColumns),spacing:SidebarMetrics.tileSpacing) {
                ForEach(0..<SidebarMetrics.tileColumns,id:\.self) { i in ChromiumFavoriteGhostTile(labelled:i == 0) }
            }
            .help("Drop here to favorite")
            .modifier(ChromiumRecordDrop(accent:model.spaceAccent,cornerRadius:SidebarMetrics.tileRadius,accepts:{ id in workspace.tabs.contains(where:{$0.id == id && $0.url != nil}) || model.carriesForeign(id) }) {
                if model.carriesForeign($0) { _ = model.dropAcrossSpaces($0,into:workspace.id,placement:.favoritesEnd); return }
                let group = model.dragGroup(for:$0)
                if group.count > 1 { model.send(.favoritePages,records:group) } else { model.send(.favoritePage,record:$0) }
            })
            .accessibilityLabel("Drop a tab here to favorite it")
            .transition(.opacity)
        }
    }
}

private struct ChromiumWorkspaceContent: View {
    @ObservedObject var model: ChromiumSidebarModel
    let layout: ChromiumSidebarLayout
    private var workspace: Workspace { layout.workspace }
    /// The sidebar search's matches; nil shows every row.
    private var filter: ChromiumSidebarFilter.Plan? { model.sidebarFilterPlan }
    private var shownFavorites: [SavedPage] { filter.map { plan in workspace.favorites.filter { plan.favorites.contains($0.id) } } ?? workspace.favorites }
    private var shownPinRows: [PinRow] { filter?.pinned ?? workspace.pinTree.rows() }
    private var shownTabIDs: [UUID] { filter?.tabs ?? workspace.tabs.map(\.id) }
    var body: some View {
        // Looked up once per pass: each row used to rebuild the topic list, search the tabs and flatten the pin tree.
        let lookup = ChromiumWorkspaceLookup(workspace)
        VStack(spacing:workspace.favorites.isEmpty ? 8 : 2) {
        if workspace.favorites.isEmpty { ChromiumFavoritesDropStrip(model:model,drag:model.spaceDrag,workspace:workspace) }
        if !shownFavorites.isEmpty {
        ChromiumWhileDragging(drag:model.spaceDrag) { _ in
            // The row fills the sidebar, so two Favorites are half-width tiles and three are thirds (up to four per row).
            // A drag doesn't add a slot: that resized every tile mid-drag. The row's drop highlight shows where it lands.
            LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:SidebarMetrics.tileSpacing),count:SidebarMetrics.favoriteColumns(shownFavorites.count)),spacing:SidebarMetrics.tileSpacing) {
                ForEach(shownFavorites) { page in
                    let tint = SiteIconTint.color(model.favicon(model.livePage(page.id)?.url ?? page.url))
                    SidebarFavoriteButton(selected:workspace.selectedID == page.id,title:page.displayTitle,tint:tint,select:{ model.send(.selectPage,record:page.id) }) {
                        SidebarPageIcon(host:model.livePage(page.id)?.displayHost ?? URL(string:page.url)?.host,image:model.favicon(model.livePage(page.id)?.url ?? page.url),customIcon:page.customIcon,
                            isLoading:model.livePage(page.id)?.loading ?? false,size:SidebarMetrics.tileIcon)
                    }.flareFocusRing(radius:SidebarMetrics.tileRadius)
                    .contextMenu { ChromiumPageMenu(model:model,record:page.id,canSave:true) }
                    .modifier(ChromiumSpaceDragRow(session:model.spaceDrag,id:page.id,shown:workspace.id,folds:false))
                    .draggable(model.spaceDragToken(page.id))
                    // A tab dropped on a Favorite joins the Favorites beside it. It used to open the two pages in Split
                    // View, which surprised everyone adding a second Favorite; Split View stays on tab rows.
                    .modifier(ChromiumRowDrop(model:model,record:page.id,height:SidebarMetrics.tileHeight,accepts:{ workspace.selectableIDs.contains($0) }) { moved in
                        model.drop(moved,on:page.id,intent:.after,copy:false)
                    })
                }
            }
            .modifier(ChromiumRecordDrop(accent:model.spaceAccent,cornerRadius:SidebarMetrics.rowRadius,accepts:{ id in workspace.tabs.contains(where:{$0.id == id && $0.url != nil}) || model.carriesForeign(id) }) {
                if model.carriesForeign($0) { _ = model.dropAcrossSpaces($0,into:workspace.id,placement:.favoritesEnd); return }
                let group = model.dragGroup(for:$0)
                if group.count > 1 { model.send(.favoritePages,records:group) } else { model.send(.favoritePage,record:$0) }
            })
                }
        }
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(spacing:SidebarMetrics.rowSpacing) {
                // Order: Favorites, pinned rows and folders, divider, New Tab, tabs. Pages from another Space dropped on the pinned rows go to the end of the pinned area.
                VStack(spacing:SidebarMetrics.rowSpacing) {
                ForEach(SidebarPinSegment.segments(shownPinRows)) { segment in
                    if segment.card {
                        // A folder and its pages sit on one rounded card .
                        VStack(spacing:SidebarMetrics.rowSpacing) {
                            ForEach(segment.rows) { row in pinRow(row,inCard:true) }
                        }
                        .padding(4)
                        .background(RoundedRectangle(cornerRadius:SidebarMetrics.rowRadius + 4,style:.continuous).fill(Color.primary.opacity(0.05)))
                        .overlay(RoundedRectangle(cornerRadius:SidebarMetrics.rowRadius + 4,style:.continuous).strokeBorder(Color.primary.opacity(0.06),lineWidth:0.5))
                        .padding(.vertical,2)
                        .transition(.opacity.combined(with:.move(edge:.top)))
                    } else {
                        ForEach(segment.rows) { row in pinRow(row,inCard:false) }
                    }
                }
                }.modifier(ChromiumSpaceAreaDrop(model:model) { .pinnedEnd })
                // Pages from another Space dropped on the divider or the New Tab row go to the top of today's tabs.
                if filter == nil, let divider = todayDivider { ChromiumTodayDivider(model:model,layout:layout,state:divider).modifier(ChromiumSpaceAreaDrop(model:model) { .todayTop(workspace) }) }
                SidebarNewTabButton(selected:model.newTabRowSelected,help:"New Tab (⌘T)") { model.send(.new) }.modifier(ChromiumSpaceAreaDrop(model:model) { .todayTop(workspace) })
                if let filter, filter.isEmpty {
                    Text(ChromiumSidebarHeaderRule.noMatches).font(.system(size:12)).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12).padding(.top,2)
                        .accessibilityLabel(ChromiumSidebarHeaderRule.noMatches)
                } else if filter == nil, ChromiumEmptySpace.shows(pinned:workspace.pinTree.isEmpty ? 0 : 1,tabs:workspace.tabs.count,extra:extraViews(lookup).count) {
                    Text(ChromiumEmptySpace.hint).font(.system(size:12)).foregroundStyle(.secondary)
                        .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,12).padding(.top,2)
                        .accessibilityLabel(ChromiumEmptySpace.hint)
                }
                ForEach(ChromiumSplitPlan.rows(tabs:shownTabIDs,groups:layout.splitGroups)) { row in
                    // A topic's heading sits above its first tab, as in the WebKit sidebar.
                    if let heading = lookup.heading(row.ids) {
                        Text(heading).font(.system(size:11,weight:.semibold)).foregroundStyle(.secondary)
                            .frame(maxWidth:.infinity,alignment:.leading)
                            .padding(.horizontal,12).padding(.top,10).padding(.bottom,3)
                            .accessibilityAddTraits(.isHeader)
                    }
                    tabRow(row, lookup).transition(.opacity.combined(with:.scale(scale:0.98,anchor:.top)))
                }
                ForEach(filter == nil ? extraViews(lookup) : []) { page in
                    ChromiumSidebarRow(page:page,selected:page.id == model.snapshot.selected,model:model,directNative:true)
                }
            }.padding(.vertical,6)
            .animation(FlareChrome.disclosure(ChromiumWindowMetrics.reduceMotion),value:lookup.pinRowCount)
            .animation(ChromiumWindowMetrics.reduceMotion ? nil : ChromiumSidebarMotion.list,value:layout.splitGroups)
        }.sidebarScrollEdges().accessibilityLabel("\(workspace.name) tabs")
        // The empty part of the list (rows keep their own menus, which win where they are).
        .contextMenu { ChromiumSpaceAreaMenu(model:model,layout:layout) }
        .onChange(of:model.revealRequest) { _ in
            guard let selected = workspace.selectedID else { return }
            withAnimation(ChromiumWindowMetrics.reduceMotion ? nil : ChromiumSidebarMotion.list) { proxy.scrollTo(selected,anchor:.center) }
        }
        }
        }
    }
    @ViewBuilder private func pinRow(_ row: PinRow, inCard: Bool) -> some View {
                    Group {
                        switch row.node {
                        case .page(let page): recordRow(page.id,title:page.displayTitle,url:page.url,leftSaved:model.hasLeftSavedPage(page.id,saved:page.url),customIcon:page.customIcon,role:"Pinned page")
                            .draggable(model.spaceDragToken(page.id)) { ChromiumSpaceDragPreview(title:page.displayTitle,icon:model.favicon(model.livePage(page.id)?.url ?? page.url)) }
                            .modifier(ChromiumRowDrop(model:model,record:page.id,accepts:{ workspace.selectableIDs.contains($0) || workspace.pinTree.node($0) != nil }) { moved in
                                model.multi.clear()
                                model.send(.splitPage,record:moved,name:"right",anchor:page.id)
                            })
                        case .folder(let folder):
                            ChromiumFolderRow(model:model,folder:folder,enabled:layout.folderPreviews,inCard:inCard)
                            .accessibilityLabel(SidebarFolderCard.spoken(folder)).accessibilityValue(folder.collapsed ? "Collapsed" : "Expanded").accessibilityHint("Opens or closes the folder")
                            .contextMenu {
                                Button("Rename Folder…") { model.editFolder(folder) }
                                Button("Delete Folder (Keep Pages)") { model.send(.deleteFolder,name:"keep",folder:folder.id) }
                                Button("Delete Folder and Archive Pages") { model.send(.deleteFolder,name:"close",folder:folder.id) }
                            }
                            .modifier(ChromiumSpaceDragRow(session:model.spaceDrag,id:folder.id,shown:workspace.id))
                            .draggable(model.spaceDragToken(folder.id))
                            .modifier(ChromiumRowDrop(model:model,record:folder.id,folder:true,accepts:{ workspace.selectableIDs.contains($0) || workspace.pinTree.node($0) != nil }))
                        }
                    }.padding(.leading,CGFloat(max(0,row.depth - (inCard ? 1 : 0)) * 14))
                    .transition(.opacity.combined(with:.move(edge:.top)))
    }
    private var todayDivider: ChromiumTodayDivider.Plan? {
        ChromiumTodayDivider.state(pinned:workspace.pinTree.isEmpty ? 0 : 1,tabs:workspace.tabs.count,canUndoTidy:layout.canUndoTidy)
    }
    @ViewBuilder private func tabRow(_ row: ChromiumTabRow, _ lookup: ChromiumWorkspaceLookup) -> some View {
        switch row {
        case .split(let members):
            ChromiumSplitPill(model:model,layout:layout,members:members)
        case .tab(let id):
            if let page = lookup.tabs[id] {
                recordRow(page.id,title:ChromiumTabRename.shownTitle(custom:page.customTitle,live:model.livePage(page.id)?.title,stored:page.title),url:page.url)
                    .modifier(ChromiumTabReorder(model:model,record:page.id,selectable:lookup.selectable))
            }
        }
    }
    private func recordRow(_ id:UUID,title:String,url:String?,leftSaved:Bool = false,customIcon:String? = nil,role:String? = nil) -> some View {
        let live = model.livePage(id)
        let page = ChromiumSidebarSnapshot.Page(id:live?.id ?? 0,title:title,displayHost:live?.displayHost ?? URL(string:url ?? "")?.host ?? "",
            url:ChromiumFaviconRules.rowAddress(live:live?.url,saved:url),loading:live?.loading ?? false,canSave:live?.canSave ?? (url != nil),record:id,workspace:workspace.id,playing:live?.playing,muted:live?.muted,customIcon:customIcon,unloaded:live == nil && url != nil)
        return ChromiumSidebarRow(page:page,selected:workspace.selectedID == id,model:model,role:role,leftSaved:leftSaved,inSplit:layout.splitTabs.contains(id))
            .modifier(ChromiumSpaceDragRow(session:model.spaceDrag,id:id,shown:workspace.id))
            .id(id)
    }
    private func extraViews(_ lookup: ChromiumWorkspaceLookup) -> [ChromiumSidebarSnapshot.Page] {
        model.snapshot.pages.filter { page in
            guard let record = page.record else { return true }
            guard lookup.selectable.contains(record) else { return page.workspace == nil }
            return model.livePage(record)?.id != page.id
        }
    }
}

/// One pass's lookups over a Space for the sidebar list: tabs by identity, the selectable pages, the topic headings by their
/// first tab, and the pin row count.
struct ChromiumWorkspaceLookup {
    let tabs: [UUID: TabRecord]
    let selectable: Set<UUID>
    let pinRowCount: Int
    private let headings: [UUID: (order: Int, label: String)]
    init(_ workspace: Workspace) {
        tabs = Dictionary(workspace.tabs.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        selectable = Set(workspace.selectableIDs)
        pinRowCount = workspace.pinTree.rows().count
        var headings: [UUID: (order: Int, label: String)] = [:]
        for (order, topic) in workspace.visibleTopics.enumerated() {
            if let first = topic.ids.first, headings[first] == nil { headings[first] = (order, topic.label) }
        }
        self.headings = headings
    }
    /// The heading shown above a row: the first topic (in topic order) whose first tab is in the row.
    func heading(_ ids: [UUID]) -> String? {
        ids.compactMap { headings[$0] }.min { $0.order < $1.order }?.label
    }
}

/// What a Space with no pinned pages and no tabs says under its New Tab row, so a blank list reads as empty and not as broken.
enum ChromiumEmptySpace {
    static let hint = "Drop a tab here or press ⌘T"
    static func shows(pinned: Int, tabs: Int, extra: Int) -> Bool { pinned == 0 && tabs == 0 && extra == 0 }
}

/// The line between pinned pages and today's tabs, with Tidy and Clear at its right. Tidy groups today's
/// tabs (Undo restores the order while the layout allows it); Clear archives today's tabs, keeping pins and Favorites.
struct ChromiumTodayDivider: View {
    enum Tidy: Equatable { case tidy, undo }
    /// Tidy (or Undo) and Clear are always drawn beside each other with a hairline between them; an action
    /// with nothing to act on stays visible but disabled, and its tooltip says why.
    struct Plan: Equatable {
        var tidy: Tidy
        var canTidy: Bool
        var canClear: Bool
    }
    /// Shown when the Space has pinned pages or today's tabs (or an Undo to offer). Tidy needs two tabs to order; Clear one.
    static func state(pinned: Int, tabs: Int, canUndoTidy: Bool) -> Plan? {
        guard pinned > 0 || tabs > 0 || canUndoTidy else { return nil }
        return Plan(tidy: canUndoTidy ? .undo : .tidy, canTidy: canUndoTidy || tabs > 1, canClear: tabs > 0)
    }
    /// The Tidy button's tooltip: what it will do, or why it cannot. Tidy groups by website without a local model.
    static func tidyHelp(_ plan: Plan, byTopic: Bool) -> String {
        if plan.tidy == .undo { return "Restore the order from before tidying" }
        guard plan.canTidy else { return "Tidy Tabs needs two or more of today's tabs" }
        return byTopic ? "Tidy Tabs: group today's tabs by topic with your local model, or by website if it is unavailable"
            : "Tidy Tabs: group today's tabs by website (Settings, Powerups: Group by topic uses your local model)"
    }
    /// The visible words of the two actions. They are also the accessibility labels (so Voice Control can say what it sees); the
    /// fuller tooltip sentence is the accessibility hint.
    static func tidyLabel(_ plan: Plan) -> String { plan.tidy == .undo ? "Undo" : "Tidy" }
    static let clearLabel = "Clear Today"
    /// The divider fades to this at rest; a disabled action dims to `disabledOpacity` inside that, so the pair never falls below ~0.4.
    static let idleOpacity: Double = 0.75
    static let disabledOpacity: Double = 0.55
    static func clearHelp(_ plan: Plan) -> String {
        plan.canClear ? "Clear Today's Tabs: archives today's unpinned tabs. Pinned pages and Favorites stay." : "No tabs today to clear"
    }

    @ObservedObject var model: ChromiumSidebarModel
    let layout: ChromiumSidebarLayout
    let state: Plan
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let space = layout.workspace.id
        HStack(spacing: 6) {
            Rectangle().fill(Color.primary.opacity(FlareChrome.divider(scheme))).frame(height: 0.5).accessibilityHidden(true)
            if layout.tidyEnabled {
                let undo = state.tidy == .undo
                action(Self.tidyLabel(state), symbol: undo ? "arrow.uturn.backward" : "wand.and.stars",
                       help: Self.tidyHelp(state, byTopic: layout.tidyByTopic), enabled: state.canTidy) {
                    model.send(undo ? .undoTidy : .tidyTabs, workspace: space)
                }
                Rectangle().fill(Color.primary.opacity(FlareChrome.divider(scheme))).frame(width: 0.5, height: 10).accessibilityHidden(true)
            }
            action(Self.clearLabel, symbol: "arrow.down", help: Self.clearHelp(state), enabled: state.canClear) {
                model.send(.clearToday, workspace: space)
            }
        }
        .padding(.leading, 6).padding(.trailing, 4).frame(height: ChromiumWindowMetrics.minTarget).padding(.vertical, 1)
        .opacity(hover.on ? 1 : Self.idleOpacity)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .animation(reduced ? nil : ChromiumSidebarMotion.list, value: state)
    }
    private func action(_ title: String, symbol: String, help: String, enabled: Bool, perform: @escaping () -> Void) -> some View {
        Button(action: perform) {
            HStack(spacing: 3) {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .semibold))
                Text(title).font(.system(size: 11, weight: .semibold)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            }
            .fixedSize(horizontal: true, vertical: false)
            .foregroundStyle(.secondary).opacity(enabled ? 1 : Self.disabledOpacity).padding(.horizontal, 4).frame(height: ChromiumWindowMetrics.minTarget).contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced)).flareFocusRing(radius: FlareChrome.Radius.control).disabled(!enabled).help(help)
        .accessibilityLabel(title).accessibilityHint(help)
        .transition(.opacity)
    }
}

/// A pinned folder's row. Resting on a collapsed folder opens a preview of its pages (WebKit's `FolderPreview`);
/// choosing one opens it and the folder stays collapsed.
private struct ChromiumFolderRow: View {
    @ObservedObject var model: ChromiumSidebarModel
    let folder: PinFolder
    let enabled: Bool
    var inCard = false
    @StateObject private var hover = Flag()
    @StateObject private var preview = Flag()
    var body: some View {
        Button { preview.on = false; model.send(.toggleFolder,folder:folder.id) } label: {
            SidebarFolderCardLabel(folder:folder,hovered:hover.on,inCard:inCard).frame(height:SidebarMetrics.rowHeight)
                .contentShape(Rectangle())
        }.buttonStyle(SidebarPressStyle()).flareFocusRing(radius:SidebarMetrics.rowRadius).foregroundStyle(Color.primary.opacity(0.78))
        // The name stands in as the tooltip, so a truncated name can be read.
        .help(folder.name)
        .onHover { hover.on = $0 }
        .task(id: hover.on) {
            guard hover.on, ChromiumFolderPreview(folder,enabled:enabled) != nil else { return }
            try? await Task.sleep(nanoseconds:ChromiumFolderPreview.delay)
            guard !Task.isCancelled, hover.on else { return }
            preview.on = true
        }
        .popover(isPresented:Binding(get:{ preview.on },set:{ preview.on = $0 }),arrowEdge:.trailing) {
            if let content = ChromiumFolderPreview(folder,enabled:enabled) {
                VStack(alignment:.leading,spacing:2) {
                    Text(folder.name).font(SidebarMetrics.font(-3,weight:.semibold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).padding(.horizontal,8).padding(.bottom,4)
                    ForEach(content.pages) { page in
                        Button { preview.on = false; model.send(.selectPage,record:page.id) } label: {
                            HStack(spacing:8) {
                                SidebarPageIcon(host:URL(string:page.url)?.host,image:model.favicon(page.url),customIcon:page.customIcon,isLoading:false,size:16)
                                Text(page.displayTitle).font(.system(size:12.5)).lineLimit(1)
                                Spacer(minLength:0)
                            }.padding(.horizontal,8).padding(.vertical,5).contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                    if content.more > 0 {
                        Text("\(content.more) more").font(.system(size:11)).foregroundStyle(.secondary).padding(.horizontal,8).padding(.top,2)
                    }
                }.padding(10).frame(width:260)
            }
        }
    }
}

/// A sidebar row as a drag source and a drop target, with the WebKit app's rules: the thin edges reorder, the center
/// of a tab splits, a folder's center drops into it, and holding Option copies the page instead of moving it. Uses
/// `dropDestination`: an `onDrop` delegate on a drag source stops the drag from starting on macOS.
struct ChromiumRowDrop: ViewModifier {
    /// Not observed: read when dropping and while targeted (the accent); its own state redraws the outline.
    let model: ChromiumSidebarModel
    let record: UUID
    var height: CGFloat = SidebarMetrics.rowHeight
    var folder = false
    var cornerRadius: CGFloat = SidebarMetrics.rowRadius
    /// Whether a dragged id is a page (or pinned folder) this row may take at all.
    let accepts: (UUID) -> Bool
    /// What the center of the row does with a dragged page; nil leaves the center as a reorder before this row.
    var split: ((UUID) -> Void)? = nil
    @StateObject private var targeted = Flag()
    /// Set while the targeting drag comes from another Space: the row opens a gap above itself instead of outlining.
    @StateObject private var foreign = Flag()
    @Environment(\.chromiumReorderHaptics) private var haptics
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        let gap = targeted.on && foreign.on ? ChromiumSpaceDragMetrics.gap : 0
        content
            .padding(.top, gap)
            .animation(ChromiumSpaceDragMetrics.gapMotion(reduced), value: gap)
            .dropDestination(for: String.self) { items, point in
                targeted.on = false
                foreign.on = false
                if items.count == 1, let moved = UUID(uuidString: items[0]), model.carriesForeign(moved) { return dropFromSpace(moved, y: point.y) }
                let copy = NSEvent.modifierFlags.contains(.option)
                guard items.count == 1, let moved = UUID(uuidString: items[0]), copy || moved != record, accepts(moved),
                      let action = SidebarDropAction.at(y: point.y, height: height, folder: folder, copy: copy, sourceIsFolder: model.isFolder(moved)) else { return false }
                switch action {
                case .split:
                    if let split { split(moved) } else { model.drop(moved, on: record, intent: .before, copy: copy) }
                case .place(let intent):
                    model.drop(moved, on: record, intent: intent, copy: copy)
                }
                return true
            } isTargeted: {
                targeted.on = $0
                foreign.on = $0 && model.spaceDrag.state.isForeign(shown: model.snapshot.workspaceLayout?.workspace.id)
                if $0 && haptics { SoundEffects.reorderTap() }
            }
            .overlay(alignment: .top) {
                if targeted.on && foreign.on {
                    Capsule().fill(model.spaceAccent).frame(height: 2).padding(.horizontal, 8).padding(.top, ChromiumSpaceDragMetrics.gap / 2 - 1).allowsHitTesting(false)
                } else if targeted.on {
                    RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(model.spaceAccent, lineWidth: 1.5).allowsHitTesting(false)
                }
            }
    }
    /// A page from another Space dropped on this row: it lands before or after the row (into a folder's middle).
    private func dropFromSpace(_ moved: UUID, y: CGFloat) -> Bool {
        guard let workspace = model.snapshot.workspaceLayout?.workspace,
              let intent = ChromiumSpacePlacement.intent(y: y, height: height, gap: ChromiumSpaceDragMetrics.gap, folder: folder),
              let placement = ChromiumSpacePlacement.at(row: record, intent: intent, in: workspace) else { return false }
        return model.dropAcrossSpaces(moved, into: workspace.id, placement: placement)
    }
}

/// An open tab row: draggable, and a drop target through `ChromiumRowDrop`.
private struct ChromiumTabReorder: ViewModifier {
    /// Not observed (see `ChromiumSidebarRow`); the model is read for actions and the drag preview only.
    let model: ChromiumSidebarModel
    let record: UUID
    /// The pages of this Space a dragged id may be; pinned pages and Favorites dropped here become open tabs. A set, not a
    /// closure, so an unchanged row compares equal and is skipped.
    let selectable: Set<UUID>
    private func saved(_ id: UUID) -> Bool { selectable.contains(id) }
    func body(content: Content) -> some View {
        content
            .draggable(model.spaceDragToken(record)) {
                ChromiumSpaceDragPreview(title: model.spaceDragTitle(record), icon: model.favicon(model.livePage(record)?.url))
            }
            .modifier(ChromiumRowDrop(model: model, record: record, accepts: saved) { moved in
                model.multi.clear()
                model.send(.splitPage, record: moved, name: "right", anchor: record)
            })
    }
}

/// Whether a drag entering a sidebar row taps the trackpad (Flare's reorder haptics setting).
private struct ChromiumReorderHapticsKey: EnvironmentKey { static let defaultValue = false }
private extension EnvironmentValues {
    var chromiumReorderHaptics: Bool {
        get { self[ChromiumReorderHapticsKey.self] }
        set { self[ChromiumReorderHapticsKey.self] = newValue }
    }
}

/// A drop target for a dragged open tab: outlines while targeted and refuses records it does not accept.
private struct ChromiumRecordDrop: ViewModifier {
    /// The shown Space's accent, the same one the cross-Space drop targets use.
    let accent: Color
    let cornerRadius: CGFloat
    let accepts: (UUID) -> Bool
    let perform: (UUID) -> Void
    @StateObject private var targeted = Flag()
    @Environment(\.chromiumReorderHaptics) private var haptics
    func body(content: Content) -> some View {
        content
            .dropDestination(for: String.self) { items, _ in
                targeted.on = false
                guard items.count == 1, let id = UUID(uuidString: items[0]), accepts(id) else { return false }
                perform(id)
                return true
            } isTargeted: { targeted.on = $0; if $0 && haptics { SoundEffects.reorderTap() } }
            .overlay {
                if targeted.on { RoundedRectangle(cornerRadius: cornerRadius).strokeBorder(accent, lineWidth: 1.5).allowsHitTesting(false) }
            }
    }
}

private struct ChromiumPageMenu: View {
    @ObservedObject var model:ChromiumSidebarModel
    let record:UUID
    let canSave:Bool
    /// The per-tab icon choice: common emoji, any other emoji through the editor, or the site's own icon.
    @ViewBuilder func iconMenu(_ saved: SavedPage, record: UUID) -> some View {
        Menu("Icon") {
            ForEach(TabIconChoice.valid,id:\.self) { emoji in
                Button { model.send(.setPageIcon,record:record,name:emoji) } label: {
                    Text(saved.customIcon == emoji ? "✓ \(emoji)" : emoji)
                }
            }
            Divider()
            Button("Other…") { model.editIcon(saved) }
            if saved.customIcon != nil { Button("Use Site Icon") { model.send(.setPageIcon,record:record,name:"") } }
        }
    }
    var body:some View {
        if let layout = model.snapshot.workspaceLayout, model.multi.count > 1, model.multi.contains(record) {
            let count = model.multi.count
            let others = layout.spaces.filter { $0.id != layout.workspace.id }
            Button("Pin \(count) Tabs") { model.actOnChosen(.pinPages) }
                .disabled(model.multi.chosen.contains { id in layout.workspace.tabs.contains { $0.id == id && $0.url == nil } })
            Button("Add \(count) Tabs to Favorites") { model.actOnChosen(.favoritePages) }
                .disabled(model.multi.chosen.contains { id in layout.workspace.tabs.contains { $0.id == id && $0.url == nil } })
            Menu("Move \(count) Tabs to Space") {
                ForEach(others) { space in Button(space.name) { model.actOnChosen(.movePages,workspace:space.id) } }
            }.disabled(others.isEmpty)
            Button("Open \(count) Tabs in Split View") { model.actOnChosen(.splitPages) }
                .disabled(!layout.canSplit(model.multi.chosen))
            Divider()
            Button("Close \(count) Tabs") { model.closeChosen() }
            Button("Deselect") { model.multi.clear() }
        } else if let layout = model.snapshot.workspaceLayout {
            let workspace = layout.workspace
            if let saved = workspace.favorites.first(where:{$0.id == record}) {
                Button("Remove from Favorites") { model.send(.unfavoritePage,record:record) }
                Button("Rename…") { model.editPage(saved) }
                iconMenu(saved,record:record)
            } else if let saved = workspace.pinnedPages.first(where:{$0.id == record}) {
                Button("Unpin Tab") { model.send(.unpinPage,record:record) }
                Button("Rename…") { model.editPage(saved) }
                iconMenu(saved,record:record)
                Button("Add to Favorites") { model.send(.favoritePage,record:record) }.disabled(!canSave)
            } else {
                Button("Pin Tab") { model.send(.pinPage,record:record) }.disabled(!canSave)
                Button("Add to Favorites") { model.send(.favoritePage,record:record) }.disabled(!canSave)
                if workspace.tabs.contains(where:{$0.id == record}) { Button("Rename…") { model.beginTabRename(record) } }
            }
            Divider()
            Button("Copy URL") { model.copyAddress(of:record) }.disabled(model.address(of:record) == nil)
            Button("Duplicate") { model.duplicate(record) }.disabled(model.address(of:record) == nil)
            Button("Open in New Window") { model.openInNewWindow(record) }.disabled(!model.canOpenInNewWindow(record))
            Menu("Move to Space") {
                ForEach(layout.spaces.filter {$0.id != workspace.id}) { space in
                    Button(space.name) { model.send(.movePage,record:record,workspace:space.id) }
                }
            }.disabled(layout.spaces.count < 2)
            if let target = workspace.selectedID, target != record,
               workspace.selectableIDs.contains(target) {
                Menu("Split with Selected Page") {
                    Button("Add Right Split") { model.send(.splitPage, record: record, name: "right", anchor: target) }
                    Button("Add Left Split") { model.send(.splitPage, record: record, name: "left", anchor: target) }
                    Button("Add Top Split") { model.send(.splitPage, record: record, name: "top", anchor: target) }
                    Button("Add Bottom Split") { model.send(.splitPage, record: record, name: "bottom", anchor: target) }
                }
            }
            // Pages of other Spaces are found in the command bar, which lists them when the text says "split".
            if workspace.selectedID == record, layout.offersCrossSpaceSplit {
                Button("Split with Page from Another Space…") { model.openPalette("split ") }
            }
            if layout.hasSplit, workspace.selectedID == record {
                Button(layout.splitExpanded ? "Restore Split" : "Expand Current Split") { model.send(.toggleSplitExpansion) }
            }
            if layout.splitTabs.contains(record) { Button("Separate Split (Keep Pages)") { model.send(.separateSplit,record:record) } }
            Divider()
            // An ordinary tab goes to the Archive when closed; a pinned page or Favorite only unloads.
            if workspace.tabs.contains(where:{$0.id == record}) { Button("Archive Tab") { model.close(record: record) } }
            else { Button("Close Tab") { model.close(record: record) } }
        }
    }
}

/// A row's web address for Copy URL and Duplicate: the live page's when it is on the web, else the saved one; nil for a blank
/// tab.
enum ChromiumRowAddress {
    static func address(live: String?, workspace: Workspace?, record: UUID) -> String? {
        func web(_ text: String?) -> String? {
            guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), let url = URL(string: text),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https", url.host != nil else { return nil }
            return text
        }
        if let live = web(live) { return live }
        guard let workspace else { return nil }
        if let tab = workspace.tabs.first(where: { $0.id == record }) { return web(tab.url) }
        if let saved = (workspace.pinnedPages + workspace.favorites).first(where: { $0.id == record }) { return web(saved.url) }
        return nil
    }
}

/// A theme being edited in the theme panel, for one Space, drawn before it is saved.
struct ChromiumThemePreview: Equatable {
    var workspace: UUID
    /// Nil draws the app default (the designer's "Use app default").
    var theme: WorkspaceTheme?
    /// What the window drew for the Space when the preview began, used for the app default.
    var fallback: WorkspaceTheme?
}

enum ChromiumThemePreviewRule {
    /// The preview wins only while its Space is the one shown; other Spaces, and every other window, draw what is saved.
    static func drawn(saved: WorkspaceTheme?, shown: UUID?, preview: ChromiumThemePreview?) -> WorkspaceTheme? {
        guard let preview, preview.workspace == shown else { return saved }
        return preview.theme ?? preview.fallback ?? saved
    }
    static func apply(_ change: ChromiumThemePreviewChange, workspace: UUID, to current: ChromiumThemePreview?, fallback: WorkspaceTheme? = nil) -> ChromiumThemePreview? {
        switch change {
        case .clear: return current?.workspace == workspace ? nil : current
        case .show(let theme): return ChromiumThemePreview(workspace: workspace, theme: theme, fallback: current?.workspace == workspace ? current?.fallback : fallback)
        }
    }
    /// Sends a preview change to the sidebar of `window` (Flare's own window, or the window its sidebar panel is attached to).
    @MainActor static func send(_ change: ChromiumThemePreviewChange, workspace: UUID, window: NSWindow) {
        func hosts(in view: NSView) -> [ChromiumSidebarHost] { ((view as? ChromiumSidebarHost).map { [$0] } ?? []) + view.subviews.flatMap(hosts(in:)) }
        let roots = ([window] + (window.childWindows ?? [])).compactMap { $0.contentView?.superview ?? $0.contentView }
        for host in roots.flatMap(hosts(in:)) { host.model.applyThemePreview(change, workspace: workspace) }
    }
}

/// Which mouse-downs open a context menu: a right-click, or a Control-click (as AppKit and Chromium treat it).
enum ChromiumContextClick {
    static func opensMenu(type: NSEvent.EventType, modifiers: NSEvent.ModifierFlags) -> Bool {
        let flags = modifiers.intersection(.deviceIndependentFlagsMask)
        return type == .rightMouseDown || (type == .leftMouseDown && flags.contains(.control) && !flags.contains(.command))
    }
}

final class ChromiumSidebarHost: PanelHostingView<ChromiumSidebarRoot> {
    let model: ChromiumSidebarModel
    init(context: AnyObject, action: @escaping FlareSidebarAction) {
        model = ChromiumSidebarModel(context:context,action:action)
        super.init(rootView:ChromiumSidebarRoot(model:model))
        identifier = NSUserInterfaceItemIdentifier("flare-swiftui-sidebar")
        model.peekTopSource = { [weak self] in
            guard let self, let window = self.window else { return ChromiumWindowMetrics.peekPadding }
            let full = window.styleMask.contains(.fullScreen)
            return self.model.peekTop(fullScreen:full,band:full ? ChromiumTopStripRule.windowBand(window,menuBar:0) : 0)
        }
    }
    /// In Flare's own window the page area belongs to Chromium's view underneath.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if let sidebar = model.windowFrame, !model.paletteOpen {
            let local = convert(point,from:superview)
            let y = isFlipped ? local.y : bounds.height - local.y
            let point = CGPoint(x:local.x,y:y)
            // The button that brings the sidebar back sits over the page in full screen.
            if model.immersive && model.nearCorner && ChromiumWindowMetrics.cornerButton.contains(point) { return super.hitTest(point) }
            if model.peek && sidebar == 0 && ChromiumWindowMetrics.peekRegion(width:model.peekWidth).contains(point) { return super.hitTest(point) }
            if model.find.isVisible && model.findFrame.contains(point) { return super.hitTest(point) }
            if ChromiumWindowMetrics.resizeHitRect(sidebar:CGFloat(sidebar),height:bounds.height)?.contains(point) == true,
               model.snapshot.workspaceLayout != nil, !model.coversPage { return super.hitTest(point) }
            if model.toastFrames.contains(where: { $0.contains(point) }) { return super.hitTest(point) }
            // The Create a Space cover is drawn over the page: the page under it gets no clicks.
            if model.pageRect(size:bounds.size).contains(point) && !model.coversPage { return nil }
        }
        return super.hitTest(point)
    }
    /// Context menus for the sidebar's own controls. Flare's frame lives in the window's frame view, beside Chromium's content
    /// view, and Chromium's window decides where a right-click (or a Control-click) goes before AppKit hit-tests: it hands
    /// clicks its own views do not claim to its content view, and AppKit's own path can stop at a platform subview that has
    /// no menu. So the host pops the menu SwiftUI built for the clicked control itself, before the window routes the event.
    /// Clicks over the page (where `hitTest` returns nil), text fields and controls without a menu pass through unchanged.
    private var menuMonitor: Any?
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let menuMonitor { NSEvent.removeMonitor(menuMonitor); self.menuMonitor = nil }
        guard window != nil else { return }
        menuMonitor = NSEvent.addLocalMonitorForEvents(matching:[.rightMouseDown,.leftMouseDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.contextClick(event) ?? event }
        }
    }
    private func contextClick(_ event: NSEvent) -> NSEvent? {
        guard ChromiumContextClick.opensMenu(type:event.type,modifiers:event.modifierFlags), let window, event.window === window, let superview else { return event }
        guard let hit = hitTest(superview.convert(event.locationInWindow,from:nil)), hit === self || hit.isDescendant(of:self) else { return event }
        var view: NSView? = hit
        while let current = view, current !== self { if current is NSText || current is NSTextField { return event }; view = current.superview }
        guard let menu = menu(for:event), !menu.items.isEmpty else { return event }
        NSMenu.popUpContextMenu(menu,with:event,for:self)
        return nil
    }
    private var peekMonitor: Any?
    /// Hover-edge reveal: mouse-moved events are watched while the sidebar is collapsed, as for the corner button, so the
    /// page keeps every click outside the revealed sidebar.
    func setCollapsed(_ on: Bool) {
        if !on { if let peekMonitor { NSEvent.removeMonitor(peekMonitor); self.peekMonitor = nil }; model.endPeek(); return }
        // The hidden sidebar stays built (ChromiumWindowChrome): a field of it that had the keyboard gives it up, as it did
        // when the sidebar was removed. The command bar is drawn over the page and keeps it.
        if !model.paletteOpen, let window, let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
           let field = editor.delegate as? NSView, field.isDescendant(of: self) { window.makeFirstResponder(nil) }
        guard peekMonitor == nil else { return }
        // A window only sends mouse-moved events when it asks for them or a view under the pointer tracks them; the
        // margin around the page card has no such view, so the edge is silent to a real pointer without this.
        window?.acceptsMouseMovedEvents = true
        peekMonitor = NSEvent.addLocalMonitorForEvents(matching:[.mouseMoved,.leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window, event.type == .mouseMoved else { return }
                let local = self.convert(event.locationInWindow,from:nil)
                self.model.peekPointer(CGPoint(x:local.x,y:self.isFlipped ? local.y : self.bounds.height - local.y))
            }
            return event
        }
    }
    private var cornerMonitor: Any?
    /// Full screen starts or ends. While it lasts the pointer's distance from the top-left corner decides whether the
    /// button for the hidden sidebar shows; mouse-moved events are watched rather than placing a view the page would lose clicks to.
    func setFullScreen(_ on: Bool) {
        if model.fullScreen != on { model.fullScreen = on }
        if let cornerMonitor { NSEvent.removeMonitor(cornerMonitor); self.cornerMonitor = nil }
        if !on { if model.nearCorner { model.nearCorner = false }; return }
        window?.acceptsMouseMovedEvents = true
        cornerMonitor = NSEvent.addLocalMonitorForEvents(matching:[.mouseMoved,.leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, let window = self.window, event.window === window else { return }
                let local = self.convert(event.locationInWindow,from:nil)
                let near = ChromiumWindowMetrics.nearCorner(CGPoint(x:local.x,y:self.isFlipped ? local.y : self.bounds.height - local.y))
                if self.model.nearCorner != near { self.model.nearCorner = near }
            }
            return event
        }
    }
    deinit {
        if let cornerMonitor { NSEvent.removeMonitor(cornerMonitor) }
        if let peekMonitor { NSEvent.removeMonitor(peekMonitor) }
        if let menuMonitor { NSEvent.removeMonitor(menuMonitor) }
    }
    @available(*,unavailable) required init(rootView:ChromiumSidebarRoot) { fatalError() }
    @available(*,unavailable) required init?(coder:NSCoder) { fatalError() }
}

/// The caller passes an NSObject context box. The host retains that box until
/// its actions can no longer run. The returned NSView has one caller-owned retain.
@_cdecl("FlareSidebarCreate")
public func flareSidebarCreate(_ context: UnsafeMutableRawPointer?, _ action: FlareSidebarAction?) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread, let context, let action else { return nil }
    let address = MainActor.assumeIsolated {
        let box = Unmanaged<AnyObject>.fromOpaque(context).takeUnretainedValue()
        return UInt(bitPattern: Unmanaged.passRetained(ChromiumSidebarHost(context:box,action:action)).toOpaque())
    }
    return UnsafeMutableRawPointer(bitPattern: address)
}

/// Flare's own window: draw Flare's frame around the page with a sidebar of `width` points (0 hides it); a negative
/// width returns to the attached side-panel layout.
@_cdecl("FlareSidebarSetWindowFrame")
public func flareSidebarSetWindowFrame(_ view: UnsafeMutableRawPointer?, _ width: Double) -> Bool {
    guard Thread.isMainThread, let view, width.isFinite, width < 1000 else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        let value: Double? = width < 0 ? nil : width
        if host.model.frameState.layoutWidth != nil { host.model.frameState.layoutWidth = nil }
        if host.model.windowFrame != value { host.model.windowFrame = value }
        host.setCollapsed(value == 0)
        return true
    }
}

@_cdecl("FlareSidebarSetSlideFrame")
public func flareSidebarSetSlideFrame(_ view: UnsafeMutableRawPointer?, _ width: Double, _ layoutWidth: Double) -> Bool {
    guard layoutWidth >= 0, layoutWidth.isFinite, layoutWidth < 1000 else { return flareSidebarSetWindowFrame(view, width) }
    guard Thread.isMainThread, let view, width.isFinite, width >= 0, width < 1000 else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        if host.model.frameState.layoutWidth != layoutWidth { host.model.frameState.layoutWidth = layoutWidth }
        if host.model.windowFrame != width { host.model.windowFrame = width }
        host.setCollapsed(width == 0)
        return true
    }
}

/// Test control: the pointer at (x, y) in the sidebar view's top-left coordinates, as the hover-edge reveal sees it.
@_cdecl("FlareSidebarPeekForTest")
public func flareSidebarPeekForTest(_ view: UnsafeMutableRawPointer?, _ x: Double, _ y: Double) -> Bool {
    guard Thread.isMainThread, let view, x.isFinite, y.isFinite else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        guard host.model.windowFrame != nil else { return false }
        host.model.peekPointer(CGPoint(x:x,y:y))
        return true
    }
}

/// Whether the collapsed sidebar is currently revealed over the page.
@_cdecl("FlareSidebarPeekState")
public func flareSidebarPeekState(_ view: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let view else { return false }
    return MainActor.assumeIsolated { Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue().model.peek }
}

/// Flare's own window entered or left macOS full screen. With the sidebar hidden the page then fills the screen.
@_cdecl("FlareSidebarSetFullScreen")
public func flareSidebarSetFullScreen(_ view: UnsafeMutableRawPointer?, _ on: Bool) -> Bool {
    guard Thread.isMainThread, let view else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        guard host.model.windowFrame != nil else { return false }
        host.setFullScreen(on)
        return true
    }
}

@_cdecl("FlareSidebarOpenCommandBar")
public func flareSidebarOpenCommandBar(_ view: UnsafeMutableRawPointer?, _ text: UnsafePointer<CChar>?, _ newTab: Bool) -> Bool {
    guard Thread.isMainThread, let view, let text else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        guard host.model.windowFrame != nil else { return false }
        // New-tab mode with no text is the New Tab entry point: false (no page, private) leaves the caller to make the blank tab.
        if newTab && text.pointee == 0 { return host.model.requestNewTab() }
        host.model.openPalette(String(cString: text), newTab: newTab)
        return true
    }
}

/// Menu commands that act on the sidebar's own UI: "renameSpace" (Spaces ▸ Rename Space) and "revealPage" (Tabs ▸ Reveal
/// Tab in Sidebar). False when the window cannot do it (private or blank window, no layout, or an unknown command).
@_cdecl("FlareSidebarMenuCommand")
public func flareSidebarMenuCommand(_ view: UnsafeMutableRawPointer?, _ name: UnsafePointer<CChar>?) -> Bool {
    guard Thread.isMainThread, let view, let name else { return false }
    let command = String(cString: name)
    return MainActor.assumeIsolated {
        Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue().model.menuCommand(command)
    }
}

/// Opens the Create a Space panel in the sidebar (native calls it for `beginNewSpace`). False for a private
/// or blank window, or before the first layout arrives.
@_cdecl("FlareSidebarBeginNewSpace")
public func flareSidebarBeginNewSpace(_ view: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let view else { return false }
    return MainActor.assumeIsolated {
        Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue().model.beginNewSpace()
    }
}

/// Flare's find bar for the window (Flare's own window only; false leaves the command to Chrome's find bar). `action` is
/// "show" (⌘F), "next" (⌘G), "previous" (⇧⌘G) or "selection" (⌘E); runtime checks also send "query" with `text`, as typing
/// in the bar does, and "close", as Escape does.
@_cdecl("FlareSidebarFind")
public func flareSidebarFind(_ view: UnsafeMutableRawPointer?, _ action: UnsafePointer<CChar>?, _ text: UnsafePointer<CChar>?) -> Bool {
    guard Thread.isMainThread, let view, let action else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        guard host.model.windowFrame != nil else { return false }
        let find = host.model.find
        switch String(cString:action) {
        case "show": host.model.paletteOpen = false; find.show()
        case "next": find.next()
        case "previous": find.previous()
        case "selection": find.useSelection()
        case "close": find.close()
        case "query": guard let text, find.isVisible else { return false }; find.setQuery(String(cString:text))
        default: return false
        }
        return true
    }
}

/// `CefFindHandler::OnFindResult` for the page this window's find bar is searching.
@_cdecl("FlareSidebarFindResult")
public func flareSidebarFindResult(_ view: UnsafeMutableRawPointer?, _ count: Int32, _ ordinal: Int32, _ final: Bool) -> Bool {
    guard Thread.isMainThread, let view else { return false }
    return MainActor.assumeIsolated {
        Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue().model.findPage.result(count:Int(count),ordinal:Int(ordinal),final:final)
        return true
    }
}

/// The page's selected text, answering the find bar's "selection" request (empty when nothing is selected).
@_cdecl("FlareSidebarFindSelection")
public func flareSidebarFindSelection(_ view: UnsafeMutableRawPointer?, _ text: UnsafePointer<CChar>?) -> Bool {
    guard Thread.isMainThread, let view else { return false }
    return MainActor.assumeIsolated {
        Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue().model.findPage.selection(text.map { String(cString:$0) } ?? "")
        return true
    }
}

/// Runtime checks: the find bar as JSON (visible, query, status, label, count, index, frame as [x, y, width, height] in the
/// host view's top-left coordinates, and the page rect it is placed in). Free with FlareLayoutFreeString.
@_cdecl("FlareSidebarFindState")
public func flareSidebarFindState(_ view: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let view else { return nil }
    let state: [String: Any] = MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        let find = host.model.find, frame = host.model.findFrame
        let page = host.model.pageRect(size:host.bounds.size)
        let status: String
        switch find.status { case .idle: status = "idle"; case .found: status = "found"; case .notFound: status = "notFound" }
        return ["visible":find.isVisible,"query":find.query,"status":status,"label":find.position.label ?? NSNull(),
                "count":find.position.count ?? NSNull(),"index":find.position.index,"canAskPage":find.canAskPage,"palette":["open":host.model.paletteOpen,"query":host.model.paletteQuery,"newTab":host.model.paletteNewTab],
                "frame":[frame.minX,frame.minY,frame.width,frame.height],"page":[page.minX,page.minY,page.width,page.height]]
    }
    guard let data = try? JSONSerialization.data(withJSONObject:state), let text = String(data:data,encoding:.utf8) else { return nil }
    return strdup(text)
}

/// Fixture-only: opens the command bar with `query`, logs the ranked titles and, when `submit` is set, chooses the
/// highlighted result as Return would.
@_cdecl("FlareSidebarCommandBarForTest")
public func flareSidebarCommandBarForTest(_ view: UnsafeMutableRawPointer?, _ query: UnsafePointer<CChar>?, _ submit: Bool) -> Bool {
    guard Thread.isMainThread, let view, let query else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        guard host.model.windowFrame != nil else { return false }
        // A leading "+" opens it as ⌘T does; a leading "=" types into the open bar as a keystroke does (no reopen).
        let text = String(cString: query)
        if text.hasPrefix("="), host.model.paletteOpen { host.model.setPaletteQuery(String(text.dropFirst())) }
        else if text.hasPrefix("=") { host.model.openPalette(String(text.dropFirst())) }
        else { host.model.openPalette(text.hasPrefix("+") ? String(text.dropFirst()) : text, newTab: text.hasPrefix("+")) }
        fputs("Flare: command bar results: \(host.model.palette.map(\.title).joined(separator: " | "))\n", stderr)
        fputs("Flare: command bar shortcuts: \(host.model.palette.compactMap { item in item.shortcut.map { item.title + " = " + $0 } }.joined(separator: " | "))\n", stderr)
        if submit { host.model.submitPalette() }
        return true
    }
}

/// Presses an extension's page bar button (or its entry in the extensions menu).
@_cdecl("FlareSidebarPressExtensionForTest")
public func flareSidebarPressExtensionForTest(_ view: UnsafeMutableRawPointer?, _ identifier: UnsafePointer<CChar>?) -> Bool {
    guard Thread.isMainThread, let view, let identifier else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        let id = String(cString:identifier)
        guard host.model.snapshot.extensions?.contains(where:{ $0.id == id && $0.enabled }) == true else { return false }
        return host.model.pressExtension(id)
    }
}

/// Command bar results for the open command bar: JSON `{"query":…,"items":[ChromiumPaletteItem]}`, ranked for `query`.
@_cdecl("FlareSidebarSetPalette")
public func flareSidebarSetPalette(_ view: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
    guard Thread.isMainThread, let view, let bytes, count > 0, count <= 1_048_576,
          let results = try? JSONDecoder().decode(ChromiumPaletteResults.self,from:Data(bytes:bytes,count:count)) else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        // A reply ranked for earlier text is stale: the next reply, for the text now typed, replaces the list.
        return host.model.acceptPalette(results)
    }
}

/// The layout allowed search suggestions for the open command bar's text: JSON `{"query":…,"url":…}`.
@_cdecl("FlareSidebarSetSuggestionSource")
public func flareSidebarSetSuggestionSource(_ view: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
    struct Source: Decodable { let query: String; let url: String }
    guard Thread.isMainThread, let view, let bytes, count > 0, count <= 16_384,
          let source = try? JSONDecoder().decode(Source.self, from: Data(bytes: bytes, count: count)),
          let url = URL(string: source.url), url.scheme == "https" else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        host.model.suggestionSource(query: source.query, url: url)
        return true
    }
}

/// The native shell sends one snapshot's bytes to the top strip and then to the sidebar: they are decoded once. Main thread.
/// A row's hover state. `ever`: the pointer has been over the row at least once.
@MainActor final class ChromiumRowHover: ObservableObject {
    @Published var on = false { didSet { if on { ever = true } } }
    private(set) var ever = false
}
/// A row's tooltip, added the first time the pointer is over the row. A tooltip only shows after hovering, so building one
/// for every row up front (a tooltip bridge per row) was work on each new row, and most rows are never hovered.
struct ChromiumRowTooltip: ViewModifier {
    let text: String
    let active: Bool
    func body(content: Content) -> some View {
        if active { content.help(text) } else { content }
    }
}

enum ChromiumSnapshotDecoding {
    nonisolated(unsafe) private static var lastData = Data()
    nonisolated(unsafe) private static var lastSnapshot: ChromiumSidebarSnapshot?
    static func decode(_ data: Data) -> ChromiumSidebarSnapshot? {
        if let lastSnapshot, data == lastData { return lastSnapshot }
        guard let snapshot = try? JSONDecoder().decode(ChromiumSidebarSnapshot.self, from: data) else { return nil }
        lastData = data; lastSnapshot = snapshot
        return snapshot
    }
}

@_cdecl("FlareSidebarUpdate")
public func flareSidebarUpdate(_ view: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
    let started = DispatchTime.now().uptimeNanoseconds
    defer { FlarePerfCounters.add(.sidebarUpdate, DispatchTime.now().uptimeNanoseconds - started) }
    guard Thread.isMainThread, let view, let bytes, count > 0, count <= 4_194_304,
          let snapshot = ChromiumSnapshotDecoding.decode(Data(bytes:bytes,count:count)),
          (!(snapshot.isPrivate || snapshot.isBlank == true) || snapshot.workspaceLayout == nil), snapshot.pages.count <= BrowserModel.maxWorkspaces * (BrowserModel.maxTabsPerWorkspace + BrowserModel.maxPinnedPerWorkspace + BrowserModel.maxFavorites), Set(snapshot.pages.map(\.id)).count == snapshot.pages.count else { return false }
    return MainActor.assumeIsolated {
    let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
    if host.model.snapshot != snapshot {
        if host.model.snapshot.workspaceLayout?.workspace.id != snapshot.workspaceLayout?.workspace.id ||
            host.model.snapshot.workspaceLayout?.spaces.map(\.id) != snapshot.workspaceLayout?.spaces.map(\.id) {
            host.model.gesture.cancel()
        }
        host.model.snapshot = snapshot
    }
    return true
    }
}

// The fixture driver reaches the same typed action dispatcher as the view.
// Native code exposes this only behind --flare-test-controls.
@_cdecl("FlareSidebarPerformAction")
public func flareSidebarPerformAction(_ view: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
    guard Thread.isMainThread, let view, let bytes, count > 0, count <= 4096,
          let action = try? JSONDecoder().decode(ChromiumSidebarAction.self,from:Data(bytes:bytes,count:count)) else { return false }
    return MainActor.assumeIsolated {
    let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
    switch action.operation {
    case .select, .close, .unload:
        guard let id = action.id, host.model.snapshot.pages.contains(where: { $0.id == id }) else { return false }
    case .command: guard action.command != nil else { return false }
    case .new, .toggle, .dismissProblem, .pasteAndGo, .toggleToolbar, .newDocument, .showDownloads, .showSiteSettings, .translatePage, .translateSelection: break
    case .mediaMute:
        // The media row's page, or any row that is playing or muted (its own mute button).
        guard let id = action.id, host.model.snapshot.media?.browser == id || host.model.snapshot.pages.contains(where:{ $0.id == id && $0.showsMute }) else { return false }
    case .mediaToggle, .mediaPip, .mediaClose:
        guard let id = action.id, host.model.snapshot.media?.browser == id else { return false }
    case .instantLink: guard let name = action.name, !name.isEmpty, name.count <= 4096 else { return false }
    case .toggleSplitExpansion:
        guard !host.model.snapshot.isPrivate, host.model.snapshot.workspaceLayout?.hasSplit == true else { return false }
    case .clearSiteData: guard let kind = action.name, ["cookies","cache"].contains(kind) else { return false }
    case .emulateDevice:
        guard let device = action.name, device == "off" || DeviceEmulation.profile(named: device) != nil else { return false }
    case .copyPageLink: guard let format = action.name, ["address","markdown","quote"].contains(format) else { return false }
    case .navigate: guard let name = action.name, !name.isEmpty, name.count <= 4096 else { return false }
    case .importData, .exportBookmarks, .showArchive, .showBoosts, .showBoostEditor, .installStoreItem:
        guard !host.model.snapshot.isPrivate, host.model.snapshot.workspaceLayout != nil else { return false }
    case .selectPage, .closePage, .pinPage, .favoritePage, .unpinPage, .unfavoritePage, .movePage, .separateSplit:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout, let record = action.record,
              layout.workspace.selectableIDs.contains(record) else { return false }
        if action.operation == .movePage { guard let target = action.workspace, layout.spaces.contains(where:{$0.id == target}) else { return false } }
    case .openInNewWindow:
        guard let record = action.record, host.model.canOpenInNewWindow(record) else { return false }
    case .moveToSavedWindow:
        guard host.model.snapshot.isBlank == true, action.id != nil else { return false }
    case .renamePage:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace, let record = action.record,
              ws.favorites.contains(where:{$0.id == record}) || ws.pinnedPages.contains(where:{$0.id == record}) || ws.tabs.contains(where:{$0.id == record}),
              action.name != nil else { return false }
    case .setPageIcon:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace, let record = action.record,
              ws.favorites.contains(where:{$0.id == record}) || ws.pinnedPages.contains(where:{$0.id == record}),
              let icon = action.name, icon.isEmpty || SessionSanitizer.cleanIcon(icon) != nil else { return false }
    case .renameFolder:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace, let id = action.folder,
              case .folder? = ws.pinTree.node(id), let name = action.name, SessionSanitizer.cleanName(name) != nil else { return false }
    case .deleteFolder:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace, let id = action.folder,
              case .folder? = ws.pinTree.node(id), action.name == "keep" || action.name == "close" else { return false }
    case .createFolder:
        guard !host.model.snapshot.isPrivate, host.model.snapshot.workspaceLayout != nil else { return false }
    case .placePage:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace, let record = action.record,
              ws.selectableIDs.contains(record) || (action.name == "pinned" && ws.pinTree.node(record) != nil),
              ["favorites", "pinned", "regular"].contains(action.name ?? ""),
              action.anchor.map({ ws.selectableIDs.contains($0) || ws.pinTree.node($0) != nil }) ?? true,
              action.folder.map({ id in if case .folder? = ws.pinTree.node(id) { return true } else { return false } }) ?? true else { return false }
    case .movePages where action.name != nil:
        // A drag between Spaces (SpaceDrag.swift): a named area of the target, pages of this Space or of the drag in progress.
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout, let target = action.workspace,
              layout.spaces.contains(where:{$0.id == target}), ChromiumSpaceArea(rawValue: action.name ?? "") != nil,
              let records = action.records, !records.isEmpty, records.count <= ChromiumSpaceDragPayload.maxItems, Set(records).count == records.count,
              records.allSatisfy({ layout.workspace.selectableIDs.contains($0) || layout.workspace.pinTree.node($0) != nil || host.model.spaceDrag.state.payload?.carries($0) == true }) else { return false }
    case .pinPages, .favoritePages, .movePages:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout,
              let records = action.records, !records.isEmpty, records.count <= 64, Set(records).count == records.count,
              records.allSatisfy({ layout.workspace.selectableIDs.contains($0) || (action.operation == .movePages && layout.workspace.pinTree.node($0) != nil) }) else { return false }
        if action.operation == .movePages { guard let target = action.workspace, target != layout.workspace.id, layout.spaces.contains(where:{$0.id == target}) else { return false } }
    case .setSidebarWidth:
        guard !host.model.snapshot.isPrivate, host.model.snapshot.workspaceLayout != nil, let width = action.width, width.isFinite, abs(width) < 100_000 else { return false }
    case .splitPages:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout,
              let records = action.records, layout.canSplit(records) else { return false }
    case .dropPages:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace,
              let records = action.records, !records.isEmpty, records.count <= 64, Set(records).count == records.count,
              let anchor = action.anchor, ["before", "after", "into"].contains(action.name ?? ""),
              ws.selectableIDs.contains(anchor) || ws.pinTree.node(anchor) != nil,
              records.allSatisfy({ ws.selectableIDs.contains($0) || ws.pinTree.node($0) != nil }) else { return false }
        if action.copy == true { guard records.count == 1, ws.selectableIDs.contains(records[0]) else { return false } }
    case .splitPage:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace,
              let source = action.record, let target = action.anchor, source != target,
              ws.selectableIDs.contains(source), ws.selectableIDs.contains(target),
              ["right", "left", "top", "bottom"].contains(action.name ?? "") else { return false }
    case .splitFromSpace:
        // The source is a page of another Space, which this window's snapshot does not list; the layout owner checks it.
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout, layout.offersCrossSpaceSplit,
              let source = action.record, !layout.workspace.selectableIDs.contains(source),
              action.anchor.map(layout.workspace.selectableIDs.contains) ?? (layout.workspace.selectedID != nil),
              ["right", "left", "top", "bottom"].contains(action.name ?? "") else { return false }
    case .reorderPage:
        guard !host.model.snapshot.isPrivate, let tabs = host.model.snapshot.workspaceLayout?.workspace.tabs, let record = action.record,
              tabs.contains(where:{$0.id == record}), action.anchor.map({ anchor in tabs.contains(where:{$0.id == anchor}) }) ?? true else { return false }
    case .renameProfile, .deleteProfile:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout,
              let profile = action.profile, layout.profiles.contains(where:{$0.id == profile}) else { return false }
        if action.operation == .renameProfile { guard let name = action.name, SessionSanitizer.cleanName(name) != nil else { return false } }
    case .moveWorkspace:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout, let moving = action.workspace,
              layout.spaces.contains(where:{$0.id == moving}), action.anchor.map({ anchor in layout.spaces.contains(where:{$0.id == anchor}) }) ?? true else { return false }
    case .selectWorkspace, .renameWorkspace, .deleteWorkspace, .editWorkspaceTheme, .setWorkspaceGlyph, .setWorkspaceIcon, .tidyTabs, .undoTidy, .tidyTitles, .undoTidyTitles, .resetSpacePinned, .assignProfile, .createProfile:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout,
              let target = action.workspace, layout.spaces.contains(where:{$0.id == target}) else { return false }
        if action.operation == .renameWorkspace { guard let name = action.name, SessionSanitizer.cleanName(name) != nil else { return false } }
        if action.operation == .deleteWorkspace { guard layout.spaces.count > 1 else { return false } }
        if action.operation == .setWorkspaceIcon, let name = action.name, !name.isEmpty { guard SessionSanitizer.cleanIcon(name) != nil else { return false } }
        if action.operation == .assignProfile, let profile = action.profile { guard layout.profiles.contains(where:{$0.id == profile}) else { return false } }
    case .resetPinnedTab:
        guard !host.model.snapshot.isPrivate, let ws = host.model.snapshot.workspaceLayout?.workspace, let record = action.record,
              ws.pinnedPages.contains(where:{$0.id == record}) || ws.favorites.contains(where:{$0.id == record}) else { return false }
    case .toggleFolder:
        guard !host.model.snapshot.isPrivate, let layout = host.model.snapshot.workspaceLayout, let id = action.folder,
              case .folder? = layout.workspace.pinTree.node(id) else { return false }
    case .createWorkspace:
        guard let layout = host.model.snapshot.workspaceLayout, host.model.canCreateSpace,
              ChromiumSidebarRequestCheck.createWorkspace(action, profiles: layout.profiles) else { return false }
    case .newBoost, .newSplit, .showLibrary, .showSettings:
        guard host.model.canCreateSpace, ChromiumSidebarRequestCheck.panelName(action) else { return false }
    case .clearToday:
        guard host.model.canCreateSpace, let layout = host.model.snapshot.workspaceLayout,
              action.workspace.map({ id in layout.spaces.contains(where: { $0.id == id }) }) ?? true else { return false }
    case .beginNewSpace:
        // The sidebar opens its own panel; native sends beginNewSpace only through FlareSidebarBeginNewSpace.
        return host.model.beginNewSpace()
    }
    host.model.send(action)
    return true
    }
}


/// Checks for the panel requests, shared by the fixture dispatcher and the tests.
enum ChromiumSidebarRequestCheck {
    /// A name, at most one emoji, a known profile, and not both an explicit profile and Default.
    static func createWorkspace(_ action: ChromiumSidebarAction, profiles: [ChromiumProfiles.Profile]) -> Bool {
        guard action.operation == .createWorkspace, let name = action.name, SessionSanitizer.cleanName(name) != nil else { return false }
        if let icon = action.icon, SessionSanitizer.cleanIcon(icon) == nil { return false }
        if let profile = action.profile {
            if action.defaultProfile == true { return false }
            if !profiles.contains(where: { $0.id == profile }) { return false }
        }
        return true
    }
    /// `showLibrary` names a Library section and `showSettings` a Settings pane, when they name one at all.
    static func panelName(_ action: ChromiumSidebarAction) -> Bool {
        guard let name = action.name else { return true }
        switch action.operation {
        case .showLibrary: return LibrarySection(rawValue: name) != nil
        case .showSettings: return ChromiumSettingsPane(rawValue: name) != nil
        default: return action.name == nil
        }
    }
}

private struct ChromiumSpacePager: View {
    @ObservedObject var model:ChromiumSidebarModel
    let layout:ChromiumSidebarLayout
    var body:some View {
        GeometryReader { geometry in
            WorkspaceSwipePager(model:model.gesture,spaces:layout.spaces.map(\.id),selection:layout.workspace.id) { index in
                let id = layout.spaces[index].id
                if id == layout.workspace.id { ChromiumWorkspaceContent(model:model,layout:layout) }
                else if let preview = layout.neighbors.first(where:{$0.id == id}) { ChromiumSpacePreviewView(preview:preview,model:model,iconRevision:model.faviconRevision).equatable() }
            }
            .background(WorkspaceSwipeRegion(model:model.gesture,isEnabled:{ [weak model = model] in
                guard let model else { return false }
                return !model.snapshot.isPrivate && !model.editorOpen && (model.snapshot.workspaceLayout?.spaces.count ?? 0) > 1
            }))
            .onAppear { model.pageWidth = geometry.size.width }
            .onChange(of:geometry.size.width) { width in model.gesture.cancel(); model.pageWidth = width }
        }
    }
}

/// The sidebar's bottom bar: the Library on the left, the Spaces centred (scrolling when they do not fit),
/// and "+" on the right with the create popover.
private struct ChromiumSpaceBar: View {
    @ObservedObject var model:ChromiumSidebarModel
    @ObservedObject var gesture:WorkspaceSwipeModel
    let layout:ChromiumSidebarLayout
    /// A Space is being drafted: the Library and "+" step aside (their places kept, so the marks do not move) and the strip
    /// ends with the draft's mark, chosen.
    var drafting = false
    var body:some View {
        HStack(spacing:2) {
            if !model.snapshot.isPrivate { ChromiumLibraryButton(model:model).opacity(drafting ? 0 : 1).accessibilityHidden(drafting) }
            ViewThatFits(in:.horizontal) {
                ChromiumSpaceStrip(model:model,gesture:gesture,layout:layout,drafting:drafting).fixedSize()
                ScrollView(.horizontal) { ChromiumSpaceStrip(model:model,gesture:gesture,layout:layout,drafting:drafting) }.scrollIndicators(.hidden)
            }.frame(maxWidth:.infinity)
            ChromiumCreateButton(model:model,hints:layout.shortcutHints).opacity(drafting ? 0 : 1).accessibilityHidden(drafting)
        }.frame(height:34)
    }
}

/// Where the bottom bar's capsule sits: on the shown Space, or past the last Space on the draft's mark while one is drafted.
enum ChromiumSpaceStripRule {
    static func capsuleIndex(spaces: Int, current: Int?, drafting: Bool) -> Int { drafting ? max(0, spaces) : max(0, current ?? 0) }
    /// A Space's mark is a dot unless it has a glyph or an emoji to show.
    static func showsDot(glyph: WorkspaceGlyph?, emoji: String?) -> Bool { glyph == nil && emoji == nil }
    /// The dot's strength: full when chosen or hovered, else 40%.
    static func dotOpacity(selected: Bool, hovered: Bool, tinted: Bool = false) -> Double { selected || hovered ? 1 : tinted ? 0.7 : ChromiumWindowMetrics.spaceDotIdle }
    /// The disc: 8 pt, 10 pt (and ringed) when chosen. A Space with an emoji or glyph shows that instead.
    static func dotSize(selected: Bool) -> CGFloat { selected ? ChromiumWindowMetrics.spaceDot + 2 : ChromiumWindowMetrics.spaceDot }
    static let ringSize: CGFloat = 17
    /// Alpha of the label-colour outline around a tinted dot: twice the hairline, which reads on either extreme of a theme. An
    /// untinted dot is already the label colour and needs none.
    static func dotOutline(_ scheme: ColorScheme, tinted: Bool) -> Double { tinted ? FlareChrome.hairline(scheme) * 2 : 0 }
    /// The Space's tooltip: its emoji (if any), name, and profile.
    static func tooltip(name: String, emoji: String?, profile: String?) -> String {
        [emoji, profile.map { "\(name) (\($0))" } ?? name].compactMap { $0 }.joined(separator: " ")
    }
}

/// The Library opens over the page (`showLibrary`); its context menu keeps the separate panels within reach.
private struct ChromiumLibraryButton: View {
    @ObservedObject var model:ChromiumSidebarModel
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body:some View {
        Button { model.send(.showLibrary,name:LibrarySection.spaces.rawValue) } label: {
            Image(systemName:"books.vertical").font(.system(size:15,weight:.regular))
                .foregroundStyle(Color.primary.opacity(hover.on ? 0.9 : 0.7))
                .frame(width:30,height:30)
                .background(Circle().fill(Color.primary.opacity(hover.on ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced:reduced))
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced),value:hover.on)
        .contextMenu {
            Button("Archive") { model.send(.showLibrary, name: LibrarySection.archive.rawValue) }
            Button("Site Styles") { model.send(.showLibrary, name: LibrarySection.boosts.rawValue) }
            Divider()
            Button("Downloads") { model.send(.showLibrary, name: LibrarySection.downloads.rawValue) }
            Button("History") { model.send(.command, command: .history) }
        }
        .help("Library").accessibilityLabel("Library").flareFocusRing(radius:15)
    }
}

/// A Space's own menu (bottom-bar mark and the Space name above its tabs): Rename, Edit Theme, Change Icon, Profile ▸.
private struct ChromiumSpaceMenu: View {
    @ObservedObject var model: ChromiumSidebarModel
    let layout: ChromiumSidebarLayout
    let space: ChromiumSidebarLayout.Space
    var body: some View {
        Button("Rename Space…") { model.editName(space) }
        Button("Edit Theme…") { model.send(.editWorkspaceTheme,workspace:space.id) }
        Menu("Change Space Icon") {
            // Emoji first, as in the New Space panel: the bar shows it in place of the dot.
            ForEach(ChromiumNewSpaceDraft.emoji,id:\.self) { emoji in
                Button(ChromiumSpaceMark.emoji(space.icon) == emoji ? "✓ \(emoji)" : emoji) { model.send(.setWorkspaceIcon,workspace:space.id,name:emoji) }
            }
            Divider()
            Button("No Icon") { model.send(.setWorkspaceIcon,workspace:space.id,name:"") }
            ForEach(WorkspaceGlyph.allCases,id:\.self) { glyph in
                Button { model.send(.setWorkspaceGlyph,workspace:space.id,glyph:glyph) } label: { Label(glyph.title,systemImage:glyph.symbol) }
            }
        }
        // A Space's profile decides which window shows it: its cookies and sign-ins.
        Menu("Profile") {
            // Toggles draw the menu's checkmark for the profile in use.
            Toggle("Default",isOn:Binding(get:{ space.profile == nil },set:{ _ in model.send(.assignProfile,workspace:space.id) }))
            ForEach(layout.profiles) { profile in
                Toggle(profile.name,isOn:Binding(get:{ space.profile == profile.id },set:{ _ in model.send(.assignProfile,workspace:space.id,profile:profile.id) }))
            }
            Divider()
            Button("New Profile") { model.send(.createProfile,workspace:space.id) }
            if let current = space.profile.flatMap({ id in layout.profiles.first(where:{$0.id == id}) }) {
                Button("Rename “\(current.name)”…") { model.editProfile(current) }
                Button("Delete “\(current.name)”…") { model.send(.deleteProfile,name:current.name,profile:current.id) }
            }
        }
        Divider()
        // The same moves as dragging the Space's mark along the bottom bar.
        let order = layout.spaces.map(\.id)
        let at = order.firstIndex(of:space.id) ?? 0
        Button("Move Left") { model.send(.moveWorkspace,workspace:space.id,anchor:order[at - 1]) }.disabled(at == 0)
        Button("Move Right") { model.send(.moveWorkspace,workspace:space.id,anchor:at + 2 < order.count ? order[at + 2] : nil) }
            .disabled(at >= order.count - 1)
        Divider()
        Button("Export Space…") { ChromiumSpaceShare.export(space.id,current:layout.workspace) }
        Button("Import Space…") { ChromiumSpaceShare.importSpace() }
        Divider()
        Button("Delete Space…") { model.requestDeleteSpace(space) }.disabled(layout.spaces.count < 2)
            .help(layout.spaces.count < 2 ? ChromiumSpaceDeletion.lastSpaceNotice : "Delete this Space and archive its pages")
    }
}

/// The menu for the empty part of a Space's list: what can be made here, then Tidy and Clear for today's tabs.
private struct ChromiumSpaceAreaMenu: View {
    @ObservedObject var model: ChromiumSidebarModel
    let layout: ChromiumSidebarLayout
    var body: some View {
        let plan = ChromiumSpaceAreaPlan(tabs: layout.workspace.tabs.count, canUndoTidy: layout.canUndoTidy)
        Button("New Tab") { model.send(.new) }
        Button("New Folder") { model.send(.createFolder) }
        Button("New Split") { model.send(.newSplit) }
        Button("Reset Pinned Tabs") { model.send(.resetSpacePinned,workspace:layout.workspace.id) }
            .disabled(layout.workspace.pinnedPages.isEmpty && layout.workspace.favorites.isEmpty)
        Divider()
        if layout.tidyEnabled {
            Button("Tidy") { model.send(.tidyTabs,workspace:layout.workspace.id) }.disabled(!plan.tidy)
            if plan.undoTidy { Button("Undo Tidy") { model.send(.undoTidy,workspace:layout.workspace.id) } }
        }
        Button("Clear Today's Tabs") { model.send(.clearToday,workspace:layout.workspace.id) }.disabled(!plan.clear)
    }
}

/// What the empty-area menu enables: Tidy needs two of today's tabs (or an Undo to offer), Clear one.
struct ChromiumSpaceAreaPlan: Equatable {
    var tidy: Bool
    var undoTidy: Bool
    var clear: Bool
    init(tabs: Int, canUndoTidy: Bool) { tidy = tabs > 1; undoTidy = canUndoTidy; clear = tabs > 0 }
}

/// One mark per Space with a capsule that springs to the shown one (and follows a swipe).
private struct ChromiumSpaceStrip: View {
    @ObservedObject var model:ChromiumSidebarModel
    @ObservedObject var gesture:WorkspaceSwipeModel
    let layout:ChromiumSidebarLayout
    var drafting = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        HStack(spacing:2) {
            ForEach(layout.spaces) { space in
                Button { model.send(.selectWorkspace,workspace:space.id) } label: {
                    ChromiumSpacePill(space:space,emoji:ChromiumSpaceMark.emoji(space.icon),
                                      selected:!drafting && space.id == layout.workspace.id,listing:layout.hovers.first(where:{$0.id == space.id}),model:model)
                }.buttonStyle(SidebarPressStyle(reduced:reduced)).flareFocusRing(radius:16)
                // Drag a Space's mark onto another to reorder the Spaces (ChromiumSpaceReorder).
                .draggable(ChromiumSpaceReorder.payload(space.id)) {
                    ChromiumSpacePill(space:space,emoji:ChromiumSpaceMark.emoji(space.icon),selected:true,model:model)
                }
                .help(ChromiumSpaceStripRule.tooltip(name:space.name,emoji:ChromiumSpaceMark.emoji(space.icon),profile:space.profile.flatMap { id in layout.profiles.first(where:{$0.id == id}) }?.name))
                // Drop a page here to move it to this Space; hold it here to open the Space (SpaceDragViews.swift).
                .modifier(ChromiumSpaceDotDrop(model:model,session:model.spaceDrag,layout:layout,space:space))
                .accessibilityLabel("\(space.name), Space").accessibilityAddTraits(space.id == layout.workspace.id ? .isSelected : [])
                .contextMenu { ChromiumSpaceMenu(model:model,layout:layout,space:space) }
            }
            .animation(reduced ? nil : .spring(response:0.32,dampingFraction:0.8),value:layout.spaces.map(\.id))
            if drafting {
                Circle().fill(Color.primary).frame(width:ChromiumWindowMetrics.spaceDot,height:ChromiumWindowMetrics.spaceDot)
                    .frame(width:ChromiumSpaceMark.slot,height:ChromiumSpaceMark.slot)
                    .accessibilityLabel("New Space").accessibilityAddTraits(.isSelected)
            }
        }.background(alignment:.leading) {
            let index = gesture.swipe.active || gesture.settling != nil ? gesture.highlightedIndex
                : Double(ChromiumSpaceStripRule.capsuleIndex(spaces:layout.spaces.count,current:layout.spaces.firstIndex(where:{$0.id == layout.workspace.id}),drafting:drafting))
            Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.1)).frame(width:ChromiumSpaceMark.slot,height:ChromiumSpaceMark.slot).offset(x:CGFloat(index)*(ChromiumSpaceMark.slot + 2))
                .animation(gesture.isHorizontal || reduced ? nil : ChromiumSidebarMotion.capsule,value:index)
                .allowsHitTesting(false)
        }
    }
}

/// A Space's mark in the switcher: the selected one is full strength, the others quiet until hovered (the sliding capsule sits behind).
private struct ChromiumSpacePill: View {
    let space: ChromiumSidebarLayout.Space
    /// The Space's emoji, when it has one (`ChromiumSpaceMark.emoji`); it replaces the letter.
    var emoji: String? = nil
    let selected: Bool
    /// The pages listed when the pointer rests here; nil for the Space shown.
    var listing: ChromiumSpaceHover? = nil
    @ObservedObject var model: ChromiumSidebarModel
    @StateObject private var hover = Flag()
    @StateObject private var preview = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        mark.frame(width:ChromiumSpaceMark.slot,height:ChromiumSpaceMark.slot)
            .foregroundStyle(selected || hover.on ? Color.primary : Color.primary.opacity(0.7))
            .background(Capsule().fill(Color.primary.opacity(hover.on && !selected ? 0.07 : 0)))
            .contentShape(Capsule())
            .onHover { hover.on = $0 }
            .animation(FlareMotion.hover(reduced),value:hover.on)
            .animation(FlareMotion.selection(reduced),value:selected)
            .task(id: hover.on) {
                guard hover.on, listing?.rows.isEmpty == false, !model.nameEditorOpen else { return }
                try? await Task.sleep(nanoseconds:ChromiumSpaceHover.delay)
                guard !Task.isCancelled, hover.on else { return }
                preview.on = true
                fputs("Flare: space hover preview opened\n", stderr)
            }
            .popover(isPresented:Binding(get:{ preview.on },set:{ preview.on = $0 }),arrowEdge:.top) { listingView }
    }
    /// A Space's emoji or glyph, as in Arc: grey and quiet until chosen or under the pointer, then in full colour.
    /// Without one, a small disc in the Space's theme colour (the primary colour without a theme), ringed when chosen.
    @ViewBuilder private var mark: some View {
        if !ChromiumSpaceStripRule.showsDot(glyph:space.glyph,emoji:emoji) {
            ChromiumSpaceDotMark(badge:space.badge,glyph:space.glyph,emoji:emoji)
                .saturation(selected || hover.on ? 1 : 0)
                .opacity(selected || hover.on ? 1 : 0.5)
                .scaleEffect(hover.on && !selected && !reduced ? 1.08 : 1)
        } else {
            let size = ChromiumSpaceStripRule.dotSize(selected:selected)
            ZStack {
                Circle().fill(space.tint.map(WorkspaceTheme.color) ?? Color.primary)
                    .opacity(ChromiumSpaceStripRule.dotOpacity(selected:selected,hovered:hover.on,tinted:space.tint != nil))
                    // A hairline in the label colour keeps a pale tint on a pale Space (or a dark one on a dark Space) from vanishing.
                    .overlay(Circle().strokeBorder(Color.primary.opacity(ChromiumSpaceStripRule.dotOutline(scheme,tinted:space.tint != nil)),lineWidth:0.75))
                    .frame(width:size,height:size)
                if selected { Circle().strokeBorder(Color.primary.opacity(0.55),lineWidth:1.5).frame(width:ChromiumSpaceStripRule.ringSize,height:ChromiumSpaceStripRule.ringSize) }
            }
        }
    }
    @ViewBuilder private var listingView: some View {
                if let listing {
                    VStack(alignment:.leading,spacing:2) {
                        Text(listing.name).font(SidebarMetrics.font(-3,weight:.semibold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).padding(.horizontal,8).padding(.bottom,4)
                        ForEach(listing.rows) { row in
                            Button {
                                preview.on = false
                                model.openSpacePage(row.id)
                            } label: {
                                HStack(spacing:8) {
                                    SidebarPageIcon(host:row.host,image:model.favicon(row.origin),customIcon:row.icon,isLoading:false,size:16)
                                    Text(row.title).font(.system(size:12.5)).lineLimit(1)
                                    Spacer(minLength:0)
                                }.padding(.horizontal,8).padding(.vertical,5).contentShape(Rectangle())
                            }.buttonStyle(.plain).accessibilityLabel(row.title)
                        }
                        if listing.more > 0 {
                            Text("\(listing.more) more").font(.system(size:11)).foregroundStyle(.secondary).padding(.horizontal,8).padding(.top,2)
                        }
                    }.padding(10).frame(width:260)
                }
    }
}

/// A neighbouring Space drawn for the swipe. It reads the model only for icons: it is redrawn when its own preview or the
/// icons change, not on every page event of the shown Space (a title change redrew every neighbour).
private struct ChromiumSpacePreviewView: View, Equatable {
    let preview:ChromiumSpacePreview
    let model:ChromiumSidebarModel
    let iconRevision:Int
    static func == (a: Self, b: Self) -> Bool { a.preview == b.preview && a.model === b.model && a.iconRevision == b.iconRevision }
    var body:some View {
        VStack(spacing:8) {
            if !preview.favorites.isEmpty {
                LazyVGrid(columns:Array(repeating:GridItem(.flexible(),spacing:SidebarMetrics.tileSpacing),count:SidebarMetrics.tileColumns),spacing:SidebarMetrics.tileSpacing) {
                    ForEach(preview.favorites) { page in
                        SidebarFavoriteButton(selected:preview.selected == page.id,title:page.title,select:{}) {
                            SidebarPageIcon(host:page.host,image:model.favicon(page.origin),customIcon:page.icon,size:SidebarMetrics.tileIcon)
                        }
                    }
                }
            }
            HStack(spacing:8) {
                WorkspaceMark(badge:preview.badge,glyph:preview.glyph,size:13)
                Text(preview.name).font(.system(size:13,weight:.semibold)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                Spacer()
            }.padding(.horizontal,10).frame(height:32)
            ScrollView {
                LazyVStack(spacing:SidebarMetrics.rowSpacing) {
                    ForEach(preview.pins) { row in rowView(row) }
                    if !preview.pins.isEmpty { SidebarSectionDivider() }
                    SidebarNewTabButton(help:"New Tab") {}
                    ForEach(preview.tabs) { row in rowView(row) }
                }.padding(.vertical,6)
            }.sidebarScrollEdges().scrollIndicators(.hidden)
        }.chromiumWorkspaceBackground(preview.theme)
        // A preview of another Space, not that Space: its favourites and New Tab do nothing here, so they must not look or read live.
        .allowsHitTesting(false).accessibilityHidden(true)
    }
    private func rowView(_ row:ChromiumSpacePreview.Row) -> some View {
        SidebarPageLabel(title:row.title,selected:preview.selected == row.id) {
            if row.folder { Image(systemName:"folder").font(.system(size:14)).frame(width:SidebarMetrics.rowIcon,height:SidebarMetrics.rowIcon) }
            else { SidebarPageIcon(host:row.host,image:model.favicon(row.origin),customIcon:row.icon,size:SidebarMetrics.rowIcon) }
        }.padding(.leading,10).padding(.trailing,5+SidebarMetrics.closeSlot)
            .frame(height:SidebarMetrics.rowHeight)
            .background(SidebarSurface(selected:preview.selected == row.id))
            .padding(.leading,CGFloat(row.depth*14))
    }
}

// Fixture-only driver for the same gesture owner used by WorkspaceSwipeRegion.
// This checks host integration; it does not simulate a physical trackpad.
@_cdecl("FlareSidebarPerformSwipe")
public func flareSidebarPerformSwipe(_ view:UnsafeMutableRawPointer?, _ phase:Int32, _ dx:Double, _ dy:Double) -> Bool {
    guard Thread.isMainThread, let view, (0...3).contains(phase), dx.isFinite, dy.isFinite,
          abs(dx) <= 4096, abs(dy) <= 4096 else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        guard host.model.gesture.context() != nil else { host.model.gesture.cancel(); return false }
        switch phase {
        case 0: host.model.gesture.begin()
        case 1: _ = host.model.gesture.change(dx:dx,dy:dy)
        case 2: host.model.gesture.end()
        default: host.model.gesture.end(cancelled:true)
        }
        return true
    }
}

/// The name editor opens from menus, which leave the borderless sidebar panel without key status. Once the menu's tracking
/// has ended the panel becomes key and the field's backing NSTextField becomes first responder with its text selected, so
/// typing replaces the name. The SwiftUI focus request is kept as a fallback for a field AppKit cannot find.
struct FocusNameField: NSViewRepresentable {
    let focus: () -> Void
    func makeNSView(context: Context) -> NSView { FocusingView(focus: focus) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class FocusingView: NSView {
        let focus: () -> Void
        private var done = false
        init(focus: @escaping () -> Void) { self.focus = focus; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, !done else { return }
            done = true
            attempt(left: 8)
        }
        private static func textFields(in view: NSView) -> [NSTextField] {
            view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? [] } + view.subviews.flatMap(textFields(in:))
        }
        /// A context menu's tracking runs the loop in its own mode; asking while it lasts is lost when the menu hands key status
        /// back to the page. Each turn of the main queue after it ends takes key status and the cursor again until the field has it.
        private nonisolated(unsafe) var keyObserver: NSObjectProtocol?
        private func retryWhenKey(_ window: NSWindow) {
            guard keyObserver == nil else { return }
            keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let token = self.keyObserver { NotificationCenter.default.removeObserver(token) }
                    self.keyObserver = nil
                    self.attempt(left: 4)
                }
            }
        }
        deinit { if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) } }
        private func attempt(left: Int) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
                guard let self, let window = self.window else { return }
                let field = Self.textFields(in: window.contentView ?? self).first { $0.isEditable }
                let holder = (window.firstResponder as? NSText)?.delegate as? NSTextField
                let has = window.isKeyWindow && (window.firstResponder is NSText) && (field == nil || holder === field)
                // Another app is in front: taking key status would steal it. Wait for this window to become key, then retry.
                if !has && !window.isKeyWindow && !NSApp.isActive {
                    self.retryWhenKey(window)
                    return
                }
                fputs("Flare: name field focus: key=\(window.isKeyWindow) found=\(field != nil) responder=\(String(describing: type(of: window.firstResponder as Any))) holds=\(has)\n", stderr)
                if has { return }
                window.makeKey()
                if let field { window.makeFirstResponder(field) } else { self.focus() }
                if left > 1 { self.attempt(left: left - 1) }
            }
        }
    }
}

@_cdecl("FlareSidebarShowFeedback")
public func flareSidebarShowFeedback(_ view: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int, _ failed: Bool) -> Bool {
    guard Thread.isMainThread, let view, let bytes, count > 0, count <= 512,
          let message = String(data:Data(bytes:bytes,count:count),encoding:.utf8), !message.contains("\0") else { return false }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumSidebarHost>.fromOpaque(view).takeUnretainedValue()
        // A failure is a failure toast, as the WebKit app shows it, so Flare's failure cue plays when sound effects are on.
        if failed { host.model.feedback.fail(message) }
        else if message.hasPrefix("Grouped by topic"), let space = host.model.snapshot.workspaceLayout?.workspace.id {
            // Tidy Tabs keeps its own undo (the sidebar's Undo button); the toast offers the same one. Matching the
            // message prefix is a guess at the producer's wording; the action checks `canUndoTidy` when tapped.
            host.model.feedback.show(message, action: FeedbackModel.Toast.Action(title: "Undo") { [weak model = host.model] in
                if model?.snapshot.workspaceLayout?.canUndoTidy == true { model?.send(.undoTidy, workspace: space) }
            })
        } else { host.model.feedback.show(message) }
        return true
    }
}

/// The command bar's list height: the rows it shows (with section headings), capped so the bar stays inside the window.
enum ChromiumPaletteHeight {
    /// The list's own padding: the last row's gap plus this is what separates it from the footer's divider.
    static let listPadding: (top: Double, bottom: Double) = (8, 3)
    static let emptyHeight = 64.0
    /// Rows are blocks of one pitch (highlight 45 + gap 5), headings one block each; the footer is outside the list.
    static func content(count: Int, headings: Int) -> Double {
        typealias M = ChromiumWindowMetrics
        return Double(count) * (Double(M.commandRowHeight) + Double(M.commandRowSpacing)) + Double(headings) * Double(M.commandSectionHeight)
            + listPadding.top + listPadding.bottom
    }
    static func fitted(count: Int, headings: Int, viewportHeight: Double, top: Double, footer: Bool) -> Double {
        typealias M = ChromiumWindowMetrics
        guard count > 0 else { return emptyHeight }
        let chrome = Double(M.commandBarHeader) + (footer ? Double(M.commandFooterHeight) : 0) + 24
        let full = content(count: count, headings: headings)
        let cap = max(0, min(Double(M.commandListMax), viewportHeight - top - chrome))
        if full <= cap { return full }
        return snapped(cap)
    }
    /// A capped list shows whole rows: the height is the list's padding plus a whole number of row blocks, so the last visible
    /// row is never cut at the scroll edge. (Section headings are not row blocks; with them the edge can still fall in a heading.)
    static func snapped(_ height: Double) -> Double {
        typealias M = ChromiumWindowMetrics
        let pitch = Double(M.commandRowHeight) + Double(M.commandRowSpacing)
        let padding = listPadding.top + listPadding.bottom
        let rows = ((height - padding) / pitch).rounded(.down)
        return rows >= 1 ? padding + rows * pitch : height
    }
}
