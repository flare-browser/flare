import Foundation
import Darwin
import AppKit

/// The local model call behind Instant Links result folders and topic Tidy Tabs: endpoint, model, instructions, prompt.
/// Tests replace it; nothing else does, so no test reaches a model or the network.
var chromiumLocalModel: (String, String, String, String) async -> Result<String, AssistantError> = AssistantClient.generateWithLocalModel

/// The tab order and topic sections from before the last Tidy Tabs in a Space, for one Undo.
private struct ChromiumTidyUndo: Equatable {
    var ids: [UUID]
    var topics: [TabTopic]
}

/// Chromium owns live pages. This adapter reuses Flare's domain and stores for
/// shared layout and window-owned selection; it never creates a web view.
private final class ChromiumLayoutOwner {
    let directory: URL
    let store: DocumentStore<SharedBrowserDocument>
    var document: SharedBrowserDocument
    var windows: [UUID: WindowSelectionDocument] = [:]
    /// The window that last asked for its layout: the one the user is working in, for panels that cannot name their window.
    var activeWindow: UUID?
    var loadProblem: String?
    var documentStored = false
    /// The claimed primary identity, the open windows in registration order, and saved additional windows that
    /// have not been claimed yet this launch.
    var primaryWindow: UUID?
    var openOrder: [UUID] = []
    var pendingRestores: [UUID] = []
    var savedFrames: [String: [Double]] = [:]
    /// The profile of each saved window waiting to be restored; windows not listed were Default.
    var savedProfiles: [UUID: UUID] = [:]
    /// Tab order before the last Tidy Tabs in each Space, for one Undo. Kept for this launch only.
    var tidyUndo: [UUID: ChromiumTidyUndo] = [:]
    /// Origins this launch sent Site Style CSS to: only their pages can hold styles that a change must remove.
    var boostStyledOrigins = Set<String>()
    lazy var preferenceStore = DocumentStore<ChromiumPreferences>(directory: directory)
    /// Flare's own settings document in this data root. The Chromium preview reads and writes only its Powerups and
    /// assistant fields; an unreadable file is preserved by the store on the next save.
    lazy var settingsStore = SettingsStore(directory: directory)
    /// Flare's profiles and their Space assignments, shared with the WebKit document model. A Chromium window belongs to
    /// one profile (its CEF request context); a Space shows only in windows of its profile.
    lazy var profileStore = DocumentStore<ProfileDocument>(directory: directory)
    lazy var profileState: Result<ProfileDocument, ChromiumLayoutFailure> = {
        switch profileStore.load() {
        case .none: return .success(ProfileDocument())
        case .loaded(let saved): return .success(saved)
        case .unreadable(let reason): return .failure(ChromiumLayoutFailure(code: "unreadable", message: "Profiles cannot be read: \(reason). The original file was not changed."))
        }
    }()
    /// The profile each open window was registered with; absent means Default.
    var windowProfiles: [UUID: UUID] = [:]
    /// Local-model requests the owner is waiting on. A newer request, a closed window or the setting turning off drops the
    /// answer; nothing is created when the model is unavailable or answers nonsense.
    var folderTask: Task<Void, Never>?
    var folderGeneration = 0
    var folderWindow: UUID?
    /// Tells the window's native shell something that happened after its request returned: a message, and optionally a
    /// page to show. Posted as `FlareLayoutNotice` with `window`, `text`, `failed` and `open` (a page ID) keys.
    func announce(_ window: UUID, _ text: String, failed: Bool = false, open: UUID? = nil, openAll: [UUID] = []) {
        var info: [String: Any] = ["window": window.uuidString, "text": text, "failed": failed]
        if let open { info["open"] = open.uuidString }
        if !openAll.isEmpty { info["openAll"] = openAll.map(\.uuidString) }
        NotificationCenter.default.post(name: Notification.Name("FlareLayoutNotice"), object: nil, userInfo: info)
    }
    /// One shared-layout change from outside a request (an answer that arrives later): saved before it is published.
    func commitShared(_ change: (inout BrowserModel) throws -> Void) throws {
        var next = document
        try change(&next.layout)
        next.splits = next.splits.reconciled(with: next.layout)
        next = next.sanitized(reusing: document)
        try store.save(next, sanitized: true)
        document = next
        NotificationCenter.default.post(name: Notification.Name("FlareLayoutDidChange"), object: nil)
    }
    /// Stores the user's shortcut changes in Flare's settings and returns what was kept. Entries the settings sanitizer would
    /// not accept (an over-long name, a binding that would replace typing) are dropped, and the answer shows it.
    func saveShortcuts(_ overrides: [String: KeyBinding]) throws -> [String: KeyBinding] {
        var next = settings
        next.shortcutOverrides = overrides
        next = next.sanitized()
        guard next.shortcutOverrides.count <= 256 else { throw ChromiumLayoutFailure(code: "request", message: "Too many shortcut changes.") }
        try settingsStore.save(next)
        settings = next
        NotificationCenter.default.post(name: Notification.Name("FlareShortcutsDidChange"), object: nil, userInfo: ["overrides": next.shortcutOverrides])
        return next.shortcutOverrides
    }
    /// Stores the site searches in Flare's settings (the same `settings.json` list the WebKit app edits) and returns what was
    /// kept. The command bar reads `settings.siteSearches` on every query, so the change applies at once. Returns the problem
    /// when the list is refused or cannot be written; nothing changes then.
    func saveSiteSearches(_ list: [SiteSearch]) -> String? {
        var next = settings
        next.siteSearches = list
        next = next.sanitized()
        guard next.siteSearches == list else { return "That list of site searches is not valid." }
        do { try settingsStore.save(next) } catch { return "Flare could not save the site searches: \(error.localizedDescription)" }
        settings = next
        return nil
    }
    /// Stores the local model's address and name in Flare's settings (the same `settings.json` keys the WebKit app edits). The
    /// next request reads them, so a change applies without a relaunch. Returns the problem when the pair is refused (the
    /// loopback rule, an invalid name) or cannot be written; nothing changes then.
    func saveAssistant(endpoint: String, model: String) -> String? {
        if case .failure(let reason) = ChromiumAssistantRules.endpoint(endpoint) { return reason.description }
        if case .failure(let reason) = ChromiumAssistantRules.model(model) { return reason.description }
        var next = settings
        next.assistantEndpoint = endpoint
        next.assistantModel = model
        next = next.sanitized()
        guard next.assistantEndpoint == endpoint.trimmingCharacters(in: .whitespacesAndNewlines),
              next.assistantModel == model.trimmingCharacters(in: .whitespacesAndNewlines) else { return "That endpoint or model name is too long." }
        do { try settingsStore.save(next) } catch { return "Flare could not save the assistant settings: \(error.localizedDescription)" }
        settings = next
        return nil
    }
    /// A topic Tidy Tabs waiting for the local model. A newer tidy, a closed window or the setting turning off drops it.
    var topicTask: Task<Void, Never>?
    var topicGeneration = 0
    var topicWindow: UUID?
    func cancelTopicTidy() {
        topicGeneration += 1
        topicTask?.cancel()
        topicTask = nil
        topicWindow = nil
    }
    var titleTask: Task<Void, Never>?
    var titleGeneration = 0
    func cancelTitleRefinement() {
        titleGeneration += 1
        titleTask?.cancel()
        titleTask = nil
    }
    /// Asks the local model about `pages` (the pinned pages and Favorites whose names stay long). `plain` holds the names the
    /// plain shortening just gave. The model's names replace only those names: a page renamed, unpinned or undone meanwhile
    /// is left alone, and a newer tidy, Undo or the setting turning off drops the answer.
    func startTitleRefinement(space: UUID, window: UUID, pages: [SavedPage], plain: [UUID: String]) {
        let generation = titleGeneration
        let endpoint = settings.assistantEndpoint, name = settings.assistantModel
        let generate = chromiumLocalModel
        announce(window, "Refining \(pages.count) title\(pages.count == 1 ? "" : "s") with your local model…")
        titleTask = Task { @MainActor [weak self] in
            let reply = await generate(endpoint, name, TitleRefinement.instructions, TitleRefinement.prompt(pages))
            guard !Task.isCancelled, let self, self.titleGeneration == generation, self.settings.tidyTitlesByModel else { return }
            self.titleTask = nil
            var refined: [UUID: String]?
            var reason = "your local model is unavailable"
            switch reply {
            case .success(let text): refined = TitleRefinement.parse(text, pages: pages); reason = "your local model's answer wasn't usable"
            case .failure(let error): reason = error.errorDescription ?? reason
            }
            let current = (refined ?? [:]).filter { id, _ in
                guard let page = self.document.layout.savedPage(id) else { return false }
                return (page.customTitle ?? "") == (plain[id] ?? "")
            }
            guard !current.isEmpty else {
                return self.announce(window, plain.isEmpty ? "Titles unchanged: \(reason)." : "Kept the shorter titles: \(reason).")
            }
            var stored: [UUID: String] = [:]
            do {
                try self.commitShared { layout in
                    for (id, name) in current { try layout.rename(id, to: name); stored[id] = layout.savedPage(id)?.customTitle ?? name }
                }
            } catch { return self.announce(window, "Titles were not refined: \(error.localizedDescription)", failed: true) }
            self.titleUndo[space] = (self.titleUndo[space] ?? [:]).filter { stored[$0.key] == nil }.merging(stored) { _, new in new }
            self.announce(window, "Refined \(stored.count) title\(stored.count == 1 ? "" : "s") with your local model. Undo is in the sidebar.")
        }
    }
    /// Asks the local model for topic groups and applies them as one reorder (Undo restores order and topics). If the model
    /// is unavailable or answers nonsense, tabs are grouped by website instead and the person is told why.
    func startTopicTidy(space: UUID, window: UUID, tabs: [TabRecord], topics topicsBefore: [TabTopic]) {
        cancelTopicTidy()
        let generation = topicGeneration
        topicWindow = window
        let before = tabs.map(\.id)
        let endpoint = settings.assistantEndpoint, name = settings.assistantModel
        let generate = chromiumLocalModel
        announce(window, "Tidying tabs by topic…")
        topicTask = Task { @MainActor [weak self] in
            let reply = await generate(endpoint, name, TopicTidying.instructions, TopicTidying.prompt(tabs))
            guard !Task.isCancelled, let self, self.topicGeneration == generation, self.settings.tidyByTopic else { return }
            defer { if self.topicGeneration == generation { self.topicTask = nil; self.topicWindow = nil } }
            // The Space must be as it was when the model was asked.
            guard self.document.layout.workspace(space)?.tabs.map(\.id) == before else {
                return self.announce(window, "Tabs changed while tidying; nothing was moved.")
            }
            var groups: [TopicTidying.Group]?
            var reason = "the local model is unavailable"
            switch reply {
            case .success(let text): groups = TopicTidying.parse(text, tabs: tabs, maxBadFraction: TopicTidying.maxBadFraction); reason = "the local model's answer wasn't usable"
            case .failure(let error): reason = error.errorDescription ?? reason
            }
            guard let groups else {
                let order = TabTidying.order(tabs)
                if order != before || !topicsBefore.isEmpty {
                    do {
                        try self.commitShared { try $0.reorderRegularTabs(in: space, ids: order); try $0.setTabTopics([], in: space) }
                        self.tidyUndo[space] = ChromiumTidyUndo(ids: before, topics: topicsBefore)
                    } catch { return self.announce(window, "Tabs were not grouped: \(error.localizedDescription)", failed: true) }
                }
                return self.announce(window, "Grouped by website instead: \(reason).")
            }
            let sections = groups.map { TabTopic(label: $0.label, ids: $0.ids) }
            do {
                try self.commitShared { try $0.reorderRegularTabs(in: space, ids: groups.flatMap(\.ids)); try $0.setTabTopics(sections, in: space) }
                self.tidyUndo[space] = ChromiumTidyUndo(ids: before, topics: topicsBefore)
            } catch { return self.announce(window, "Tabs were not grouped: \(error.localizedDescription)", failed: true) }
            self.announce(window, "Grouped by topic: \(groups.map(\.label).joined(separator: ", ")). Undo is in the sidebar.")
        }
    }
    /// Command bar results that split the selected page with a page of another Space of the same profile: offered, as the
    /// WebKit command bar offers this Space's pages, when the text mentions "split". Choosing one moves the page here first.
    static let suggestionsOffForThisLaunch = ProcessInfo.processInfo.arguments.contains("--flare-no-search-suggestions")
    static let maxCrossSpaceSplits = 24
    /// Open tabs, actions and splits (this Space's and other Spaces') rank above the engine's web suggestions; order within each group is kept.
    static func localFirst(_ items: [ChromiumPaletteItem]) -> [ChromiumPaletteItem] {
        items.filter { $0.kind != PaletteKind.suggestion.rawValue } + items.filter { $0.kind == PaletteKind.suggestion.rawValue }
    }
    func crossSpaceSplits(_ typed: String, model: BrowserModel) -> [ChromiumPaletteItem] {
        let tokens = SearchText.tokens(typed)
        guard tokens.contains(where: { $0.contains("split") }), let target = model.currentWorkspace.selectedID else { return [] }
        let rest = tokens.filter { !$0.contains("split") }.joined(separator: " ")
        let profile = profileID(of: model.selectedWorkspaceID)
        var items: [ChromiumPaletteItem] = []
        for space in model.workspaces where space.id != model.selectedWorkspaceID && profileID(of: space.id) == profile {
            let saved: [(id: UUID, title: String, url: String)] = (space.favorites + space.pinnedPages).map { ($0.id, $0.displayTitle, $0.url) }
            let open: [(id: UUID, title: String, url: String)] = space.tabs.compactMap { tab in tab.url.map { (tab.id, tab.title, $0) } }
            let pages = saved + open
            for page in pages where SearchText.matches(rest, in: [page.title, page.url, space.name])
                && document.splits.placementProblem(.item(page.id), beside: target, model: model) == nil {
                for direction in SplitDirection.allCases {
                    guard items.count < Self.maxCrossSpaceSplits else { return items }
                    items.append(ChromiumPaletteItem(id: "command:split-\(page.id)-\(direction)-space", kind: PaletteKind.command.rawValue, label: PaletteKind.command.label,
                                                     title: "Split \(direction.rawValue): \(page.title.isEmpty ? "Page" : page.title)", subtitle: "Existing tab • \(space.name)", shortcut: nil,
                                                     symbol: BrowserAction.splitRight.symbol ?? PaletteKind.command.symbol, intent: "Move here and split",
                                                     step: .init(operation: "splitFromSpace", record: page.id, name: direction.rawValue)))
                }
            }
        }
        return items
    }
    /// The idle sweep's plan for the pages the shell reports, with each Space's own Auto-Archive interval.
    func idlePlan(_ request: ChromiumLayoutRequest, now: Date) -> ChromiumIdlePlan {
        let pages = request.pages ?? []
        let viewing = Set(windows.values.compactMap { $0.projecting(document.layout).selectedID })
        return ChromiumTabUnloading.plan(pages: pages, playing: Set(media.playing(in: pages.map(\.browser))), model: document.layout,
                                         splits: document.splits, viewing: viewing, now: now,
                                         unloadAfter: request.seconds, sleepAfter: settings.spaceSleep,
                                         visibleSpaces: Set(windows.values.map { $0.projecting(document.layout).selectedWorkspaceID }),
                                         interval: { self.activeSettings(workspace: $0, isPrivate: false).autoArchive })
    }
    /// Tab unloading and Auto-Archive. `idlePlan` only answers; `archiveInactive` archives the tabs in `ids` that are still
    /// due (the shell has asked their pages about edited fields in between) and tells the first open window.
    func idleReply(_ request: ChromiumLayoutRequest) throws -> ChromiumLayoutReply? {
        guard request.operation == .idlePlan || request.operation == .archiveInactive else { return nil }
        guard (request.pages?.count ?? 0) <= 4096, request.seconds.map({ $0.isFinite && $0 >= 0 }) ?? true else {
            throw ChromiumLayoutFailure(code: "request", message: "The open pages were not understood.")
        }
        let now = request.now.map { Date(timeIntervalSince1970: $0) } ?? Date()
        var reply = ChromiumLayoutReply(ok: true)
        var plan = idlePlan(request, now: now)
        if request.operation == .idlePlan {
            reply.script = PageActivityScript.editedFields
        } else {
            let chosen = Set(request.ids ?? [])
            let due = plan.archive.filter(chosen.contains)
            if !due.isEmpty {
                try commitShared { layout in for id in due { _ = try layout.archive(id, reason: .inactive, now: now) } }
                if let window = openOrder.first {
                    announce(window, "Archived \(due.count) inactive \(due.count == 1 ? "tab" : "tabs"). Find \(due.count == 1 ? "it" : "them") in Library ▸ Archive.")
                }
            }
            plan = ChromiumIdlePlan(archive: due)
        }
        reply.idle = plan
        return reply
    }
    func cancelResultFolder() {
        folderGeneration += 1
        folderTask?.cancel()
        folderTask = nil
        folderWindow = nil
    }
    /// The model proposes searches for the request; they are validated and the folder is made in the Space the request was
    /// typed in. A newer request or a closed window drops the answer.
    func startResultFolder(subject: String, window: UUID, workspace: UUID) {
        cancelResultFolder()
        let generation = folderGeneration
        folderWindow = window
        let tabAtRequest = windows[window]?.projecting(document.layout).selectedID
        let endpoint = settings.assistantEndpoint, name = settings.assistantModel
        let generate = chromiumLocalModel
        folderTask = Task { @MainActor [weak self] in
            let reply = await generate(endpoint, name, ResultFolderRequest.instructions, ResultFolderRequest.prompt(subject: subject))
            guard !Task.isCancelled, let self, self.folderGeneration == generation else { return }
            self.folderTask = nil; self.folderWindow = nil
            guard self.settings.instantLinks else { return }
            func fail(_ reason: String) { self.announce(window, "No folder was created: \(reason)", failed: true) }
            let text: String
            switch reply {
            case .failure(let error): return fail(error.errorDescription ?? "the local model didn't answer.")
            case .success(let value): text = value
            }
            guard let plan = ResultFolderRequest.parse(text, subject: subject) else {
                return fail("the local model didn't suggest at least two usable searches.")
            }
            let items = plan.queries.compactMap { query in InstantLink.url(for: query).map { (query: query, url: $0) } }
            guard items.count == plan.queries.count, self.document.layout.workspace(workspace) != nil else {
                return fail("the Space changed or a search was unusable.")
            }
            var folder: UUID?
            do { try self.commitShared { folder = try $0.addResultFolder(named: plan.title, items: items, in: workspace) } }
            catch { return fail(error.localizedDescription) }
            // Show the links only if the person is still where they asked; otherwise leave their page alone.
            let now = self.windows[window]?.projecting(self.document.layout)
            let stayed = now?.selectedID == tabAtRequest && now?.selectedWorkspaceID == workspace
            let pages = folder.flatMap { self.document.layout.folder($0)?.children.pages.map(\.id) } ?? []
            self.announce(window, "Created “\(plan.title)” with \(items.count) links from your local model's searches.", open: stayed ? pages.first : nil, openAll: stayed ? pages : [])
        }
    }
    /// Flare's settings as they apply in `workspace`: its profile's own choices over Flare's. Private windows use Flare's.
    func activeSettings(workspace: UUID, isPrivate: Bool) -> AppSettings {
        settings(profile: profileID(of: workspace), isPrivate: isPrivate)
    }
    /// Flare's settings as they apply in windows of `profile` (nil is Default, which has no choices of its own). A window
    /// belongs to one profile here, so this is what its request context uses. Private windows use Flare's.
    func settings(profile: UUID?, isPrivate: Bool) -> AppSettings {
        guard !isPrivate, let profile else { return settings }
        return settings.applying((try? profileState.get())?.profiles.first { $0.id == profile }?.settings)
    }
    lazy var downloads = ChromiumDownloads(directory: directory)
    /// What each open page's media is doing, for the sidebar's media row.
    var media = ChromiumMediaTracker()
    /// Per-site choices: the Default profile's file is the data root's own `sites.json`; a profile has its own, so one
    /// profile's Allow never reaches another. Private windows share one in-memory model that writes nothing.
    @MainActor lazy var siteStore: SitePreferencesModel = {
        let model = SitePreferencesModel(store: DocumentStore<SitePreferencesDocument>(directory: directory))
        model.retryPendingProfileClears()
        return model
    }()
    @MainActor lazy var privateSites = SitePreferencesModel(store: nil)
    @MainActor func sites(profile: UUID?, isPrivate: Bool) -> SitePreferencesModel {
        let model = isPrivate ? privateSites : siteStore.forProfile(profile)
        observeNotifications(of: model, profile: profile, isPrivate: isPrivate)
        return model
    }
    /// Chromium keeps its own copy of a site's notification answer, and it stops asking Flare once it holds one. Whenever Flare's
    /// answer for an origin changes (a prompt, the Site Settings window, Reset in the site list), `siteSync` tells the native
    /// side the new value ("allow", "block" or "ask") so Chromium's copy never outlives Flare's.
    var siteSync: ((String, String, UUID?, Bool) -> Void)?
    private var notificationAnswers: [ObjectIdentifier: [String: String]] = [:]
    @MainActor private func observeNotifications(of model: SitePreferencesModel, profile: UUID?, isPrivate: Bool) {
        let key = ObjectIdentifier(model)
        func answers() -> [String: String] { model.document.sites.compactMapValues { $0.notifications?.rawValue } }
        guard notificationAnswers[key] == nil else { return }
        notificationAnswers[key] = answers()
        model.addObserver { [weak self, weak model] in
            guard let self, let model else { return }
            let before = self.notificationAnswers[key] ?? [:], after = model.document.sites.compactMapValues { $0.notifications?.rawValue }
            self.notificationAnswers[key] = after
            for origin in Set(before.keys).union(after.keys) where before[origin] != after[origin] { self.siteSync?(origin, after[origin] ?? "ask", profile, isPrivate) }
        }
    }
    func settingsInfo(profile: UUID?) throws -> ChromiumSettingsInfo {
        let own = try profileState.get().profiles.first { $0.id == profile }?.settings
        return ChromiumSettingsInfo(own: own, flare: .init(settings), effective: .init(settings(profile: profile, isPrivate: false)))
    }
    func profileID(of workspace: UUID) -> UUID? { (try? profileState.get())?.profile(for: workspace)?.id }
    /// Where restoring `entry` puts it (the model's `restore` rule): its own Space while that exists, else the window's.
    private func landing(of entry: ArchivedTab, in model: BrowserModel) -> UUID {
        model.workspace(entry.workspaceID) != nil ? entry.workspaceID : model.selectedWorkspaceID
    }
    /// The newest closed tab `window` may reopen. The Archive is shared by every profile and Reopen Closed Tab restores into
    /// the tab's own Space, so a tab whose Space uses another profile than the window's is skipped: reopening it here would
    /// switch this window to that Space and load the page with this window's cookies.
    func reopenable(in model: BrowserModel, window: UUID) -> ArchivedTab? {
        let profile = windowProfiles[window]
        return model.archive.last { $0.reason.isReopenable && profileID(of: landing(of: $0, in: model)) == profile }
    }
    lazy var settings: AppSettings = { if case .loaded(let saved) = settingsStore.load() { return saved }; return AppSettings() }()
    lazy var preferences: ChromiumPreferences = { if case .loaded(let saved) = preferenceStore.load() { return saved }; return ChromiumPreferences() }()
    /// Names the last Tidy Titles gave in each Space, so Undo clears only names Flare made and the user kept.
    var titleUndo: [UUID: [UUID: String]] = [:]
    /// Site Styles live beside the layout in this data root. CSS applies after load (`boostStyle`); JavaScript at document start (`boostScripts`).
    lazy var boostStore = DocumentStore<BoostDocument>(directory: directory)
    lazy var boostState: Result<BoostDocument, ChromiumLayoutFailure> = {
        switch boostStore.load() {
        case .none: return .success(BoostDocument())
        case .loaded(let value): return .success(value)
        case .unreadable(let reason): return .failure(ChromiumLayoutFailure(code: "unreadable", message: "Site Styles cannot be read: \(reason). The original file was not changed."))
        }
    }()
    private var imports: [UUID: (UUID, BrowserImporter.Preview)] = [:]
    /// One immutable candidate per window. Native views apply this exact tree before committing it.
    private struct PreparedSplit {
        var token: UUID
        var expected: SplitDocument
        var proposed: SplitDocument
        var source: UUID
        var target: UUID
        var direction: SplitDirection
        var workspace: UUID
    }
    private var preparedSplits: [UUID: PreparedSplit] = [:]
    /// Splits showing only their focused pane, by group. Kept for this launch: the saved layout holds the weights.
    var expandedSplits: [UUID: SplitExpansion] = [:]

    /// The selected split of a window and whether it is expanded: the expansion counts only while the saved layout is
    /// still the one expanding produced, so dragging a divider or changing the split ends it.
    func splitFacts(_ model: BrowserModel) -> (hasSplit: Bool, expanded: Bool) {
        guard let group = document.splits.group(containing: model.currentWorkspace.selectedID, in: model.currentWorkspace.id) else { return (false, false) }
        return (true, expandedSplits[group.id].map { $0.expanded == group.root } ?? false)
    }

    /// The tabs of the current Space that are panes of a split.
    func splitMembers(_ model: BrowserModel) -> [UUID] {
        document.splits.groups.filter { $0.workspaceID == model.currentWorkspace.id }.flatMap(\.tabIDs)
    }

    /// Each split of the current Space, its member pages in pane order (the sidebar's split pill).
    func splitGroups(_ model: BrowserModel) -> [[UUID]] {
        document.splits.groups.filter { $0.workspaceID == model.currentWorkspace.id }.map(\.tabIDs)
    }

    /// The Space theme of the active window as the sidebar draws it (nil while the interface is Monochrome or no window is open).
    var activeTheme: WorkspaceTheme? { activeWindow.flatMap(theme(window:)) }

    /// The Space theme of one window as its sidebar draws it: the Space that window shows, not whichever window was last active
    /// (nil while the interface is Monochrome or the window is unknown).
    func theme(window id: UUID) -> WorkspaceTheme? {
        guard !settings.monochromeInterface, let selection = windows[id] else { return nil }
        let space = selection.projecting(document.layout).currentWorkspace
        return space.theme ?? settings.inheritedWorkspaceTheme(for: space)
    }

    /// What the Library over `window` shows; nil once that window is closed.
    func libraryData(window: UUID) -> ChromiumLibraryData? {
        guard let selection = windows[window] else { return nil }
        let profiles = try? profileState.get()
        // The saved ledger (a private window has no Library) and the layout's archive, so the Library lists them inline.
        return ChromiumLibraryProjection.data(layout: document.layout, current: selection.projecting(document.layout).selectedWorkspaceID,
                                              profiles: profiles, settings: settings,
                                              downloads: downloads.ledger(isPrivate: false).records, archived: document.layout.archive,
                                              downloadRows: downloads.ledger(isPrivate: false).rows(),
                                              boosts: (try? boostState.get().boosts.map(ChromiumBoostInfo.init)) ?? [])
    }

    /// The Settings window's save: the whole settings value, checked by `ChromiumSettingsRules`, written through the one
    /// settings store and published. Returns nil when saved (or unchanged), else why nothing changed.
    func saveAllSettings(_ proposed: AppSettings) -> String? {
        let before = settings
        let next: AppSettings
        do { next = try ChromiumSettingsRules.accept(proposed, current: before) }
        catch let failure as ChromiumLayoutFailure { return failure.message }
        catch { return error.localizedDescription }
        guard next != before else { return nil }
        do { try settingsStore.save(next) } catch { return "Flare could not save the settings: \(error.localizedDescription)" }
        settings = next
        NotificationCenter.default.post(name: Notification.Name("FlareLayoutDidChange"), object: nil)
        if next.shortcutOverrides != before.shortcutOverrides {
            NotificationCenter.default.post(name: Notification.Name("FlareShortcutsDidChange"), object: nil, userInfo: ["overrides": next.shortcutOverrides])
        }
        if next.quickWindowHotKey != before.quickWindowHotKey { applyQuickWindowShortcut() }
        if next.effectiveIconStyle != before.effectiveIconStyle, Thread.isMainThread, NSApp != nil, let image = ChromiumAppIcon.image(next.effectiveIconStyle) {
            MainActor.assumeIsolated { NSApp.applicationIconImage = image }
            ChromiumAppIcon.customizedThisRun = true
        }
        return nil
    }

    /// The global Quick Window shortcut: nil until the native shell starts it, and nil again after quit.
    var quickWindowHotKey: ChromiumQuickWindowHotKey?
    var quickWindowProblem: String? { MainActor.assumeIsolated { quickWindowHotKey?.problem } }
    /// Registers the saved shortcut (nothing when it is Off or the shell has not started one).
    func applyQuickWindowShortcut() {
        MainActor.assumeIsolated { quickWindowHotKey?.apply(settings.quickWindowHotKey) }
    }

    /// Saves one group's layout through the divider-weight path's own check and save.
    private func saveSplitRoot(_ root: SplitNode, group index: Int, restore: SplitNode? = nil) throws {
        var next = document
        next.splits.groups[index].root = root
        next.splits.groups[index].restoreRoot = restore
        try store.save(next)
        document = next
        NotificationCenter.default.post(name: NSNotification.Name("FlareLayoutDidChange"), object: nil)
    }

    /// Expand Current Split moves with the focus: choosing another pane of an expanded split expands that pane, and
    /// choosing a page outside the split restores it.
    private func followExpansion(from old: BrowserModel, to new: BrowserModel) throws {
        guard let previous = old.currentWorkspace.selectedID else { return }
        for (id, expansion) in expandedSplits {
            guard let index = document.splits.groups.firstIndex(where: { $0.id == id }), document.splits.groups[index].root == expansion.expanded else {
                expandedSplits.removeValue(forKey: id); continue
            }
            guard expansion.expanded.contains(previous) else { continue }
            let focus = new.currentWorkspace.id == document.splits.groups[index].workspaceID ? new.currentWorkspace.selectedID : nil
            if let focus, expansion.expanded.contains(focus) {
                guard focus != previous, let root = SplitExpansion.expanding(expansion.restore, toward: focus) else { continue }
                try saveSplitRoot(root, group: index, restore: expansion.restore)
                expandedSplits[id] = SplitExpansion(restore: expansion.restore, expanded: root)
            } else {
                try saveSplitRoot(expansion.restore, group: index)
                expandedSplits.removeValue(forKey: id)
            }
        }
    }

    init(directory: URL) {
        self.directory = directory
        store = DocumentStore(directory: directory)
        document = SharedBrowserDocument(layout: .fresh(), splits: SplitDocument())
        switch store.load() {
        case .none: break
        case .loaded(let value):
            document = value; documentStored = true
            // A split saved while expanded is still expanded after a restart: rebuild its Restore from the saved layout.
            for group in document.splits.groups { if let expansion = group.expansion { expandedSplits[group.id] = expansion } }
        case .unreadable(let reason): loadProblem = reason
        }
        // Tab activity and page titles are saved a moment later on a background queue; quitting writes what is waiting.
        terminationObserver = NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [store, weak self] _ in
            store.flush()
            if let self { for selection in self.selectionStores.values { selection.flush() } }
        }
    }
    deinit {
        if let terminationObserver { NotificationCenter.default.removeObserver(terminationObserver) }
        store.flush()
        for selection in selectionStores.values { selection.flush() }
    }
    private var terminationObserver: NSObjectProtocol?

    /// Moves every other window whose selected Space is gone to `fallback` and saves it. A save that fails keeps the
    /// in-memory selection (the next launch projects onto a live Space anyway) and is logged.
    func reconcileOtherWindows(except window: UUID, fallback: UUID?) {
        for (id, selection) in windows where id != window {
            let fixed = selection.reconciled(with: document.layout, fallback: fallback)
            guard fixed != selection else { continue }
            windows[id] = fixed
            do { try selectionStore(id).save(fixed) }
            catch { fputs("Flare: window selection after Space delete not saved: \(error.localizedDescription)\n", stderr) }
        }
    }
    /// One store per window, kept for the launch: a new store forgot its last write and re-read and re-checked the file
    /// before every save.
    func selectionStore(_ id: UUID) -> DocumentStore<WindowSelectionDocument> {
        if let store = selectionStores[id] { return store }
        let store = DocumentStore<WindowSelectionDocument>(directory: directory.appendingPathComponent("windows", isDirectory: true)
            .appendingPathComponent(id.uuidString, isDirectory: true))
        selectionStores[id] = store
        return store
    }
    var selectionStores: [UUID: DocumentStore<WindowSelectionDocument>] = [:]

    func execute(_ request: ChromiumLayoutRequest) throws -> ChromiumLayoutReply {
        if let loadProblem { throw ChromiumLayoutFailure(code: "unreadable", message: "The shared layout cannot be read: \(loadProblem). The original file was not changed.") }
        let window = request.window
        if request.sidebar == true, windows[window] != nil { activeWindow = window }
        if request.operation == .nativeWindow {
            var id = window
            if request.primary == true {
                let identities = DocumentStore<ChromiumWindowIdentity>(directory:directory)
                switch identities.load() {
                case .none: try identities.save(ChromiumWindowIdentity(primary:window))
                case .loaded(let saved):
                    id = saved.primary
                    // Saved additional windows are offered only when the caller restores the previous session.
                    if request.restore == true { pendingRestores = saved.additional; savedFrames = saved.frames; savedProfiles = saved.profiles }
                case .unreadable(let reason): throw ChromiumLayoutFailure(code:"unreadable",message:"The native window identity cannot be read: \(reason). Its original file was not changed.")
                }
                primaryWindow = id
            } else if let saved = pendingRestores.first(where: { windows[$0] == nil && savedProfiles[$0] == request.profile }) {
                // A window claims a saved identity only of its own profile.
                pendingRestores.removeAll { $0 == saved }
                id = saved
            }
            var opening = request
            opening.operation = .openWindow
            opening.window = id
            var result = try execute(opening)
            if let profile = request.profile { windowProfiles[id] = profile } else { windowProfiles[id] = nil }
            // A window opened for a Space of its profile starts on that Space.
            if let space = request.target {
                var selecting = request
                selecting.operation = .selectWorkspace; selecting.window = id; selecting.id = space; selecting.target = nil
                result = try execute(selecting)
            }
            result.id = id
            if request.primary == true, !pendingRestores.isEmpty {
                // Default windows reopen through Chrome's New Window; each profile window is opened in its profile.
                let profiled = pendingRestores.compactMap { savedProfiles[$0] }
                result.restoreWindows = pendingRestores.count - profiled.count
                if !profiled.isEmpty { result.restoreProfiles = profiled }
            }
            if let saved = savedFrames.removeValue(forKey: id.uuidString) {
                result.frame = ChromiumWindowPlacement.placed(saved, onScreens: request.screens ?? [])
            }
            return result
        }
        if request.operation == .openWindow {
            if windows[window] == nil {
                guard windows.count < WindowDocument.maxWindows else { throw ChromiumLayoutFailure(code: "capacity", message: "Close a browser window before opening another.") }
                let initial: WindowSelectionDocument
                let needsSelectionSave: Bool
                // A deferred selection write (tab or Space switch) is newer than the file.
                selectionStore(window).flush()
                switch selectionStore(window).load() {
                case .none: initial = WindowSelectionDocument(model: document.layout); needsSelectionSave = true
                case .loaded(let value): initial = value; needsSelectionSave = false
                case .unreadable(let reason): throw ChromiumLayoutFailure(code: "unreadable", message: "This window's selection cannot be read: \(reason). Its original file was not changed.")
                }
                if !documentStored { try store.save(document); documentStored = true }
                // Save the initial selection before registration. Otherwise a
                // window with no later clicks inherits another window's Space
                // after process exit, even though it never selected that Space.
                if needsSelectionSave { try selectionStore(window).save(initial) }
                windows[window] = initial
                openOrder.append(window)
            }
            return reply(window: window)
        }
        if let reply = try boostReply(request) { return reply }
        if let reply = try idleReply(request) { return reply }
        // Quit: the engine's `terminate:` never posts willTerminate, so titles, addresses and activity times still waiting for
        // their deferred write are written here, before any window closes.
        if request.operation == .saveWindowSession { store.flush(); for selection in selectionStores.values { selection.flush() }; try saveWindowSession(frames: request.frames ?? [:]); return ChromiumLayoutReply(ok: true) }
        guard let selection = windows[window] else { throw ChromiumLayoutFailure(code: "window", message: "Open this window before changing its layout.") }
        if request.operation == .closeWindow {
            store.flush()
            if folderWindow == window { cancelResultFolder() }
            if topicWindow == window { cancelTopicTidy() }
            try selectionStore(window).save(selection)
            windows.removeValue(forKey: window)
            openOrder.removeAll { $0 == window }
            windowProfiles.removeValue(forKey: window)
            imports.removeValue(forKey: window)
            preparedSplits.removeValue(forKey: window)
            return ChromiumLayoutReply(ok: true)
        }
        if request.operation == .snapshot { return reply(window: window, includeArchive: true) }
        if request.operation == .setSplitWeights {
            guard let expected = request.expectedGroup,
                  let index = document.splits.groups.firstIndex(where: { $0.id == expected.id }),
                  document.splits.groups[index] == expected else {
                throw ChromiumLayoutFailure(code: "staleSplit", message: "This split changed before its size could be saved.")
            }
            guard expected.workspaceID == selection.projecting(document.layout).selectedWorkspaceID else {
                throw ChromiumLayoutFailure(code: "split", message: "That split is not in this window's Space.")
            }
            guard let branch = request.id, let weights = request.weights,
                  let root = expected.root.settingWeights(weights, branch: branch) else {
                throw ChromiumLayoutFailure(code: "split", message: "Choose a split divider and valid pane sizes.")
            }
            var next = document
            next.splits.groups[index].root = root
            try store.save(next)
            document = next
            NotificationCenter.default.post(name: NSNotification.Name("FlareLayoutDidChange"), object: nil)
            return reply(window: window)
        }
        if request.operation == .toggleSplitExpansion {
            // Expand Current Split / Restore Split. Sizes are the saved divider weights, so every window and a restart
            // see the same layout; the WebKit app only hides the other panes.
            let layout = selection.projecting(document.layout)
            guard let focus = layout.currentWorkspace.selectedID,
                  let index = document.splits.groups.firstIndex(where: { $0.workspaceID == layout.currentWorkspace.id && $0.root.contains(focus) }) else {
                throw ChromiumLayoutFailure(code: "split", message: "Select a page in a split first.")
            }
            let group = document.splits.groups[index]
            if let expansion = expandedSplits[group.id], expansion.expanded == group.root {
                try saveSplitRoot(expansion.restore, group: index)
                expandedSplits.removeValue(forKey: group.id)
            } else {
                guard let root = SplitExpansion.expanding(group.root, toward: focus) else {
                    throw ChromiumLayoutFailure(code: "split", message: "This split cannot be expanded.")
                }
                try saveSplitRoot(root, group: index, restore: group.root)
                expandedSplits[group.id] = SplitExpansion(restore: group.root, expanded: root)
            }
            return reply(window: window)
        }
        if request.operation == .clearSplit {
            guard let expected = request.expectedSplits, expected == document.splits else {
                throw ChromiumLayoutFailure(code: "staleSplit", message: "The split layout changed. Refresh before trying again.")
            }
            let id = try request.requiredID()
            guard let group = document.splits.groups.first(where: { $0.id == id }),
                  group.workspaceID == selection.projecting(document.layout).selectedWorkspaceID else {
                throw ChromiumLayoutFailure(code: "split", message: "That split is not in this window's Space.")
            }
            var next = document
            next.splits.groups.removeAll { $0.id == id }
            try store.save(next)
            document = next
            preparedSplits.removeValue(forKey: window)
            NotificationCenter.default.post(name: NSNotification.Name("FlareLayoutDidChange"), object: nil)
            return reply(window: window)
        }
        if request.operation == .placeSplit || request.operation == .prepareSplit {
            guard let expected = request.expectedSplits, expected == document.splits else {
                throw ChromiumLayoutFailure(code: "staleSplit", message: "The split layout changed. Refresh before trying again.")
            }
            let layout = selection.projecting(document.layout)
            let source = try request.requiredID()
            guard let target = request.target, let direction = request.name.flatMap(SplitDirection.init(rawValue:)),
                  layout.currentWorkspace.selectableIDs.contains(source), layout.currentWorkspace.selectableIDs.contains(target) else {
                throw ChromiumLayoutFailure(code: "split", message: "Choose two pages in this Space and a split direction.")
            }
            if let problem = document.splits.placementProblem(.item(source), beside: target, model: layout) {
                throw ChromiumLayoutFailure(code: "split", message: problem.message)
            }
            let splits: SplitDocument
            if let token = request.token {
                guard request.operation == .placeSplit, let prepared = preparedSplits[window],
                      prepared.token == token, prepared.expected == expected,
                      prepared.source == source, prepared.target == target,
                      prepared.direction == direction, prepared.workspace == layout.selectedWorkspaceID,
                      prepared.proposed.reconciled(with: layout) == prepared.proposed else {
                    throw ChromiumLayoutFailure(code: "staleSplit", message: "The prepared split changed. Refresh before trying again.")
                }
                splits = prepared.proposed
            } else {
                guard let proposed = document.splits.relocating(source, beside: target, workspace: layout.selectedWorkspaceID, direction: direction) else {
                    throw ChromiumLayoutFailure(code: "split", message: "This split cannot accept another pane.")
                }
                splits = proposed
            }
            if request.operation == .prepareSplit {
                let token = UUID()
                preparedSplits[window] = PreparedSplit(token: token, expected: expected, proposed: splits,
                    source: source, target: target, direction: direction, workspace: layout.selectedWorkspaceID)
                return ChromiumLayoutReply(ok: true, splits: splits, splitToken: token)
            }
            var next = document
            next.splits = splits
            try store.save(next)
            document = next
            preparedSplits.removeValue(forKey: window)
            NotificationCenter.default.post(name: NSNotification.Name("FlareLayoutDidChange"), object: nil)
            return reply(window: window)
        }
        if request.operation == .archiveStatus {
            let model = windows[request.window]?.projecting(document.layout) ?? document.layout
            return ChromiumLayoutReply(ok:true,canReopen:reopenable(in: model, window: request.window) != nil)
        }
        if request.operation == .pageInfo {
            var result = ChromiumLayoutReply(ok:true)
            do {
                let id = try request.requiredID()
                result.page = try pageInfo(id)
                result.page?.closeSuccessor = (windows[request.window]?.projecting(document.layout) ?? document.layout).successorOfClosing(id)
            }
            catch ModelError.unknownTab { throw ChromiumLayoutFailure(code:"missingPage",message:"That page is no longer in the shared layout.") }
            return result
        }
        if request.operation == .pageWorkspaces {
            let requested = Set(request.ids ?? [])
            var workspaces: [String: UUID] = [:]
            for space in document.layout.workspaces {
                for id in space.selectableIDs where requested.contains(id) {
                    workspaces[id.uuidString] = space.id
                }
            }
            return ChromiumLayoutReply(ok: true, pageWorkspaces: workspaces)
        }
        if request.operation == .resetPinnedTab || request.operation == .resetSpacePinned {
            // Read-only: names the saved addresses; the native shell navigates whichever pages are live.
            let layout = document.layout
            let ids: [UUID]
            if request.operation == .resetPinnedTab {
                let id = try request.requiredID()
                guard layout.pinnedWorkspace(of: id) != nil || layout.favoriteOwner(of: id) != nil else {
                    throw ChromiumLayoutFailure(code: "page", message: "Only pinned tabs and Favorites have a saved page to return to.")
                }
                ids = [id]
            } else {
                guard let space = layout.workspace(try request.requiredID()) else { throw ModelError.unknownWorkspace }
                ids = space.favorites.map(\.id) + space.pinnedPages.map(\.id)
            }
            var result = ChromiumLayoutReply(ok: true)
            result.resets = ids.compactMap { id in layout.savedPage(id).flatMap { ChromiumPageReset(id: id, url: $0.url) } }
            return result
        }
        if request.operation == .toggleToolbar {
            // The same persisted setting the WebKit app's Hide/Show Toolbar flips; every window reads it from the sidebar facts.
            var next = settings
            next.showToolbar.toggle()
            try settingsStore.save(next)
            settings = next
            NotificationCenter.default.post(name: Notification.Name("FlareLayoutDidChange"), object: nil)
            return reply(window: window)
        }
        if request.operation == .tidyTabs, settings.tidyByTopic {
            // By topic with the local model for more than two tabs, as in the WebKit app; the answer arrives later.
            let space = try request.requiredID()
            guard let workspace = document.layout.workspace(space) else { throw ModelError.unknownWorkspace }
            if workspace.tabs.count > 2 {
                startTopicTidy(space: space, window: window, tabs: workspace.tabs, topics: workspace.topics)
                return reply(window: window)
            }
        }
        if request.operation == .tidyTitles, settings.tidyTitlesByModel {
            // Plain shortening first (as below), then the local model is asked about names that stay long; its answer arrives later.
            let space = try request.requiredID()
            guard let workspace = document.layout.workspace(space) else { throw ModelError.unknownWorkspace }
            var plain: [UUID: String] = [:], candidates: [SavedPage] = []
            for page in workspace.favorites + workspace.pinnedPages where (page.customTitle ?? "").isEmpty {
                let short = TitleTidying.suggestion(title: page.title, url: page.url)
                if let short { plain[page.id] = short }
                if TitleRefinement.needsRefinement(short ?? page.title) { candidates.append(page) }
            }
            candidates = Array(candidates.prefix(TitleRefinement.maxPages))
            guard !plain.isEmpty || !candidates.isEmpty else { throw ChromiumLayoutFailure(code: "tidy", message: "Pinned titles are already tidy.") }
            cancelTitleRefinement()
            var given: [UUID: String] = [:]
            if !plain.isEmpty {
                try commitShared { layout in
                    for (id, name) in plain { try layout.rename(id, to: name); given[id] = layout.savedPage(id)?.customTitle ?? name }
                }
                titleUndo[space] = given
            }
            if !candidates.isEmpty { startTitleRefinement(space: space, window: window, pages: candidates, plain: given) }
            return reply(window: window)
        }
        if request.operation == .instantLinks {
            // Shift-Return in the command bar, as in the WebKit app: one search opens its top result (the caller opens the
            // address), semicolon- or line-separated searches become a folder, and "folder of …" asks the local model.
            guard settings.instantLinks else { throw ChromiumLayoutFailure(code: "disabled", message: "Instant Links is off.") }
            let text = request.name ?? ""
            guard AddressResolver.address(text.trimmingCharacters(in: .whitespacesAndNewlines)) == nil else {
                throw ChromiumLayoutFailure(code: "address", message: "Instant Links needs searches, not website addresses.")
            }
            let workspace = selection.projecting(document.layout).selectedWorkspaceID
            var result = ChromiumLayoutReply(ok: true)
            if let subject = ResultFolderRequest.subject(in: text) {
                startResultFolder(subject: subject, window: window, workspace: workspace)
                result.feedback = "Asking your local model for links about “\(subject)”…"
                return result
            }
            switch InstantLink.batch(text) {
            case .failure(let reason): throw ChromiumLayoutFailure(code: "instantLinks", message: reason.description)
            case .success(let items) where items.count > 1:
                var folder: UUID?
                try commitShared { folder = try $0.addInstantLinkFolder(items, in: workspace) }
                let pages = folder.flatMap { document.layout.folder($0)?.children.pages.map(\.id) } ?? []
                result.opened = pages.first
                result.openedAll = pages
                result.feedback = "Created a folder with \(items.count) Instant Links"
            case .success(let items):
                guard let item = items.first else { throw ChromiumLayoutFailure(code: "instantLinks", message: "Enter a search.") }
                result.address = item.url.absoluteString
            }
            return result
        }
        if request.operation == .palette {
            // Flare's command bar, ranked by the WebKit app's engine over this window's view of the layout. Only results
            // this window can carry out are returned. `name` is the query, `url` the selected page's address.
            var context = ActionContext(model: selection.projecting(document.layout))
            context.selectedURL = request.url
            context.selectedIsBlank = request.url == nil
            context.tidyEnabled = settings.tidyTabsEnabled
            context.toolbarVisible = settings.showToolbar
            let split = splitFacts(context.model)
            context.hasSplit = split.hasSplit; context.splitExpanded = split.expanded
            context.tidyTitlesEnabled = settings.tidyTabsEnabled
            context.canUndoTidy = tidyUndo[context.model.selectedWorkspaceID] != nil
            context.canUndoTitleTidy = titleUndo[context.model.selectedWorkspaceID] != nil
            context.canOpenInNewWindow = WindowsPlan.canMoveToNewWindow(isPrivate: request.isPrivate == true, address: request.url, pageCount: context.model.currentWorkspace.selectableIDs.count)
            let engine = activeSettings(workspace: context.model.selectedWorkspaceID, isPrivate: request.isPrivate == true).searchEngine
            var sources = PaletteSources(context: context, history: [], searchEngine: engine, siteSearches: settings.siteSearches)
            // Installed extensions' actions, as the engine listed them for the selected page, are command bar results too.
            let extensionCommands = ChromiumExtensionCommands.descriptors(actions: request.extensions ?? [], commands: request.extensionCommands)
            sources.extensionCommands = extensionCommands.descriptors
            // Search suggestions follow the WebKit rule: only with the setting on, never in a private window, and only
            // for text worth asking about. Suggestions the caller already fetched are ignored unless that holds.
            var result = ChromiumLayoutReply(ok: true)
            let typed = request.name ?? ""
            var active = activeSettings(workspace: context.model.selectedWorkspaceID, isPrivate: request.isPrivate == true)
            // Verification launches pass --flare-no-search-suggestions: no suggestion request leaves the machine. Nothing is saved.
            if Self.suggestionsOffForThisLaunch { active.searchSuggestions = false }
            if active.searchSuggestions, request.isPrivate != true,
               SearchSuggestions.shouldRequest(typed, siteSearches: settings.siteSearches),
               let url = active.searchEngine.suggestionURL(for: typed.trimmingCharacters(in: .whitespacesAndNewlines)) {
                if let fetched = request.suggestions { sources.suggestions = fetched }
                else { result.suggestionURL = url.absoluteString }
            }
            var items = (typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? ChromiumCommandBarRules.emptyQueryResults(sources) : Palette.results(for: typed, sources: sources))
                .compactMap { ChromiumPaletteItem($0, workspace: context.model.selectedWorkspaceID, selected: context.model.selectedID, extensions: extensionCommands.ids) }
            if request.isPrivate != true { items += crossSpaceSplits(typed, model: context.model) }
            result.palette = Self.localFirst(items)
            return result
        }
        if request.operation == .previewImportFile {
            let preview = BrowserImporter.previewFile(try request.fileURL())
            var result = reply(window:window)
            result.importPreview = try stageImport(preview, window:window)
            return result
        }
        if request.operation == .commitImport {
            guard let token = request.token else { throw ChromiumLayoutFailure(code:"request",message:"Choose an import preview first.") }
            let report = try commitImport(token, window:window)
            var result = reply(window:window)
            result.importReport = report
            return result
        }
        if request.operation == .cancelImport {
            imports.removeValue(forKey:window)
            return reply(window:window)
        }
        if request.operation == .exportBookmarks {
            var result = ChromiumLayoutReply(ok:true)
            result.bookmarksHTML = BookmarksHTML.render(document.layout.workspaces)
            return result
        }
        // Appearance is shared metadata. Edit the canonical document directly,
        // without copying this window's selection into the shared fallback.
        var layout = request.operation.editsWorkspaceAppearance ? document.layout : selection.projecting(document.layout)
        let original = layout
        var resultID: UUID?
        var adoptedFrom: UUID?
        var closedPages: [UUID] = []
        /// A whole split that moved to another Space: it stays one split there (`moveTabs`).
        var movedSplit: (group: UUID, workspace: UUID)?
        switch request.operation {
        case .selectWorkspace:
            let space = try request.requiredID()
            guard profileID(of: space) == windowProfiles[request.window] else {
                throw ChromiumLayoutFailure(code: "profile", message: "This Space uses another profile, so it opens in that profile's window.")
            }
            try layout.selectWorkspace(space)
        case .selectTab:
            guard layout.select(try request.requiredID()) else { throw ChromiumLayoutFailure(code: "page", message: "That page does not belong to this Space.") }
        case .createWorkspace:
            // Create a Space: name, and optionally its icon, glyph, theme and profile, checked before anything changes and
            // saved as one layout change. A Space of another profile is not selected here; the shell shows it in that
            // profile's window (the reply's `workspace` stays this window's Space).
            let name = try request.requiredName()
            if let icon = request.icon, SessionSanitizer.cleanIcon(icon) == nil { throw ChromiumLayoutFailure(code:"icon",message:"Choose one character for the Space icon.") }
            let glyph = try request.glyph.map { raw -> WorkspaceGlyph in
                guard let value = WorkspaceGlyph(stored: raw) else { throw ChromiumLayoutFailure(code:"glyph",message:"Choose a supported Space icon.") }
                return value
            }
            let windowProfile = windowProfiles[request.window]
            let profile = ChromiumSpaceProfileRule.resolve(requested: request.profile, defaultProfile: request.defaultProfile == true, window: windowProfile)
            let profiles: ProfileDocument? = profile == nil ? nil : try profileState.get()
            if let profile, profile != windowProfile, profiles?.profiles.contains(where: { $0.id == profile }) != true {
                throw ChromiumLayoutFailure(code: "profile", message: "That profile no longer exists.")
            }
            let id = try layout.addWorkspace(name: name, icon: request.icon, color: .gray)
            if let theme = request.theme { try layout.setWorkspaceTheme(id, to: theme) }
            if let glyph { try layout.setWorkspaceGlyph(id, to: glyph) }
            resultID = id
            if profile == windowProfile { try layout.selectWorkspace(id) }
            // The assignment is saved first: if the layout save then fails, it names a Space that does not exist.
            if let profile, let profiles {
                let next = profiles.assigning(id, to: profile)
                try profileStore.save(next); profileState = .success(next)
            }
        case .clearToday:
            // A Space's Clear: every ordinary tab goes to the Archive (with the live address the shell sent, else the saved
            // one); tabs with nothing to restore are removed. Pinned pages and Favorites stay. The shell closes the live tabs.
            let space = request.id ?? layout.selectedWorkspaceID
            guard let workspace = layout.workspace(space) else { throw ModelError.unknownWorkspace }
            let now = Date()
            for tab in workspace.tabs {
                if (try? layout.archive(tab.id, reason: .closed, now: now, url: request.savedAddress(tab.id))) == nil { _ = layout.removeTab(tab.id) }
            }
            layout.trimArchive()
            closedPages = workspace.tabs.map(\.id)
        case .renameWorkspace:
            let id = try request.requiredID()
            guard let workspace = layout.workspace(id) else { throw ModelError.unknownWorkspace }
            try layout.updateWorkspace(id, name: try request.requiredName(), icon: workspace.icon, color: workspace.color)
        case .deleteWorkspace:
            // Delete Space: its pages go to the Archive (Restore brings them back) and the shell closes their live tabs. The
            // last Space is refused with the model's own message; the layout selects a neighbour for this window.
            closedPages = try layout.deleteWorkspace(try request.requiredID(), .closeTabs)
        case .setWorkspaceTheme:
            try layout.setWorkspaceTheme(try request.requiredID(), to:request.theme)
        case .moveWorkspace:
            // Drag a Space's mark along the bottom bar: it moves before `before` (last when nil). Every window shows the new order.
            try layout.moveWorkspace(try request.requiredID(), before:request.before)
        case .setWorkspaceGlyph:
            let glyph:WorkspaceGlyph?
            if let raw = request.glyph {
                guard let value = WorkspaceGlyph(stored:raw) else { throw ChromiumLayoutFailure(code:"glyph",message:"Choose a supported Space icon.") }
                glyph = value
            } else { glyph = nil }
            try layout.setWorkspaceGlyph(try request.requiredID(), to:glyph)
        case .setWorkspaceIcon:
            let id = try request.requiredID()
            guard let workspace = layout.workspace(id) else { throw ModelError.unknownWorkspace }
            if let icon = request.icon, SessionSanitizer.cleanIcon(icon) == nil { throw ChromiumLayoutFailure(code:"icon",message:"Choose one character for the Space icon.") }
            try layout.updateWorkspace(id,name:workspace.name,icon:request.icon,color:workspace.color)
        case .createTab:
            let id = UUID()
            if let target = request.target {
                guard layout.workspace(target) != nil else { throw ModelError.unknownWorkspace }
                layout.selectedWorkspaceID = target
            }
            try layout.addTab(TabRecord(id: id, url: try request.webURL(), title: SessionSanitizer.cleanTitle(request.title ?? "New Tab")), select: request.select ?? true)
            if request.select == false { layout.selectedWorkspaceID = original.selectedWorkspaceID }
            resultID = id
        case .updateTab:
            let id = try request.requiredID()
            guard let location = layout.location(of: id), location != .archived else { throw ChromiumLayoutFailure(code: "page", message: "That page is no longer in the layout.") }
            _ = layout.updateLive(id, url: try request.webURL(), title: SessionSanitizer.cleanTitle(request.title ?? ""))
        case .pin:
            let id = try request.requiredID()
            try layout.pin(id, url: try request.webURL(required: true))
        case .favorite:
            let id = try request.requiredID()
            guard let url = try request.webURL(required: true) else { throw ModelError.unusableURL }
            try layout.favorite(id, url: url)
        case .unpin: try layout.unpin(try request.requiredID(),url:try request.webURL())
        case .unfavorite: try layout.unfavorite(try request.requiredID(),url:try request.webURL())
        case .move:
            guard let target = request.target else { throw ChromiumLayoutFailure(code: "request", message: "Choose a destination Space.") }
            try layout.move(try request.requiredID(), to: target)
        case .adoptForSplit:
            // A page of another Space joins a split here by moving into this Space first, keeping its kind and identity,
            // as a cross-Space split drop does in the WebKit app. The native split follows as for any two pages here.
            let source = try request.requiredID()
            guard let target = request.target, layout.currentWorkspace.selectableIDs.contains(target) else {
                throw ChromiumLayoutFailure(code: "split", message: "Choose a page in this Space to split with.")
            }
            guard let home = layout.workspaces.first(where: { $0.selectableIDs.contains(source) }), home.id != layout.selectedWorkspaceID else {
                throw ChromiumLayoutFailure(code: "split", message: "Choose a page in another Space.")
            }
            // A split's panes share one request context, so both pages must belong to the same profile.
            guard profileID(of: home.id) == profileID(of: layout.selectedWorkspaceID) else {
                throw ChromiumLayoutFailure(code: "profile", message: "“\(home.name)” uses another Profile, so its pages cannot join a split here.")
            }
            if let problem = document.splits.placementProblem(.item(source), beside: target, model: layout) {
                throw ChromiumLayoutFailure(code: "split", message: problem.message)
            }
            try layout.move(source, to: layout.selectedWorkspaceID)
            resultID = source
            adoptedFrom = home.id
        case .reorderTab:
            // Places an open tab before `target` in its Space, or last when there is no target.
            let id = try request.requiredID()
            guard case .regular(let space)? = layout.location(of: id), let tabs = layout.workspace(space)?.tabs,
                  request.target != id else { throw ChromiumLayoutFailure(code: "page", message: "Only open tabs can be reordered.") }
            var order = tabs.map(\.id).filter { $0 != id }
            if let target = request.target {
                guard let index = order.firstIndex(of: target) else { throw ChromiumLayoutFailure(code: "page", message: "Drop the tab beside another open tab in the same Space.") }
                order.insert(id, at: index)
            } else { order.append(id) }
            try layout.reorderRegularTabs(in: space, ids: order)
        case .tidyTabs:
            let space = try request.requiredID()
            guard let tabs = layout.workspace(space)?.tabs else { throw ModelError.unknownWorkspace }
            let before = tabs.map(\.id), order = TabTidying.order(tabs), topics = layout.workspace(space)?.topics ?? []
            guard order != before || !topics.isEmpty else { throw ChromiumLayoutFailure(code: "tidy", message: "These tabs are already grouped by site.") }
            try layout.reorderRegularTabs(in: space, ids: order)
            try layout.setTabTopics([], in: space)
            tidyUndo[space] = ChromiumTidyUndo(ids: before, topics: topics)
        case .dropOn:
            // A drop on a sidebar row, as the WebKit app handles it: the items go to the place the row's edge or center
            // names, together and in order; with the copy modifier a new tab with the same page goes there and the
            // original stays. All of it is one change.
            guard let ids = request.ids, !ids.isEmpty, ids.count <= 64, Set(ids).count == ids.count, let target = request.target,
                  let intent = request.name.flatMap({ ["before": DropIntent.before, "after": .after, "into": .into][$0] }) else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose the items to drop and the row they are dropped on.")
            }
            guard let destination = layout.destination(relativeTo: target, intent) else {
                throw ChromiumLayoutFailure(code: "drop", message: "This item cannot be moved here.")
            }
            if request.copy == true {
                guard ids.count == 1, let source = ids.first, let location = layout.location(of: source), location != .archived, let url = request.savedAddress(source) else {
                    throw ChromiumLayoutFailure(code: "copy", message: "Only a page with a web address can be duplicated.")
                }
                let copy = UUID()
                try layout.addTab(TabRecord(id: copy, url: url, title: SessionSanitizer.cleanTitle(request.title ?? "New Tab")), select: false)
                try layout.place(copy, to: destination, liveURL: url)
                resultID = copy
            } else {
                guard !ids.contains(target), destination.anchor.map({ !ids.contains($0) }) ?? true else {
                    throw ChromiumLayoutFailure(code: "drop", message: "Drop the selection beside an item that is not part of it.")
                }
                for id in ids { try layout.place(id, to: destination, liveURL: request.savedAddress(id)) }
            }
        case .moveTabs, .pinTabs, .favoriteTabs:
            // The chosen rows of multiple selection, in one change: nothing is saved if any of them cannot take part.
            guard let ids = request.ids, !ids.isEmpty, ids.count <= 64, Set(ids).count == ids.count else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose the tabs first.")
            }
            switch request.operation {
            case .moveTabs:
                guard let target = request.target else { throw ChromiumLayoutFailure(code: "request", message: "Choose a destination Space.") }
                if let area = request.name {
                    // A drag between Spaces (App/Spaces/SpaceDrag.swift): the pages go to a named area of the target, before
                    // `before` (the end when absent), in order, as one change.
                    let destination: Destination
                    switch area {
                    case "favorites": destination = .favorites(workspace: target, before: request.before)
                    case "pinned": destination = .pinned(workspace: target, folder: request.folder, before: request.before)
                    case "regular": destination = .regular(workspace: target, before: request.before)
                    default: throw ChromiumLayoutFailure(code: "request", message: "Choose where in the Space the tabs go.")
                    }
                    guard request.before.map({ !ids.contains($0) }) ?? true, request.folder.map({ !ids.contains($0) }) ?? true else {
                        throw ChromiumLayoutFailure(code: "drop", message: "Drop the tabs beside an item that is not one of them.")
                    }
                    for id in ids { try layout.place(id, to: destination, liveURL: request.savedAddress(id)) }
                } else {
                    // Each keeps its kind, at the end of the target; a pinned folder moves with everything in it.
                    for id in ids {
                        if layout.folder(id) != nil { try layout.place(id, to: .pinned(workspace: target, folder: nil, before: nil)) }
                        else { try layout.move(id, to: target) }
                    }
                }
                if let group = document.splits.groups.first(where: { $0.tabIDs.count == ids.count && Set($0.tabIDs) == Set(ids) }), group.workspaceID != target {
                    movedSplit = (group.id, target)
                }
            case .pinTabs:
                for id in ids {
                    guard case .regular? = layout.location(of: id) else { continue }
                    try layout.pin(id, url: try request.requiredAddress(id))
                }
            default:
                for id in ids where layout.location(of: id) != .favorite {
                    try layout.favorite(id, url: try request.requiredAddress(id))
                }
            }
        case .renameFolder: try layout.renameFolder(try request.requiredID(), to: try request.requiredName())
        case .deleteFolder:
            // The WebKit app's two choices: "close" archives the folder's pages (the shell closes their tabs); anything else
            // keeps them, moved up into the folder's parent.
            closedPages = try layout.deleteFolder(try request.requiredID(), closingPages: request.name == "close")
        case .setPageIcon:
            // One emoji for a pinned page or Favorite; empty goes back to the site's icon (the WebKit app's Change Icon).
            try layout.setIcon(try request.requiredID(), to: request.name)
        case .createFolder:
            resultID = try layout.createFolder(name: request.name ?? "New Folder", in: layout.currentWorkspace.id, parent: request.folder, before: request.target)
        case .place:
            // One move between Favorites, pins, folders and open tabs, through the shared placement rules.
            let id = try request.requiredID(), space = layout.currentWorkspace.id
            let destination: Destination
            switch request.name {
            case "favorites": destination = .favorites(workspace: space, before: request.target)
            case "pinned": destination = .pinned(workspace: space, folder: request.folder, before: request.target)
            case "regular": destination = .regular(workspace: space, before: request.target)
            default: throw ChromiumLayoutFailure(code: "request", message: "Choose where to put the page.")
            }
            try layout.place(id, to: destination, liveURL: try request.webURL())
        case .tidyTitles:
            let space = try request.requiredID()
            guard let ws = layout.workspace(space) else { throw ModelError.unknownWorkspace }
            var given: [UUID: String] = [:]
            for page in ws.favorites + ws.pinnedPages where (page.customTitle ?? "").isEmpty {
                guard let short = TitleTidying.suggestion(title: page.title, url: page.url) else { continue }
                try layout.rename(page.id, to: short)
                given[page.id] = layout.savedPage(page.id)?.customTitle ?? short
            }
            guard !given.isEmpty else { throw ChromiumLayoutFailure(code: "tidy", message: "Pinned titles are already tidy.") }
            titleUndo[space] = given
        case .undoTidyTitles:
            cancelTitleRefinement()
            let space = try request.requiredID()
            guard let given = titleUndo.removeValue(forKey: space) else { throw ChromiumLayoutFailure(code: "tidy", message: "There is nothing to undo.") }
            for (id, name) in given where layout.savedPage(id)?.customTitle == name { try layout.rename(id, to: nil) }
        case .undoTidy:
            let space = try request.requiredID()
            guard let before = tidyUndo[space], let tabs = layout.workspace(space)?.tabs else { throw ChromiumLayoutFailure(code: "tidy", message: "There is nothing to undo.") }
            guard Set(before.ids) == Set(tabs.map(\.id)) else {
                tidyUndo[space] = nil
                throw ChromiumLayoutFailure(code: "tidy", message: "Tabs were opened or closed since tidying, so the old order can't be restored.")
            }
            try layout.reorderRegularTabs(in: space, ids: before.ids)
            try layout.setTabTopics(before.topics, in: space)
            tidyUndo[space] = nil
        case .toggleFolder:
            let id = try request.requiredID()
            guard let folder = layout.folder(id) else { throw ModelError.unknownFolder }
            try layout.setFolderCollapsed(id,!folder.collapsed)
        case .renameTab: try layout.rename(try request.requiredID(), to: request.name)
        case .reopenClosed, .restoreArchived:
            let id:UUID
            if request.operation == .reopenClosed {
                guard let entry = reopenable(in: layout, window: window) else { throw ChromiumLayoutFailure(code:"emptyArchive",message:"There are no closed tabs to reopen.") }
                id = entry.id
            } else { id = try request.requiredID() }
            // A restored page never lands in a Space of another profile than this window's (the Archive is shared): without
            // a chosen Space it comes back into this window's Space instead; a chosen Space of another profile is refused.
            var into = request.target
            if let entry = layout.archived(id), profileID(of: into ?? landing(of: entry, in: layout)) != windowProfiles[window] {
                guard into == nil else { throw ChromiumLayoutFailure(code: "profile", message: "That Space uses another profile, so the page opens in that profile's window.") }
                into = layout.selectedWorkspaceID
            }
            let restored = try layout.restore(id,into:into,fallback:layout.selectedWorkspaceID)
            try layout.selectWorkspace(restored.workspaceID)
            resultID = id
        case .closeTab:
            let id = try request.requiredID()
            switch layout.location(of: id) {
            case .regular(let workspace):
                if layout.workspace(workspace)?.tabs.first(where: { $0.id == id })?.url == nil { _ = layout.removeTab(id) }
                else { _ = try layout.archive(id, reason: .closed) }
            case .pinned, .favorite: layout.deselect(id)
            case .archived, nil: throw ChromiumLayoutFailure(code: "page", message: "That page is no longer in the layout.")
            }
        case .copyPageLink, .pasteAndGo, .toggleSplitExpansion, .setSplitWeights, .clearSplit, .prepareSplit, .placeSplit, .openWindow, .closeWindow, .snapshot, .nativeWindow, .pageInfo, .pageWorkspaces, .previewImportFile, .commitImport, .cancelImport, .exportBookmarks, .archiveStatus, .saveWindowSession, .boostStyle, .boostScripts, .setBoostScript, .themeStyle, .boostSelector, .boostPickScript, .siteDataScope, .listBoosts, .importBoost, .saveBoost, .setBoostEnabled, .deleteBoost, .preferences, .setTidyDownloads, .downloadName, .downloadPlan, .downloadEvent, .downloadResumable, .downloadAction, .downloads, .privateDownloadsEnded, .setSetting, .profileSettings, .peekDecision, .powerups, .autofillInfo, .setPowerup, .profiles, .createProfile, .renameProfile, .assignProfile, .deleteProfile, .profileCleanup, .finishProfileCleanup, .linkPreviewScript, .linkSummaryDecision, .resolveAddress, .palette, .resetPinnedTab, .resetSpacePinned, .toggleToolbar, .appIcon, .setAppIcon, .newDocument, .documentApp, .setDocumentApp, .instantLinks, .shortcuts, .setShortcuts, .quickWindow, .quickWindowClick, .quickWindowDue, .setQuickWindowArchive, .setQuickWindowShortcut, .sidebarWidth, .setSidebarWidth, .sitePermissions, .setSitePermission, .decideSitePermission, .forgetSite, .mediaScript, .mediaReport, .mediaPlayer, .mediaAction, .mediaForget, .idlePlan, .archiveInactive: break
        case .archiveQuickWindow:
            // A closing Quick Window keeps its page in the Archive, as the WebKit app does.
            guard let address = try request.webURL(required: true).flatMap(URL.init(string:)) else { throw ModelError.unusableURL }
            let entry = try layout.archiveDetached(UUID(), url: address, title: SessionSanitizer.cleanTitle(request.title ?? ""), reason: .quickWindow,
                                                   lastActiveAt: request.used.map { Date(timeIntervalSince1970: $0) } ?? Date())
            resultID = entry.id
        }
        let nextSelection = request.operation.editsWorkspaceAppearance || (request.operation == .createTab && request.select == false) ? selection : WindowSelectionDocument(model: layout)
        if request.operation == .selectWorkspace || request.operation == .selectTab {
            // A tab or Space switch writes the window's selection a moment later on a background queue, as the shared
            // document's activity times are; quitting, saving the session and closing the window write what is waiting.
            // A Space switch is still refused when its selection cannot be stored: the folder is created (or found) now,
            // which fails where the window's folder is blocked; the write itself follows on the background queue.
            let selectionFile = selectionStore(window)
            if request.operation == .selectWorkspace {
                try FileManager.default.createDirectory(at: selectionFile.directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            }
            selectionFile.saveSoon(nextSelection)
            windows[window] = nextSelection
            if request.operation == .selectTab {
                do { try followExpansion(from: selection.projecting(document.layout), to: layout) }
                catch { return reply(window: window, warnings: ["The selection was saved, but the expanded split could not follow it: \(error.localizedDescription)"]) }
            }
            // Domain selection updates activity timestamps as well as window
            // presentation. Retain those shared facts for auto-archive.
            var next = document
            next.layout = layout
            next = next.sanitized(reusing: document)
            if next != document {
                // Only activity times changed: written a moment later on a background queue (`saveSoon`), not on every switch.
                document = next
                store.saveSoon(next, sanitized: true)
            }
        } else if layout != original {
            var next = document
            next.layout = layout
            if let movedSplit { next.splits = next.splits.reassigning(movedSplit.group, to: movedSplit.workspace) ?? next.splits }
            next.splits = next.splits.reconciled(with: layout)
            next = next.sanitized(reusing: document)
            // Save shared facts before publishing them. A failed save leaves
            // every connected window on the previous document. A page's new title or address (every navigation) is
            // written a moment later on a background queue instead.
            if request.operation == .updateTab { store.saveSoon(next, sanitized: true) } else { try store.save(next, sanitized: true) }
            document = next
            // A deleted Space must not stay selected in the other windows: they move to the deleting window's Space
            // before the change is announced, so their refresh never sees a dangling selection.
            if request.operation == .deleteWorkspace { reconcileOtherWindows(except: window, fallback: nextSelection.workspace) }
            // updateTab (a page's new title or address) is marked so windows can redraw without a full reconciliation.
            NotificationCenter.default.post(name:NSNotification.Name("FlareLayoutDidChange"),object:nil,
                                            userInfo: request.operation == .updateTab ? ["metadata": true, "window": window.uuidString] : nil)
            windows[window] = nextSelection
            do { if nextSelection != selection { try selectionStore(window).save(nextSelection) } }
            catch {
                return reply(window: window, id: resultID, warnings: ["The shared change was saved, but this window's selection could not be saved: \(error.localizedDescription)"])
            }
        }
        var done = reply(window: window, id: resultID)
        if !closedPages.isEmpty { done.closedPages = closedPages }
        done.home = adoptedFrom
        return done
    }

    func stageImport(_ preview: BrowserImporter.Preview, window:UUID) throws -> ChromiumImportPreview {
        if let loadProblem { throw ChromiumLayoutFailure(code:"unreadable",message:loadProblem) }
        guard windows[window] != nil else { throw ChromiumLayoutFailure(code:"window",message:"The originating browser window is closed.") }
        let token = UUID()
        let plan = ImportBuilder.plan(preview.spaces, existing:document.layout.workspaces.count, existingNames:document.layout.workspaces.map(\.name))
        imports[window] = (token,preview)
        return ChromiumImportPreview(token:token,spaces:plan.workspaces.count,
            pages:plan.workspaces.reduce(0) { $0 + $1.selectableIDs.count },skipped:plan.skipped,problems:preview.problems)
    }
    func commitImport(_ token:UUID, window:UUID) throws -> ImportReport {
        if let loadProblem { throw ChromiumLayoutFailure(code:"unreadable",message:loadProblem) }
        guard windows[window] != nil, let staged = imports[window], staged.0 == token else {
            throw ChromiumLayoutFailure(code:"preview",message:"That import preview is no longer current. Choose the source again.")
        }
        let plan = ImportBuilder.plan(staged.1.spaces, existing:document.layout.workspaces.count, existingNames:document.layout.workspaces.map(\.name))
        var report = ImportReport(skipped:plan.skipped,problems:staged.1.problems)
        if plan.spaceLimitReached { report.problems.append("Flare keeps at most \(BrowserModel.maxWorkspaces) Spaces.") }
        if !plan.workspaces.isEmpty {
            var next = document
            next.layout.workspaces.append(contentsOf:plan.workspaces)
            next = next.sanitized()
            try store.save(next)
            document = next
            documentStored = true
            report.spaces = plan.workspaces.count
            report.pages = plan.workspaces.reduce(0) { $0 + $1.selectableIDs.count }
            NotificationCenter.default.post(name:NSNotification.Name("FlareLayoutDidChange"),object:nil)
        }
        imports.removeValue(forKey:window)
        return report
    }
    func importPreview(_ preview:BrowserImporter.Preview, window:UUID) -> ImportReport {
        do { let staged = try stageImport(preview,window:window); return try commitImport(staged.token,window:window) }
        catch { return ImportReport(problems:[error.localizedDescription]) }
    }
    func cancelImport(window:UUID) { imports.removeValue(forKey:window) }
    /// Share a Space (SpaceShare.swift): the Space's own record from the shared document, and an additive import of a
    /// shared one. Saved before it is published, like every shared change; a failed save changes nothing.
    func addSharedSpace(_ shared:SharedSpace) throws -> UUID {
        if let loadProblem { throw ChromiumLayoutFailure(code:"unreadable",message:loadProblem) }
        var next = document
        let id = try next.layout.addSharedSpace(shared)
        next = next.sanitized()
        try store.save(next)
        document = next
        documentStored = true
        NotificationCenter.default.post(name:NSNotification.Name("FlareLayoutDidChange"),object:nil)
        return id
    }

    func pageInfo(_ id: UUID) throws -> ChromiumPageInfo {
        switch document.layout.location(of:id) {
        case .regular(let workspace):
            guard let page = document.layout.workspace(workspace)?.tabs.first(where:{$0.id == id}) else { throw ModelError.unknownTab }
            return ChromiumPageInfo(id:id,workspace:workspace,title:page.title,url:page.url,kind:"tab",canLoad:true)
        case .pinned(let workspace):
            guard let page = document.layout.savedPage(id) else { throw ModelError.unknownTab }
            return ChromiumPageInfo(id:id,workspace:workspace,title:page.displayTitle,url:page.url.isEmpty ? nil : page.url,kind:"pinned",canLoad:!page.url.isEmpty)
        case .favorite:
            guard let workspace = document.layout.favoriteOwner(of:id), let page = document.layout.savedPage(id) else { throw ModelError.unknownTab }
            return ChromiumPageInfo(id:id,workspace:workspace,title:page.displayTitle,url:page.url.isEmpty ? nil : page.url,kind:"favorite",canLoad:!page.url.isEmpty)
        case .archived, nil: throw ModelError.unknownTab
        }
    }

    /// Records the windows open at quit so the next restoring launch reopens them. The primary keeps its identity
    /// while open; otherwise the earliest open window becomes primary. Windows closed before quit are not restored.
    /// Site Style and preference operations need no window. Returns nil for every other operation.
    /// Site permissions. `url` names the page's origin; `profile` and `isPrivate` pick the store. A decision request answers
    /// allow, deny or ask for the comma separated `name` list; an address that is not a web origin is always refused.
    @MainActor private func siteReply(_ request: ChromiumLayoutRequest) throws -> ChromiumLayoutReply {
        let url = request.url.flatMap(URL.init(string:))
        let origin = WebOrigin(url: url)?.description
        let owner = sites(profile: request.profile, isPrivate: request.isPrivate == true)
        var reply = ChromiumLayoutReply(ok: true)
        switch request.operation {
        case .sitePermissions:
            reply.sitePermissions = ChromiumSitePermissions(origin: origin, owner.values(for: url))
            reply.sitePermissions?.automaticPiP = owner.values(for: url).automaticPiP ?? settings.automaticPictureInPicture
        case .decideSitePermission:
            let names = (request.name ?? "").split(separator: ",")
            let kinds = Set(names.compactMap { ChromiumSiteRequest(rawValue: String($0)) })
            // An unknown request type is never treated as absent: the whole request is refused.
            let decision = names.count == kinds.count ? ChromiumSitePermissionPolicy.decision(owner.values(for: url), kinds: kinds, hasWebOrigin: origin != nil) : .deny
            reply.sitePermissions = ChromiumSitePermissions(origin: origin, owner.values(for: url), decision: decision)
        case .setSitePermission:
            guard origin != nil, let kind = request.name, let value = request.value else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose a web page, a permission and an answer.")
            }
            var refusal: FailureReason?
            guard owner.update(for: url, { refusal = ChromiumSitePermissionPolicy.choose(kind, value: value, in: &$0) }), refusal == nil else {
                throw ChromiumLayoutFailure(code: "request", message: refusal?.description ?? owner.error ?? "The choice could not be saved.")
            }
            reply.sitePermissions = ChromiumSitePermissions(origin: origin, owner.values(for: url))
        case .forgetSite:
            guard origin != nil else { throw ChromiumLayoutFailure(code: "request", message: "Choose a web page.") }
            owner.reset(for: url)
            reply.sitePermissions = ChromiumSitePermissions(origin: origin, owner.values(for: url))
        default: break
        }
        return reply
    }
    func boostReply(_ request: ChromiumLayoutRequest) throws -> ChromiumLayoutReply? {
        switch request.operation {
        case .mediaScript:
            var reply = ChromiumLayoutReply(ok: true)
            reply.script = ChromiumMediaScript.source
            return reply
        case .mediaReport:
            // `name` is the page script's JSON, parsed here; anything but the expected booleans is refused.
            guard let browser = request.browser, let text = request.name, text.utf8.count <= 1024,
                  let body = try? JSONSerialization.jsonObject(with: Data(text.utf8)), media.report(body, browser: browser) else {
                throw ChromiumLayoutFailure(code: "request", message: "That media report was not understood.")
            }
            return ChromiumLayoutReply(ok: true)
        case .mediaForget:
            guard let browser = request.browser else { throw ChromiumLayoutFailure(code: "request", message: "Choose a page.") }
            media.forget(browser)
            return ChromiumLayoutReply(ok: true)
        case .mediaAction:
            // "toggle" keeps the row while paused; "close" lets it go.
            guard let browser = request.browser, let name = request.name, ["toggle", "close"].contains(name) else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose a page and a media action.")
            }
            if name == "toggle" { media.toggled(browser) } else { media.dismissed(browser) }
            return ChromiumLayoutReply(ok: true)
        case .mediaPlayer:
            var reply = ChromiumLayoutReply(ok: true)
            reply.media = media.player(in: request.browsers ?? [], visible: Set(request.visibleBrowsers ?? []))
            reply.playingBrowsers = media.playing(in: request.browsers ?? [])
            return reply
        case .sitePermissions, .setSitePermission, .decideSitePermission, .forgetSite:
            guard Thread.isMainThread else { throw ChromiumLayoutFailure(code: "request", message: "Site settings are read on the main thread.") }
            return try MainActor.assumeIsolated { try siteReply(request) }
        case .appIcon:
            return ChromiumLayoutReply(ok: true, appIcon: settings.effectiveIconStyle.rawValue)
        case .setAppIcon:
            guard let style = request.name.flatMap(FlareIconStyle.init(rawValue:)) else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose an app icon.")
            }
            var next = settings
            next.iconStyle = style
            try settingsStore.save(next)
            settings = next
            return ChromiumLayoutReply(ok: true, appIcon: next.effectiveIconStyle.rawValue)
        case .newDocument:
            // New Document: the preferred document app's own "new" address, which the caller opens in a new tab as the
            // WebKit app does. A Space's profile may choose its own app; private windows and unregistered callers use Flare's.
            var reply = ChromiumLayoutReply(ok: true)
            let workspace = windows[request.window].map { $0.projecting(document.layout).selectedWorkspaceID }
            let chosen = workspace.map { activeSettings(workspace: $0, isPrivate: request.isPrivate == true) } ?? settings
            reply.address = chosen.documentApp.newDocumentURL.absoluteString
            return reply
        case .shortcuts:
            var reply = ChromiumLayoutReply(ok: true)
            reply.shortcuts = settings.shortcutOverrides
            return reply
        case .sidebarWidth:
            var reply = ChromiumLayoutReply(ok: true)
            reply.sidebarWidth = settings.sidebarWidth
            return reply
        case .setSidebarWidth:
            // A drag of the sidebar's edge ended at `width`: past the collapse threshold the sidebar hides and the saved width
            // stays for when it comes back; otherwise the clamped width is saved (the WebKit app's rule, `SidebarWidthRule`).
            guard let raw = request.width, raw.isFinite, abs(raw) < 100_000 else {
                throw ChromiumLayoutFailure(code: "request", message: "Say how wide the sidebar should be.")
            }
            var reply = ChromiumLayoutReply(ok: true)
            if SidebarWidthRule.collapses(raw) { reply.collapse = true }
            else {
                var next = settings
                next.sidebarWidth = SidebarWidthRule.clamped(raw)
                try settingsStore.save(next)
                settings = next
                reply.collapse = false
            }
            reply.sidebarWidth = settings.sidebarWidth
            return reply
        case .quickWindow, .quickWindowClick, .quickWindowDue:
            var info = ChromiumQuickWindow(settings, problem: quickWindowProblem)
            switch request.operation {
            case .quickWindowClick:
                // `name` is the modifiers held ("option+command"), `url` the link. Private windows never open one.
                info.opens = request.isPrivate != true && ChromiumQuickWindow.opensOnClick(settings, modifiers: request.name ?? "", address: request.url)
            case .quickWindowDue:
                guard let used = request.used, let now = request.now else { throw ChromiumLayoutFailure(code: "request", message: "Say when the window was last used.") }
                info.due = settings.quickWindowArchive.isDue(lastUsed: Date(timeIntervalSince1970: used), now: Date(timeIntervalSince1970: now))
            default: break
            }
            var reply = ChromiumLayoutReply(ok: true)
            reply.quickWindow = info
            return reply
        case .setQuickWindowArchive:
            guard let interval = request.name.flatMap(QuickWindowArchiveInterval.init(rawValue:)) else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose when to archive unused Quick Windows.")
            }
            var next = settings
            next.quickWindowArchive = interval
            try settingsStore.save(next)
            settings = next
            var reply = ChromiumLayoutReply(ok: true)
            reply.quickWindow = ChromiumQuickWindow(next, problem: quickWindowProblem)
            return reply
        case .setQuickWindowShortcut:
            guard let key = request.name.flatMap(ChromiumQuickWindow.preset) else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose a Quick Window shortcut.")
            }
            var next = settings
            next.quickWindowHotKey = key
            try settingsStore.save(next)
            settings = next
            applyQuickWindowShortcut()
            var reply = ChromiumLayoutReply(ok: true)
            reply.quickWindow = ChromiumQuickWindow(next, problem: quickWindowProblem)
            return reply
        case .setShortcuts:
            guard let requested = request.shortcuts else { throw ChromiumLayoutFailure(code: "request", message: "Send the shortcut changes to keep.") }
            var reply = ChromiumLayoutReply(ok: true)
            reply.shortcuts = try saveShortcuts(requested)
            return reply
        case .documentApp:
            var reply = ChromiumLayoutReply(ok: true)
            reply.documentApp = settings.documentApp.rawValue
            return reply
        case .setDocumentApp:
            // Flare's choice, or one profile's own choice when `profile` is given (the Spaces of that profile use it).
            guard let app = request.name.flatMap(DocumentApp.init(rawValue:)) else {
                throw ChromiumLayoutFailure(code: "request", message: "Choose a document app.")
            }
            if let profile = request.profile {
                let current = try profileState.get()
                var chosen = current.profiles.first { $0.id == profile }?.settings ?? ProfileSettings()
                chosen.documentApp = app
                switch current.setting(profile, to: chosen) {
                case .success(let next): try profileStore.save(next); profileState = .success(next)
                case .failure(let reason): throw ChromiumLayoutFailure(code: "profile", message: reason.description)
                }
            } else {
                var next = settings
                next.documentApp = app
                try settingsStore.save(next)
                settings = next
            }
            var reply = ChromiumLayoutReply(ok: true)
            reply.documentApp = app.rawValue
            return reply
        case .preferences:
            return ChromiumLayoutReply(ok: true, preferences: preferences)
        case .setTidyDownloads:
            var next = preferences
            next.tidyDownloads = request.select ?? false
            try preferenceStore.save(next)
            preferences = next
            return ChromiumLayoutReply(ok: true, preferences: next)
        case .downloadName:
            // Tidy Downloads: a better name for a generic file name, or none to keep Chrome's.
            guard preferences.tidyDownloads, let name = request.name else { return ChromiumLayoutReply(ok: true) }
            var reply = ChromiumLayoutReply(ok: true)
            reply.fileName = DownloadNaming.smartName(filename: name, pageTitle: request.title, sourceURL: request.url)
            return reply
        case .downloadPlan:
            // Where a download goes: the folder and "ask" choice of the profile it started in (private windows: Flare's own),
            // with the shared fallback when a chosen folder is gone. `name` is Chromium's suggested file name; `path` is a
            // replacement default folder for runtime checks only.
            let tidy = preferences.tidyDownloads ? request.name.flatMap { DownloadNaming.smartName(filename: $0, pageTitle: request.title, sourceURL: request.url) } : nil
            let fallback = request.path.flatMap { $0.hasPrefix("/") && !$0.contains("\0") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            var reply = ChromiumLayoutReply(ok: true)
            reply.download = downloads.plan(suggested: request.name ?? "", tidyName: tidy, url: request.url,
                                            settings: settings(profile: request.profile, isPrivate: request.isPrivate == true),
                                            fallback: fallback, isPrivate: request.isPrivate == true)
            return reply
        case .downloadEvent:
            guard let event = request.download else { throw ChromiumLayoutFailure(code: "request", message: "Say which download changed.") }
            let ledger = downloads.ledger(isPrivate: event.scope == ChromiumDownloads.privateScope)
            if ledger.takeCancelledRestart(event) {
                var reply = ChromiumLayoutReply(ok: true)
                reply.downloadCancel = true
                return reply
            }
            ledger.apply(event)
            return ChromiumLayoutReply(ok: true)
        case .downloadResumable:
            // Never for a private session: its list is memory-only and the engine keeps no history for it.
            guard let scope = request.downloadScope, scope != ChromiumDownloads.privateScope, let items = request.resumable else {
                throw ChromiumLayoutFailure(code: "request", message: "Say which profile's downloads the engine returned.")
            }
            // The same folder rule as `downloadPlan`: Resume is offered only for a target inside it. `path` is the test folder or
            // the profile's own default folder, as for a plan.
            let fallback = request.path.flatMap { $0.hasPrefix("/") && !$0.contains("\0") ? URL(fileURLWithPath: $0, isDirectory: true) : nil }
            let profileID = request.profile
            downloads.saved.mergeResumable(items, scope: scope, folders: ChromiumDownloads.resumeFolders(
                settings: settings(profile: profileID, isPrivate: false), fallback: fallback, testFolder: request.testFolder == true),
                listingOnly: request.testFolder == true && request.resumeUnchecked == true)
            return ChromiumLayoutReply(ok: true)
        case .downloads:
            var reply = ChromiumLayoutReply(ok: true)
            reply.downloads = downloads.ledger(isPrivate: request.isPrivate == true).rows()
            return reply
        case .downloadAction:
            do {
                let outcome = try downloads.perform(request.name ?? "", record: request.id, isPrivate: request.isPrivate == true)
                var reply = ChromiumLayoutReply(ok: true)
                if !outcome.natives.isEmpty { reply.downloadNatives = outcome.natives }
                reply.downloadFile = outcome.file
                return reply
            } catch let failure as ChromiumDownloadFailure {
                throw ChromiumLayoutFailure(code: "download", message: failure.message)
            }
        case .privateDownloadsEnded:
            downloads.session.discardAll()
            return ChromiumLayoutReply(ok: true)
        case .profileSettings:
            var reply = ChromiumLayoutReply(ok: true)
            reply.settingsInfo = try settingsInfo(profile: request.profile)
            return reply
        case .setSetting:
            // One choice of a profile (`profile`), or of Flare itself without one (download folder and "ask" only). An absent
            // `value` clears it, so the profile follows Flare again.
            guard let key = request.name else { throw ChromiumLayoutFailure(code: "request", message: "Choose a setting.") }
            if let profile = request.profile {
                let current = try profileState.get()
                guard let existing = current.profiles.first(where: { $0.id == profile }) else {
                    throw ChromiumLayoutFailure(code: "profile", message: "That profile no longer exists.")
                }
                var chosen = existing.settings ?? ProfileSettings()
                if let reason = chosen.choose(key, value: request.value) { throw ChromiumLayoutFailure(code: "request", message: reason.description) }
                switch current.setting(profile, to: chosen) {
                case .success(let next): try profileStore.save(next); profileState = .success(next)
                case .failure(let reason): throw ChromiumLayoutFailure(code: "profile", message: reason.description)
                }
            } else {
                var next = settings
                switch key {
                case "downloadFolder":
                    if let value = request.value, !value.hasPrefix("/") || value.contains("\0") { throw ChromiumLayoutFailure(code: "request", message: "Choose an absolute folder path.") }
                    next.downloadFolder = request.value
                case "askWhereToSave":
                    guard request.value == nil || request.value == "true" || request.value == "false" else {
                        throw ChromiumLayoutFailure(code: "request", message: "Say whether to ask: true or false.")
                    }
                    next.askWhereToSave = request.value == "true"
                default: throw ChromiumLayoutFailure(code: "request", message: "Flare's own setting for that is not offered in this preview.")
                }
                next = next.sanitized()
                try settingsStore.save(next)
                settings = next
            }
            var reply = ChromiumLayoutReply(ok: true)
            reply.settingsInfo = try settingsInfo(profile: request.profile)
            return reply
        case .peekDecision:
            // `name` is the click: "shift" for a Shift-click, "link" for a plain link click. A plain click peeks only
            // when it leaves the site of a pinned page or Favorite (`id`), so those pages keep their place.
            guard case .success(let target) = PeekRules.evaluate(request.url.flatMap(URL.init(string:))) else { return ChromiumLayoutReply(ok: true, peek: false) }
            switch request.name {
            case "shift": return ChromiumLayoutReply(ok: true, peek: settings.shiftClickPeek)
            case "link":
                guard settings.peekOutgoingLinks, let id = request.id else { return ChromiumLayoutReply(ok: true, peek: false) }
                switch document.layout.location(of: id) {
                case .pinned, .favorite: break
                default: return ChromiumLayoutReply(ok: true, peek: false)
                }
                let gesture = PeekGesture(isLinkActivation: true)
                return ChromiumLayoutReply(ok: true, peek: PeekRules.requestsAutomaticPeek(gesture, from: request.source.flatMap(URL.init(string:)), to: target))
            default: throw ChromiumLayoutFailure(code: "request", message: "Say how the link was clicked.")
            }
        case .powerups:
            return ChromiumLayoutReply(ok: true, powerups: ChromiumPowerups(settings))
        case .autofillInfo:
            var reply = ChromiumLayoutReply(ok: true); reply.autofill = ChromiumAutofill.info(isPrivate: request.isPrivate == true); return reply
        case .copyPageLink:
            let format: ChromiumClipboardActions.CopyFormat
            switch request.name {
            case "address": format = .address
            case "markdown": format = .markdown
            case "quote": format = .quote
            default: throw ChromiumLayoutFailure(code: "clipboard", message: "Choose a link format.")
            }
            switch MainActor.assumeIsolated({ ChromiumClipboardActions.copy(address: request.url ?? "", title: request.title ?? "", format: format, selection: request.value) }) {
            case .success(let message):
                var reply = ChromiumLayoutReply(ok: true); reply.feedback = message; return reply
            case .failure(let failure): throw ChromiumLayoutFailure(code: "clipboard", message: failure.message)
            }
        case .pasteAndGo:
            switch MainActor.assumeIsolated({ ChromiumClipboardActions.pasteAndGo(engine: settings(profile: request.profile, isPrivate: request.isPrivate == true).searchEngine, siteSearches: settings.siteSearches) }) {
            case .success(let url):
                var reply = ChromiumLayoutReply(ok: true); reply.address = url.absoluteString; return reply
            case .failure(let failure): throw ChromiumLayoutFailure(code: "clipboard", message: failure.message)
            }
        case .resolveAddress:
            // What was typed in the page bar, resolved as in the WebKit app: an http(s) address, a site search or a
            // search on the chosen engine. `name` is the typed text.
            guard let typed = request.name,
                  let url = AddressResolver.resolve(typed, engine: settings(profile: request.profile, isPrivate: request.isPrivate == true).searchEngine, siteSearches: settings.siteSearches) else {
                return ChromiumLayoutReply(ok: true)
            }
            var reply = ChromiumLayoutReply(ok: true)
            reply.address = url.absoluteString
            return reply
        case .profiles:
            return ChromiumLayoutReply(ok: true, profiles: ChromiumProfiles(try profileState.get()))
        case .linkPreviewScript:
            // The shared hover script, in the page's world, answering through CEF's message router.
            guard settings.linkSummaries else { return ChromiumLayoutReply(ok: true) }
            let configuration = AutoLinkSummarySites.scriptConfiguration(automatic: settings.autoLinkSummaries, enabled: settings.autoLinkSummarySites)
            return ChromiumLayoutReply(ok: true, script: LinkPreviewScript.source(configuration: configuration, bridge: .cefQuery(function: "flareQuery")))
        case .linkSummaryDecision:
            // A page's request is only a hint: the settings and site rules are applied again here. `url` is the link,
            // `source` the page, `name` the script's mode.
            guard settings.linkSummaries, let address = request.url else { return ChromiumLayoutReply(ok: true) }
            var reply = ChromiumLayoutReply(ok: true)
            switch request.name {
            case "shift": reply.trigger = "shift"
            case "auto":
                guard settings.autoLinkSummaries, let link = LinkSummaryRules.fetchable(address),
                      AutoLinkSummarySites.permits(page: request.source.flatMap(URL.init(string:)), link: link, enabled: settings.autoLinkSummarySites) else { return reply }
                reply.trigger = "auto"
            default: break
            }
            return reply
        case .profileCleanup:
            return ChromiumLayoutReply(ok: true, cleanup: try profileState.get().pendingDeletionIDs)
        case .finishProfileCleanup:
            let id = try request.requiredID()
            var next = try profileState.get()
            next.pendingDeletionIDs.removeAll { $0 == id }
            try profileStore.save(next); profileState = .success(next)
            return ChromiumLayoutReply(ok: true)
        case .deleteProfile:
            let id = try request.requiredID()
            let current = try profileState.get()
            guard current.profiles.contains(where: { $0.id == id }) else { throw ChromiumLayoutFailure(code: "profile", message: "That profile no longer exists.") }
            // Its data folder belongs to a live CEF context while a window uses it.
            let name = current.profiles.first(where: { $0.id == id })?.name ?? "This profile"
            if let blocker = ChromiumProfileRemoval.blocker(name: name, openWindows: windowProfiles.values.filter { $0 == id }.count) {
                throw ChromiumLayoutFailure(code: "profile", message: blocker)
            }
            let next = current.removing(id)
            try profileStore.save(next); profileState = .success(next)
            // Its remembered site choices go with it; a failed clear stays pending and is retried at the next launch.
            if Thread.isMainThread { _ = MainActor.assumeIsolated { siteStore.clearProfile(id) } }
            NotificationCenter.default.post(name: Notification.Name("FlareLayoutDidChange"), object: nil)
            return ChromiumLayoutReply(ok: true, profiles: ChromiumProfiles(next))
        case .createProfile, .renameProfile, .assignProfile:
            let current = try profileState.get()
            var next = current
            var created: UUID?
            switch request.operation {
            case .createProfile:
                switch current.adding(name: request.name ?? "", icon: request.icon) {
                case .success(let (document, profile)): next = document; created = profile.id
                case .failure(let reason): throw ChromiumLayoutFailure(code: "profile", message: reason.description)
                }
            case .renameProfile:
                switch current.renaming(try request.requiredID(), to: request.name ?? "") {
                case .success(let document): next = document
                case .failure(let reason): throw ChromiumLayoutFailure(code: "profile", message: reason.description)
                }
            default:
                // `id` is the Space; `profile` is the profile, or absent for Default.
                let space = try request.requiredID()
                guard document.layout.workspace(space) != nil else { throw ModelError.unknownWorkspace }
                if let profile = request.profile, !current.profiles.contains(where: { $0.id == profile }) {
                    throw ChromiumLayoutFailure(code: "profile", message: "That profile no longer exists.")
                }
                next = current.assigning(space, to: request.profile)
            }
            try profileStore.save(next)
            profileState = .success(next)
            NotificationCenter.default.post(name: Notification.Name("FlareLayoutDidChange"), object: nil)
            return ChromiumLayoutReply(ok: true, id: created, profiles: ChromiumProfiles(next))
        case .setPowerup:
            var next = settings
            let on = request.select ?? false
            switch request.name {
            case "askPage": next.askPageEnabled = on
            case "linkSummaries": next.linkSummaries = on
            case "autoLinkSummaries": next.autoLinkSummaries = on
            case "shiftClickPeek": next.shiftClickPeek = on
            case "peekOutgoingLinks": next.peekOutgoingLinks = on
            case "optionCommandClickQuickWindow": next.optionCommandClickQuickWindow = on
            case "instantLinks": next.instantLinks = on
            case "tidyByTopic": next.tidyByTopic = on
            case "tidyTitlesByModel": next.tidyTitlesByModel = on
            case "boostsEnabled": next.boostsEnabled = on
            case "shareTheme": next.shareThemeWithWebsites = on
            case "autoPiP": next.automaticPictureInPicture = on
            default: throw ChromiumLayoutFailure(code: "request", message: "Choose a Powerup.")
            }
            try settingsStore.save(next)
            settings = next
            if request.name == "tidyByTopic", !on { cancelTopicTidy() }
            if request.name == "tidyTitlesByModel", !on { cancelTitleRefinement() }
            return ChromiumLayoutReply(ok: true, powerups: ChromiumPowerups(next))
        case .boostStyle:
            // The page script re-checks its own origin, so a stale script applies nothing elsewhere. With Site Styles switched
            // off globally the table is empty, so the same script removes whatever it applied earlier.
            // Only this reply puts Site Style CSS in a page, so a site this launch never styled has nothing to remove: no script
            // is sent for it (most frames of most pages), instead of an empty table run in every frame after every load.
            let origin = request.url.flatMap(URL.init(string:)).flatMap { WebOrigin(url: $0)?.description }
            guard settings.boostsEnabled, case .success(let boosts) = boostState, let origin else {
                let styled = origin.map(boostStyledOrigins.contains) ?? !boostStyledOrigins.isEmpty
                return ChromiumLayoutReply(ok: true, script: styled ? BoostScript.source(table: [:]) : nil)
            }
            let entries = boosts.boosts.filter { $0.origin == origin && $0.appliesStyle }.map { BoostScript.Entry(id: $0.id.uuidString, css: $0.css) }
            if entries.isEmpty, !boostStyledOrigins.contains(origin) { return ChromiumLayoutReply(ok: true) }
            boostStyledOrigins.insert(origin)
            return ChromiumLayoutReply(ok: true, script: BoostScript.source(table: entries.isEmpty ? [:] : [origin: entries]))
        case .boostScripts:
            // Every Site Style whose JavaScript runs; empty (so native code removes every registration) when Site Styles are off.
            let scripts = (try? boostState.get()).map { BoostDocumentStart.scripts(in: $0, boostsEnabled: settings.boostsEnabled) } ?? []
            var reply = ChromiumLayoutReply(ok: true)
            reply.scripts = scripts
            return reply
        case .themeStyle:
            // "Let websites read your Space colors": the page's Space palette as CSS variables. Off, in private
            // windows and for pages outside a Space nothing is sent; `select` (the setting just changed) asks for the
            // removal script instead so open pages drop the variables.
            // Private pages never had the variables, so there is nothing to remove from them either.
            guard request.isPrivate != true else { return ChromiumLayoutReply(ok: true) }
            let palette: [String: String]?
            if settings.shareThemeWithWebsites, let id = request.id,
               let workspace = (try? pageInfo(id))?.workspace, let space = document.layout.workspace(workspace) {
                palette = ThemeVariables.palette(for: space)
            } else { palette = nil }
            guard palette != nil || request.select == true else { return ChromiumLayoutReply(ok: true) }
            return ChromiumLayoutReply(ok: true, script: ThemeVariables.script(palette))
        case .boostSelector:
            // A page-reported selector is only a proposal: it must pass the same validation as typed input.
            switch BoostSelector.validate(request.name ?? "") {
            case .success(let selector): return ChromiumLayoutReply(ok: true, address: selector)
            case .failure(let error): throw ChromiumLayoutFailure(code: "selector", message: error.description)
            }
        case .boostPickScript:
            // The picker script for one pick; `name` is the single-use token native code generated for it.
            guard let token = request.name, token.utf8.count <= 100 else { throw ChromiumLayoutFailure(code: "request", message: "A pick needs its token.") }
            return ChromiumLayoutReply(ok: true, script: BoostPicker.source(bridge: .devToolsBinding(function: BoostPicker.binding, token: token)))
        case .siteDataScope:
            // The single web origin whose stored data is cleared, and the DevTools storage types for the chosen kind.
            guard let url = request.url.flatMap(URL.init(string: )), let origin = WebOrigin(url: url)?.description else {
                throw ChromiumLayoutFailure(code: "url", message: "Open a web page first.")
            }
            let types: String
            switch request.name {
            case "cookies": types = "cookies"
            case "cache": types = "cache_storage"
            default: throw ChromiumLayoutFailure(code: "request", message: "Choose cookies or cache.")
            }
            var reply = ChromiumLayoutReply(ok: true, address: origin)
            reply.source = types
            return reply
        case .listBoosts:
            return ChromiumLayoutReply(ok: true, boosts: try boostState.get().boosts.map(ChromiumBoostInfo.init))
        case .importBoost:
            let url = try request.fileURL()
            let values = try? url.resourceValues(forKeys: [.fileSizeKey])
            guard (values?.fileSize ?? 0) <= BoostTransfer.maxFileBytes, let data = try? Data(contentsOf: url) else {
                throw ChromiumLayoutFailure(code: "boost", message: "That file cannot be read as a Site Style.")
            }
            let received: BoostTransfer.Received
            switch BoostTransfer.read(data) {
            case .success(let value): received = value
            case .failure(let error): throw ChromiumLayoutFailure(code: "boost", message: error.description)
            }
            let (next, boost) = try boostEdit(try boostState.get().adding(received.draft))
            try commitBoosts(next)
            return ChromiumLayoutReply(ok: true, id: boost.id)
        case .saveBoost:
            // A new Site Style when no id is given. Editing keeps the Site Style's switch and any JavaScript it carries.
            let current = try boostState.get()
            var draft = BoostDraft(name: request.name ?? "", origin: request.url ?? "", css: request.css ?? "")
            let result: Result<(BoostDocument, Boost), BoostError>
            if request.id == nil { draft.js = request.js ?? "" }
            if let id = request.id {
                guard let existing = current.boosts.first(where: { $0.id == id }) else { throw ChromiumLayoutFailure(code: "boost", message: BoostError.notFound.description) }
                draft.enabled = existing.enabled; draft.js = request.js ?? existing.js; draft.runsScript = existing.runsScript
                result = current.replacing(id, with: draft)
            } else {
                result = current.adding(draft)
            }
            let (next, boost) = try boostEdit(result)
            try commitBoosts(next)
            return ChromiumLayoutReply(ok: true, id: boost.id)
        case .setBoostEnabled:
            let (next, _) = try boostEdit(try boostState.get().setting(enabled: request.select ?? true, for: try request.requiredID()))
            try commitBoosts(next)
            return ChromiumLayoutReply(ok: true)
        case .setBoostScript:
            // The receiver's own consent: a Site Style that arrives with JavaScript never runs it until this is on.
            let current = try boostState.get()
            guard let existing = current.boosts.first(where: { $0.id == request.id }) else { throw ChromiumLayoutFailure(code: "boost", message: BoostError.notFound.description) }
            var draft = BoostDraft(existing)
            draft.runsScript = request.select ?? false
            let (next, _) = try boostEdit(current.replacing(existing.id, with: draft))
            try commitBoosts(next)
            return ChromiumLayoutReply(ok: true)
        case .deleteBoost:
            let (next, _) = try boostEdit(try boostState.get().removing(try request.requiredID()))
            try commitBoosts(next)
            return ChromiumLayoutReply(ok: true)
        default: return nil
        }
    }

    private func boostEdit(_ result: Result<(BoostDocument, Boost), BoostError>) throws -> (BoostDocument, Boost) {
        switch result {
        case .success(let value): return value
        case .failure(let error): throw ChromiumLayoutFailure(code: "boost", message: error.description)
        }
    }

    /// Saves first; memory changes only after the file does.
    private func commitBoosts(_ next: BoostDocument) throws {
        try boostStore.save(next)
        boostState = .success(next)
    }

    /// `frames` maps open window IDs to native frames; frames for other windows are dropped.
    func saveWindowSession(frames: [String: [Double]]) throws {
        guard let primary = primaryWindow else { return }
        // The primary is always a Default window (Chrome opens the first window in Default); profile windows are
        // saved with their profile and reopened in it.
        let defaults = openOrder.filter { windowProfiles[$0] == nil }
        let next = defaults.contains(primary) || defaults.isEmpty ? primary : defaults[0]
        let profiles = windowProfiles.filter { openOrder.contains($0.key) }
        try DocumentStore<ChromiumWindowIdentity>(directory: directory)
            .save(ChromiumWindowIdentity(primary: next, additional: openOrder.filter { $0 != next }, frames: frames, profiles: profiles).sanitized())
    }

    /// The window's layout after a request. The Archive (up to 10,000 entries) is left out except for a full `snapshot`: no
    /// other caller reads it, and encoding it made every reply slow once the Archive grew.
    func reply(window: UUID, id: UUID? = nil, warnings: [String] = [], includeArchive: Bool = false) -> ChromiumLayoutReply {
        var projected = windows[window]?.projecting(document.layout)
        if !includeArchive { projected?.archive = [] }
        return ChromiumLayoutReply(ok: true, id: id, layout: projected, splits: document.splits,
            workspace:projected?.selectedWorkspaceID,selectedPage:projected?.selectedID,
            warnings: warnings.isEmpty ? nil : warnings)
    }
}

/// File > New Blank Window: which window is the blank one. The request makes a numbered claim and the window made for it
/// carries that number; only a window carrying a pending number claims it, once. A window the person opens meanwhile (a
/// Default window from File > New Window, a restored one) has no number and never takes the blank window's identity.
/// `claimUntagged` is the engine fallback for builds that cannot tag a window (stock CEF): the oldest pending claim goes to
/// the next window, the old rule, and it is never used for a window that has a tag.
struct ChromiumBlankWindowClaims: Equatable {
    static let capacity = 8
    private(set) var pending: [UInt64] = []
    private var last: UInt64 = 0
    mutating func request() -> UInt64 {
        last += 1
        pending.append(last)
        if pending.count > Self.capacity { pending.removeFirst() }
        return last
    }
    mutating func cancel(_ token: UInt64) { pending.removeAll { $0 == token } }
    /// True once for a pending token; 0 (no tag), an unknown or an already claimed token claim nothing.
    mutating func claim(tag: UInt64) -> Bool {
        guard tag != 0, let index = pending.firstIndex(of: tag) else { return false }
        pending.remove(at: index)
        return true
    }
    mutating func claimUntagged() -> Bool {
        guard !pending.isEmpty else { return false }
        pending.removeFirst()
        return true
    }
}

@MainActor private var blankClaims = ChromiumBlankWindowClaims()

@_cdecl("FlareLayoutBlankRequest")
public func flareLayoutBlankRequest() -> UInt64 {
    guard Thread.isMainThread else { return 0 }
    return MainActor.assumeIsolated { blankClaims.request() }
}
@_cdecl("FlareLayoutBlankCancel")
public func flareLayoutBlankCancel(_ token: UInt64) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { blankClaims.cancel(token) }
}
/// A window that carries `tag` (0 when it has none) is being registered. `untaggedFallback` lets a window with no tag take
/// the oldest pending claim (only for engines that cannot tag windows).
@_cdecl("FlareLayoutBlankClaim")
public func flareLayoutBlankClaim(_ tag: UInt64, _ untaggedFallback: Bool) -> Bool {
    guard Thread.isMainThread else { return false }
    return MainActor.assumeIsolated { tag != 0 ? blankClaims.claim(tag: tag) : (untaggedFallback && blankClaims.claimUntagged()) }
}

/// The address a blank tab of a regular window loads: Flare's start page, unconditionally (FlareLayoutFreeString frees it);
/// NULL only when there is no window to read the Space from.
@_cdecl("FlareLayoutStartPageAddress")
public func flareLayoutStartPageAddress(_ handle: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let handle else { return nil }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    return MainActor.assumeIsolated { () -> UnsafeMutablePointer<CChar>? in
        guard let window = owner.activeWindow, let selection = owner.windows[window] else { return nil }
        let space = selection.projecting(owner.document.layout).currentWorkspace
        let settings = owner.activeSettings(workspace: space.id, isPrivate: false)
        let favorites = (space.favorites + space.pinnedPages).map { FlareStartPage.Favorite(title: $0.displayTitle, address: $0.url, icon: ChromiumFavicons.shared.startPageDataURI(for: $0.url)) }
        return strdup(FlareStartPage.newTabAddress(settings: settings, favorites: favorites, theme: owner.theme(window: window), systemScheme: PanelChrome.systemScheme))
    }
}

/// Where a saved native window frame reopens: the saved size and position moved (and, if larger, shrunk) onto the
/// connected screen it overlaps most, or onto the first screen when it overlaps none (a display that is gone).
enum ChromiumWindowPlacement {
    static func placed(_ saved: [Double], onScreens screens: [[Double]]) -> [Double]? {
        let valid = screens.filter { $0.count == 4 && $0.allSatisfy(\.isFinite) && $0[2] > 0 && $0[3] > 0 }
        guard saved.count == 4, saved.allSatisfy(\.isFinite), saved[2] >= 200, saved[3] >= 150, let first = valid.first else { return nil }
        func overlap(_ screen: [Double]) -> Double {
            let width = min(saved[0] + saved[2], screen[0] + screen[2]) - max(saved[0], screen[0])
            let height = min(saved[1] + saved[3], screen[1] + screen[3]) - max(saved[1], screen[1])
            return width > 0 && height > 0 ? width * height : 0
        }
        var target = first
        var best = overlap(first)
        for screen in valid.dropFirst() where overlap(screen) > best { target = screen; best = overlap(screen) }
        let width = min(saved[2], target[2]), height = min(saved[3], target[3])
        let x = min(max(saved[0], target[0]), target[0] + target[2] - width)
        let y = min(max(saved[1], target[1]), target[1] + target[3] - height)
        return [x, y, width, height]
    }
}

private struct ChromiumWindowIdentity: VersionedDocument {
    static let fileName = "chromium-window-identity.json"
    static let currentVersion = 1
    var version = currentVersion
    var primary: UUID
    var additional: [UUID] = []
    /// Native window frames (x, y, width, height in screen points) keyed by window UUID string.
    var frames: [String: [Double]] = [:]
    /// Additional windows that belonged to a profile; the rest were Default.
    var profiles: [UUID: UUID] = [:]

    init(primary: UUID, additional: [UUID] = [], frames: [String: [Double]] = [:], profiles: [UUID: UUID] = [:]) {
        self.primary = primary; self.additional = additional; self.frames = frames; self.profiles = profiles
    }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        primary = try values.decode(UUID.self, forKey: .primary)
        // Files written before additional-window restoration have no list.
        additional = try values.decodeIfPresent([UUID].self, forKey: .additional) ?? []
        frames = try values.decodeIfPresent([String: [Double]].self, forKey: .frames) ?? [:]
        profiles = try values.decodeIfPresent([UUID: UUID].self, forKey: .profiles) ?? [:]
    }
    private enum CodingKeys: String, CodingKey { case version, primary, additional, frames, profiles }
    func encode(to encoder: Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(version, forKey: .version)
        try values.encode(primary, forKey: .primary)
        try values.encode(additional, forKey: .additional)
        try values.encode(frames, forKey: .frames)
        try values.encodeSorted(profiles, forKey: .profiles)
    }
    func sanitized() -> Self {
        var unique: [UUID] = []
        for id in additional where id != primary && !unique.contains(id) { unique.append(id) }
        let kept = Array(unique.prefix(WindowDocument.maxWindows - 1))
        let owners = Set(([primary] + kept).map(\.uuidString))
        let valid = frames.filter { key, frame in
            owners.contains(key) && frame.count == 4 && frame.allSatisfy { $0.isFinite && abs($0) <= 100_000 }
                && frame[2] >= 200 && frame[3] >= 150
        }
        return ChromiumWindowIdentity(primary: primary, additional: kept, frames: valid, profiles: profiles.filter { kept.contains($0.key) })
    }
}
private struct ChromiumPageInfo: Encodable {
    var id: UUID
    var workspace: UUID
    var title: String
    var url: String?
    var kind: String
    var canLoad: Bool
    /// The page this window's Space selects next if this one closes (nil unless this page is the Space's selection).
    var closeSuccessor: UUID? = nil
}

private struct ChromiumLayoutFailure: Error, Codable, LocalizedError {
    var errorDescription: String? { message }
    var code: String
    var message: String
}
private struct ChromiumImportPreview: Encodable {
    var token:UUID
    var spaces:Int
    var pages:Int
    var skipped:Int
    var problems:[String]
}
private struct ChromiumLayoutReply: Encodable {
    var ok: Bool
    var id: UUID? = nil
    var layout: BrowserModel? = nil
    var splits: SplitDocument? = nil
    var splitToken: UUID? = nil
    var workspace: UUID? = nil
    var selectedPage: UUID? = nil
    var page: ChromiumPageInfo? = nil
    var pageWorkspaces: [String: UUID]? = nil
    var sidebar: ChromiumSidebarLayout? = nil
    var warnings: [String]? = nil
    var error: ChromiumLayoutFailure? = nil
    var importPreview: ChromiumImportPreview? = nil
    var importReport: ImportReport? = nil
    var bookmarksHTML: String? = nil
    /// For downloadEvent: the item continues a Retry the person cancelled before it started; the engine cancels it.
    var downloadCancel: Bool? = nil
    var canReopen:Bool? = nil
    var restoreWindows: Int? = nil
    var restoreProfiles: [UUID]? = nil
    var frame: [Double]? = nil
    var script: String? = nil
    /// For adoptForSplit: the Space the page came from, so a cancelled split can put it back.
    var home: UUID? = nil
    var boosts: [ChromiumBoostInfo]? = nil
    var scripts: [BoostDocumentStart.Script]? = nil
    /// Where a `siteDataScope` reply says to clear: DevTools storage types (comma separated).
    var source: String? = nil
    var preferences: ChromiumPreferences? = nil
    var fileName: String? = nil
    var peek: Bool? = nil
    var powerups: ChromiumPowerups? = nil
    var profiles: ChromiumProfiles? = nil
    /// Deleted profiles whose data folders still need removing.
    var cleanup: [UUID]? = nil
    /// "shift" or "auto" when a link summary request is accepted.
    var trigger: String? = nil
    /// The address resolved from what was typed in the page bar.
    var feedback: String? = nil
    var address: String? = nil
    /// Saved addresses to return pinned tabs and Favorites to.
    var resets: [ChromiumPageReset]? = nil
    /// Command bar results.
    var palette: [ChromiumPaletteItem]? = nil
    /// Where to ask for search suggestions for the palette query, when asking is allowed.
    var suggestionURL: String? = nil
    /// The user's shortcut changes by command name; a `.none` binding removes a shortcut.
    var shortcuts: [String: KeyBinding]? = nil
    /// The first page of a folder Instant Links just made; the caller shows it.
    var opened: UUID? = nil
    /// Every page of that folder, in order; WebKit opens them all as tabs and shows the first.
    var openedAll: [UUID]? = nil
    /// Pages a Delete Folder archived; the shell closes their tabs.
    var closedPages: [UUID]? = nil
    /// The document app chosen for New Document (a raw `DocumentApp` value).
    var documentApp: String? = nil
    /// Downloads: where one goes, the list, Chromium steps to run, and the file an Open or Reveal acted on.
    var download: ChromiumDownloadPlan? = nil
    var downloads: [ChromiumDownloadRow]? = nil
    var downloadNatives: [ChromiumDownloadNative]? = nil
    var downloadFile: String? = nil
    var settingsInfo: ChromiumSettingsInfo? = nil
    /// The Dock icon style in effect (Monochrome interface overrides the chosen style).
    var appIcon: String? = nil
    /// Quick Window settings and decisions.
    var quickWindow: ChromiumQuickWindow? = nil
    /// Where Chrome's password and autofill managers open, and the preferences behind the on/off switches.
    var autofill: ChromiumAutofill.Info? = nil
    /// The saved sidebar width, and whether the drag that set it collapses the sidebar instead.
    var sidebarWidth: Double? = nil
    var collapse: Bool? = nil
    /// Site permission choices (and, for a decision request, the answer).
    var sitePermissions: ChromiumSitePermissions? = nil
    /// The row the sidebar offers for media in a page that is not on screen.
    var media: ChromiumMediaPlayer? = nil
    /// Pages with media playing now; their sidebar rows offer a mute button.
    var playingBrowsers: [Int]? = nil
    /// The idle sweep: pages to unload and tabs due for (or, after archiveInactive, moved to) the Archive.
    var idle: ChromiumIdlePlan? = nil
}

struct ChromiumPageReset: Codable, Equatable { var id: UUID; var url: String }

/// A command bar result and the sidebar action that carries it out in a Chromium window.
struct ChromiumPaletteItem: Codable, Equatable, Identifiable {
    struct Step: Codable, Equatable {
        var operation: String
        var command: String? = nil
        var record: UUID? = nil
        var workspace: UUID? = nil
        var name: String? = nil
        /// The page a split joins; absent means the window's selected page.
        var anchor: UUID? = nil
    }
    var id: String
    var kind: String
    var label: String
    var title: String
    var subtitle: String
    var shortcut: String?
    var symbol: String
    var intent: String
    var step: Step

    init(id: String, kind: String, label: String, title: String, subtitle: String, shortcut: String?, symbol: String, intent: String, step: Step) {
        self.id = id; self.kind = kind; self.label = label; self.title = title; self.subtitle = subtitle
        self.shortcut = shortcut; self.symbol = symbol; self.intent = intent; self.step = step
    }

    /// nil for results the Chromium window cannot carry out yet.
    init?(_ result: PaletteResult, workspace: UUID, selected: UUID? = nil, extensions: [UUID: String] = [:]) {
        func command(_ name: String) -> Step { Step(operation: "command", command: name) }
        let step: Step
        switch result.action {
        case .selectTab(let id): step = Step(operation: "openPage", record: id)
        case .switchSpace(let id): step = Step(operation: "selectWorkspace", workspace: id)
        case .openInNewTab(let url): step = Step(operation: "navigate", name: url.absoluteString)
        case .newTab: step = Step(operation: "new")
        case .toggleSidebar: step = Step(operation: "toggle")
        case .reopenClosedTab: step = command("IDC_RESTORE_TAB")
        case .reload: step = command("IDC_RELOAD")
        case .forceReload: step = command("IDC_RELOAD_BYPASSING_CACHE")
        case .stopLoading: step = command("IDC_STOP")
        case .goBack: step = command("IDC_BACK")
        case .goForward: step = command("IDC_FORWARD")
        case .find: step = command("IDC_FIND")
        case .clearCookiesAndReload: step = Step(operation: "clearSiteData", name: "cookies")
        case .clearCacheAndReload: step = Step(operation: "clearSiteData", name: "cache")
        case .zoomIn: step = command("IDC_ZOOM_PLUS")
        case .zoomOut: step = command("IDC_ZOOM_MINUS")
        case .zoomReset: step = command("IDC_ZOOM_NORMAL")
        case .pageTool(.printPage): step = command("IDC_PRINT")
        case .performExtension(let installation, let command):
            // The action runs as a click on the extension's button; a named manifest command is dispatched by name.
            guard let id = extensions[installation] else { return nil }
            step = command == nil ? Step(operation: "runExtension", name: id) : Step(operation: "runExtensionCommand", command: command, name: id)
        case .tidyTabs: step = Step(operation: "tidyTabs", workspace: workspace)
        case .undoTidyTabs: step = Step(operation: "undoTidy", workspace: workspace)
        case .tidyTitles: step = Step(operation: "tidyTitles", workspace: workspace)
        case .undoTidyTitles: step = Step(operation: "undoTidyTitles", workspace: workspace)
        case .splitWith(let page, let direction):
            // A page of this Space beside the selected one: the same step the sidebar's "Add … Split" menu sends.
            guard let selected else { return nil }
            step = Step(operation: "splitPage", record: page, name: direction.rawValue, anchor: selected)
        case .toggleToolbar: step = Step(operation: "toggleToolbar")
        case .openInNewWindow:
            guard let selected else { return nil }
            step = Step(operation: "openInNewWindow", record: selected)
        case .newDocument: step = Step(operation: "newDocument")
        case .toggleSplitExpansion: step = Step(operation: "toggleSplitExpansion")
        case .openLibrary(.boosts): step = Step(operation: "showBoosts")
        case .openLibrary(.archive): step = Step(operation: "showArchive")
        case .openLibrary(.downloads): step = Step(operation: "showDownloads")
        case .openLibrary(.history): step = command("IDC_SHOW_HISTORY")
        default: return nil
        }
        id = result.id; kind = result.kind.rawValue; label = result.kind.label
        title = result.title; subtitle = result.subtitle; shortcut = result.shortcut
        symbol = (result.kind == .command ? result.action.symbol : nil) ?? result.kind.symbol
        intent = result.intentLabel(opensNewTab: false)
        self.step = step
    }
}
/// Profiles and which Spaces use them; Spaces not listed use Default.
struct ChromiumProfiles: Codable, Equatable {
    struct Profile: Codable, Equatable, Identifiable { var id: UUID; var name: String; var icon: String? }
    var profiles: [Profile]
    var assignments: [String: UUID]
    init(_ document: ProfileDocument) {
        profiles = document.profiles.map { Profile(id: $0.id, name: $0.name, icon: $0.icon) }
        assignments = Dictionary(uniqueKeysWithValues: document.assignments.map { ($0.key.uuidString, $0.value) })
    }
}
/// The Powerups the Chromium preview offers, as stored in Flare's settings.
struct ChromiumPowerups: Codable, Equatable {
    var askPage: Bool
    var linkSummaries: Bool
    var autoLinkSummaries: Bool
    var shiftClickPeek: Bool
    var peekOutgoingLinks: Bool
    var instantLinks: Bool
    var tidyByTopic: Bool
    /// Tidy Titles also asks the local model to refine names the plain shortening leaves long.
    var tidyTitlesByModel: Bool
    var optionCommandClickQuickWindow: Bool
    /// Settings ▸ "Apply Site Styles to websites", and "Let websites read your Space colors".
    var boostsEnabled: Bool
    var shareTheme: Bool
    /// Settings ▸ "Enable Keep videos playing in Picture in Picture when you switch tabs" (on by default, as in the WebKit app).
    var autoPiP: Bool
    init(_ settings: AppSettings) {
        boostsEnabled = settings.boostsEnabled; shareTheme = settings.shareThemeWithWebsites
        autoPiP = settings.automaticPictureInPicture
        optionCommandClickQuickWindow = settings.optionCommandClickQuickWindow
        instantLinks = settings.instantLinks; tidyByTopic = settings.tidyByTopic; tidyTitlesByModel = settings.tidyTitlesByModel
        askPage = settings.askPageEnabled; linkSummaries = settings.linkSummaries; autoLinkSummaries = settings.autoLinkSummaries
        shiftClickPeek = settings.shiftClickPeek; peekOutgoingLinks = settings.peekOutgoingLinks
    }
}
/// Chromium preview choices that have no shared Flare setting yet.
struct ChromiumPreferences: VersionedDocument {
    static let fileName = "chromium-preferences.json"
    static let currentVersion = 1
    var version = currentVersion
    /// Off by default, as in the WebKit app.
    var tidyDownloads = false
    func sanitized() -> Self { self }
}
struct ChromiumBoostInfo: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var origin: String
    var enabled: Bool
    var css: String
    /// The Site Style's JavaScript, for the editor; empty when it has none.
    var js: String
    /// The Site Style carries JavaScript; it runs only while `runsScript` (the user's own switch) and `enabled` are on.
    var hasScript: Bool
    var runsScript: Bool
    init(_ boost: Boost) {
        id = boost.id; name = boost.name; origin = boost.origin; enabled = boost.enabled; css = boost.css
        js = boost.js
        runsScript = boost.runsScript
        hasScript = !boost.js.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
private struct ChromiumLayoutRequest: Decodable {
    enum Operation: String, Decodable {
        case openWindow, closeWindow, snapshot, selectWorkspace, selectTab, nativeWindow, pageInfo, pageWorkspaces
        case createWorkspace, renameWorkspace, deleteWorkspace, createTab, updateTab, pin, favorite, unpin, unfavorite, move, renameTab, closeTab, toggleFolder
        case previewImportFile, commitImport, cancelImport, exportBookmarks
        case setWorkspaceTheme, setWorkspaceGlyph, setWorkspaceIcon, moveWorkspace
        case archiveStatus, reopenClosed, restoreArchived, saveWindowSession, reorderTab, prepareSplit, placeSplit, clearSplit, setSplitWeights, toggleSplitExpansion
        case boostStyle, boostScripts, setBoostScript, themeStyle, boostSelector, boostPickScript, siteDataScope, listBoosts, importBoost, saveBoost, setBoostEnabled, deleteBoost, preferences, setTidyDownloads, downloadName, peekDecision, powerups, setPowerup
        case downloadPlan, downloadEvent, downloadResumable, downloadAction, downloads, privateDownloadsEnded, setSetting, profileSettings
        case profiles, createProfile, renameProfile, assignProfile, deleteProfile, profileCleanup, finishProfileCleanup
        case linkPreviewScript, linkSummaryDecision, resolveAddress, palette, copyPageLink, pasteAndGo
        case tidyTabs, undoTidy, tidyTitles, undoTidyTitles, place, createFolder, renameFolder, deleteFolder, setPageIcon
        case resetPinnedTab, resetSpacePinned, dropOn, moveTabs, pinTabs, favoriteTabs, adoptForSplit
        case autofillInfo
        case toggleToolbar, appIcon, setAppIcon, newDocument, documentApp, setDocumentApp, instantLinks, shortcuts, setShortcuts
        case quickWindow, quickWindowClick, quickWindowDue, archiveQuickWindow, setQuickWindowArchive, setQuickWindowShortcut
        case sidebarWidth, setSidebarWidth
        case sitePermissions, setSitePermission, decideSitePermission, forgetSite
        case mediaScript, mediaReport, mediaPlayer, mediaAction, mediaForget
        case idlePlan, archiveInactive
        case clearToday
        var editsWorkspaceAppearance:Bool {
            switch self {
            case .setWorkspaceTheme,.setWorkspaceGlyph,.setWorkspaceIcon,.moveWorkspace: return true
            default: return false
            }
        }
    }
    var operation: Operation
    var window: UUID
    var id: UUID?
    var target: UUID?
    var expectedGroup: SplitGroup?
    var weights: [Double]?
    var expectedSplits: SplitDocument?
    var name: String?
    var title: String?
    var url: String?
    /// For palette: the extension actions the engine lists for the selected page.
    var extensions: [ChromiumExtensionAction]?
    /// For palette: every command of the window's profile's extensions, when the engine lists them (nil on an older engine).
    var extensionCommands: [ChromiumExtensionCommand]?
    /// For palette: suggestions already fetched for `name`, and whether the window is private.
    var suggestions: [String]?
    var isPrivate: Bool?
    /// For setShortcuts: every shortcut change to keep.
    var shortcuts: [String: KeyBinding]?
    var primary: Bool?
    var restore: Bool?
    var folder: UUID?
    var frames: [String: [Double]]?
    /// For nativeWindow: the visible frames (x, y, width, height) of the connected screens, so a saved frame is placed on one.
    var screens: [[Double]]?
    var select: Bool?
    var sidebar: Bool?
    var path:String?
    var token:UUID?
    /// For dropOn: the dragged items in sidebar order, the live address of each by id, and whether to copy.
    var ids:[UUID]?
    var urls:[String:String]?
    var copy:Bool?
    /// For moveTabs with an area (`name`): the item the pages go before in the target Space; absent is the end.
    var before:UUID?
    var theme:WorkspaceTheme?
    var glyph:String?
    var icon:String?
    var css:String?
    /// For saveBoost: the Site Style's JavaScript; absent keeps the JavaScript the Site Style already has.
    var js:String?
    var source:String?
    var profile:UUID?
    /// For createWorkspace: true makes the Space a Default one when no `profile` is named (see ChromiumSpaceProfileRule).
    var defaultProfile: Bool?
    /// For downloadEvent: what Chromium reported about one download item.
    var download: ChromiumDownloadEvent?
    /// For downloadResumable: the profile scope the engine was asked about and the downloads it kept across a restart.
    var downloadScope: String?
    var resumable: [ChromiumResumableDownload]?
    /// For downloadResumable: `path` is the `--flare-test-download-dir` folder, which is the only folder Resume may use.
    var testFolder: Bool?
    /// For downloadResumable under a test folder only: decide from the engine's listing, without `flare_download_resume_info`.
    var resumeUnchecked: Bool?
    /// For setSetting: the new value; absent clears the choice.
    var value: String?
    /// For Quick Window: when the window was last used and the moment asked about, in seconds since 1970.
    var used: Double?
    var now: Double?
    /// For setSidebarWidth: where a drag of the sidebar's edge ended.
    var width: Double?
    /// For the media operations: the page (a Chromium browser identifier), a window's pages, and the ones on screen.
    var browser: Int?
    var browsers: [Int]?
    var visibleBrowsers: [Int]?
    /// For the idle sweep: every live page with a record, and the idle time that unloads one (Flare's rule when absent).
    var pages: [ChromiumLivePage]?
    var seconds: Double?

    /// The saved address of a dragged or chosen page, from the live addresses the caller sent.
    func savedAddress(_ id: UUID) -> String? {
        urls?[id.uuidString].flatMap(URL.init(string:)).flatMap(SessionSanitizer.persistableURL)
    }
    func requiredAddress(_ id: UUID) throws -> String {
        guard let address = savedAddress(id) else { throw ChromiumLayoutFailure(code: "url", message: "A chosen tab has no web address to save.") }
        return address
    }
    func fileURL() throws -> URL {
        guard let path, path.hasPrefix("/"), path.utf8.count <= 32_768, !path.contains("\0") else {
            throw ChromiumLayoutFailure(code:"path",message:"Choose an absolute bookmark file path.")
        }
        return URL(fileURLWithPath:path)
    }
    func requiredID() throws -> UUID {
        guard let id else { throw ChromiumLayoutFailure(code: "request", message: "Choose a page or Space.") }
        return id
    }
    func requiredName() throws -> String {
        guard let name, SessionSanitizer.cleanName(name) != nil else { throw ChromiumLayoutFailure(code: "request", message: "Enter a name.") }
        return name
    }
    func webURL(required: Bool = false) throws -> String? {
        guard let url, !url.isEmpty else {
            if required { throw ChromiumLayoutFailure(code: "url", message: "This action needs a web page address.") }
            return nil
        }
        guard let value = URL(string: url), let clean = SessionSanitizer.persistableURL(value) else {
            throw ChromiumLayoutFailure(code: "url", message: "Only an absolute HTTP or HTTPS page address can be saved.")
        }
        return clean
    }
}

private final class WeakChromiumLayoutOwner {
    weak var value: ChromiumLayoutOwner?
    init(_ value: ChromiumLayoutOwner) { self.value = value }
}
// Accessed only on the main thread. Canonical paths share a single owner even
// when multiple native adapters connect, avoiding whole-document lost writes.
private var chromiumLayoutOwners: [String: WeakChromiumLayoutOwner] = [:]
private final class ChromiumLayoutConnection {
    let owner: ChromiumLayoutOwner
    init(_ owner: ChromiumLayoutOwner) { self.owner = owner }
}

@_cdecl("FlareLayoutCreate")
public func flareLayoutCreate(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread, let bytes, count > 0, count <= 32_768,
          let path = String(data: Data(bytes: bytes, count: count), encoding: .utf8),
          path.hasPrefix("/"), !path.contains("\0") else { return nil }
    let directory = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    chromiumLayoutOwners = chromiumLayoutOwners.filter { $0.value.value != nil }
    let owner = chromiumLayoutOwners[directory.path]?.value ?? ChromiumLayoutOwner(directory: directory)
    chromiumLayoutOwners[directory.path] = WeakChromiumLayoutOwner(owner)
    MainActor.assumeIsolated { ChromiumFavicons.shared.configure(directory: directory) }
    return Unmanaged.passRetained(ChromiumLayoutConnection(owner)).toOpaque()
}

/// Starts the Quick Window shortcut owner. `simulated` (runtime checks) logs registrations instead of touching the system.
/// Nothing is registered unless Flare's saved setting names a key.
@_cdecl("FlareLayoutQuickWindowHotKeyStart")
public func flareLayoutQuickWindowHotKeyStart(_ handle: UnsafeMutableRawPointer?, _ simulated: Bool, _ fire: @convention(c) () -> Void) -> Bool {
    guard Thread.isMainThread, let handle else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    return MainActor.assumeIsolated {
        owner.quickWindowHotKey?.stop()
        owner.quickWindowHotKey = simulated
            ? ChromiumQuickWindowHotKey(registrar: .init(
                register: { key in fputs("Flare: quick window shortcut registered \(key.title)\n", stderr); return nil },
                unregister: { fputs("Flare: quick window shortcut off\n", stderr) }))
            : ChromiumQuickWindowHotKey.system(fire: { fire() })
        owner.applyQuickWindowShortcut()
        return true
    }
}

/// Releases the shortcut at quit.
@_cdecl("FlareLayoutQuickWindowHotKeyStop")
public func flareLayoutQuickWindowHotKeyStop(_ handle: UnsafeMutableRawPointer?) {
    guard Thread.isMainThread, let handle else { return }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    MainActor.assumeIsolated { owner.quickWindowHotKey?.stop(); owner.quickWindowHotKey = nil }
}

@_cdecl("FlareLayoutExecute")
public func flareLayoutExecute(_ handle: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> UnsafeMutablePointer<CChar>? {
    let started = DispatchTime.now().uptimeNanoseconds
    let text = flareLayoutExecuteTimed(handle, bytes, count)
    FlarePerfCounters.add(.layout, DispatchTime.now().uptimeNanoseconds - started, bytes: text.map { strlen($0) } ?? 0)
    return text
}

/// Runtime checks: how much main-thread work the layout bridge and the sidebar views did. Counts only; never saved.
enum FlarePerfCounters {
    enum Kind: Int32, CaseIterable { case layout = 0, sidebarUpdate, stripUpdate, refresh, workspaceRefresh, script, pageResize }
    nonisolated(unsafe) static var counts = [Int](repeating: 0, count: Kind.allCases.count)
    nonisolated(unsafe) static var nanos = [UInt64](repeating: 0, count: Kind.allCases.count)
    nonisolated(unsafe) static var replyBytes = 0
    /// Layout requests by operation, reported as `op_<name>` counts.
    nonisolated(unsafe) static var operations: [String: Int] = [:]
    static func add(_ kind: Kind, _ ns: UInt64, bytes: Int = 0) {
        counts[Int(kind.rawValue)] += 1; nanos[Int(kind.rawValue)] += ns; replyBytes += bytes
    }
}

/// Counts layout changes other than a page's new title or address (`metadata`), synchronously as each is announced: the
/// native shell keeps answers that only such a change can alter (which Space each page is in) until it moves.
enum FlareLayoutGeneration {
    nonisolated(unsafe) static var value: UInt64 = 0
    nonisolated(unsafe) private static var observer: NSObjectProtocol?
    static func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: Notification.Name("FlareLayoutDidChange"), object: nil, queue: nil) { note in
            if (note.userInfo?["metadata"] as? Bool) != true { value &+= 1 }
        }
    }
}

@_cdecl("FlareLayoutGenerationValue")
public func flareLayoutGenerationValue() -> UInt64 { FlareLayoutGeneration.start(); return FlareLayoutGeneration.value }

@_cdecl("FlarePerfCount")
public func flarePerfCount(_ counter: Int32, _ nanoseconds: UInt64) {
    if let kind = FlarePerfCounters.Kind(rawValue: counter) { FlarePerfCounters.add(kind, nanoseconds) }
}

@_cdecl("FlareLayoutPerfCounters")
public func flareLayoutPerfCounters(_ native: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
    let cpu = Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) * 1000 + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1000
    // Called on the main thread: the thread clock is the main thread's own CPU time (the process figure includes Chromium's
    // other threads).
    var thread = timespec(); clock_gettime(CLOCK_THREAD_CPUTIME_ID, &thread)
    let mainCPU = Double(thread.tv_sec) * 1000 + Double(thread.tv_nsec) / 1_000_000
    var report: [String: Any] = ["cpuMs": cpu, "mainThreadCpuMs": mainCPU, "replyBytes": FlarePerfCounters.replyBytes]
    for (name, count) in FlarePerfCounters.operations { report["op_" + name] = count }
    for kind in FlarePerfCounters.Kind.allCases {
        report["\(kind)Count"] = FlarePerfCounters.counts[Int(kind.rawValue)]
        report["\(kind)Ms"] = Double(FlarePerfCounters.nanos[Int(kind.rawValue)]) / 1_000_000
    }
    guard let data = try? JSONSerialization.data(withJSONObject: report) else { return nil }
    return strdup(String(decoding: data, as: UTF8.self))
}

private func flareLayoutExecuteTimed(_ handle: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> UnsafeMutablePointer<CChar>? {
    let result: ChromiumLayoutReply
    do {
        guard Thread.isMainThread else { throw ChromiumLayoutFailure(code: "thread", message: "Layout requests must run on the main thread.") }
        guard let handle, let bytes, count > 0, count <= 1_048_576 else { throw ChromiumLayoutFailure(code: "request", message: "The layout request is missing or too large.") }
        let request = try ChromiumLayoutWire.decoder.decode(ChromiumLayoutRequest.self, from: Data(bytes: bytes, count: count))
        FlarePerfCounters.operations[request.operation.rawValue, default: 0] += 1
        let connection = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue()
        var reply = try connection.owner.execute(request)
        if request.sidebar == true, let model = reply.layout {
            reply.sidebar = ChromiumSidebarLayout(model:model)
            let settings = connection.owner.settings
            reply.sidebar?.apply(settings)
            reply.sidebar?.effectiveTheme = settings.monochromeInterface ? nil
                : model.currentWorkspace.theme ?? settings.inheritedWorkspaceTheme(for: model.currentWorkspace)
            reply.sidebar?.canUndoTidy = connection.owner.tidyUndo[model.currentWorkspace.id] != nil
            let split = connection.owner.splitFacts(model)
            reply.sidebar?.hasSplit = split.hasSplit; reply.sidebar?.splitExpanded = split.expanded
            reply.sidebar?.splitTabs = connection.owner.splitMembers(model)
            reply.sidebar?.splitGroups = connection.owner.splitGroups(model)
            reply.sidebar?.shortcutHints = MainActor.assumeIsolated {
                ChromiumShortcutHints.hints(defaults: ChromiumShortcuts.registry.defaults, overrides: settings.shortcutOverrides)
            }
            reply.sidebar?.canUndoTitles = connection.owner.titleUndo[model.currentWorkspace.id] != nil
            if let profiles = try? connection.owner.profileState.get() {
                reply.sidebar?.profiles = ChromiumProfiles(profiles).profiles
                if var spaces = reply.sidebar?.spaces {
                    for index in spaces.indices { spaces[index].profile = profiles.profile(for: spaces[index].id)?.id }
                    reply.sidebar?.spaces = spaces
                }
            }
            reply.sidebar?.windowProfile = connection.owner.windowProfiles[request.window]
            // Compact only the model's display projection. The native split
            // coordinator still needs the canonical tree for generation-safe
            // prepare/apply/commit and restoration.
            reply.layout = nil
        }
        result = reply
    } catch let error as ChromiumLayoutFailure {
        result = ChromiumLayoutReply(ok: false, error: error)
    } catch let error as ModelError {
        result = ChromiumLayoutReply(ok: false, error: ChromiumLayoutFailure(code: "model", message: error.description))
    } catch is DecodingError {
        result = ChromiumLayoutReply(ok: false, error: ChromiumLayoutFailure(code: "request", message: "The layout request has an invalid operation or field."))
    } catch {
        result = ChromiumLayoutReply(ok: false, error: ChromiumLayoutFailure(code: "operation", message: error.localizedDescription))
    }
    // The reply is read by NSJSONSerialization, so its keys are not sorted (sorting was a measurable share of each reply).
    guard let data = try? ChromiumLayoutWire.encoder.encode(result) else { return nil }
    return data.withUnsafeBytes { raw -> UnsafeMutablePointer<CChar>? in
        guard let text = malloc(raw.count + 1)?.assumingMemoryBound(to: CChar.self) else { return nil }
        if let base = raw.baseAddress { memcpy(text, base, raw.count) }
        text[raw.count] = 0
        return text
    }
}

/// The layout bridge's coder pair, made once (main thread only, like every request).
enum ChromiumLayoutWire {
    nonisolated(unsafe) static let encoder = JSONEncoder()
    nonisolated(unsafe) static let decoder = JSONDecoder()
}

/// What the sidebar's Export Space and Import Space reach (the sidebar has only the shown Space's record; another Space's
/// is read from the owner, and an import is committed there). Main thread only.
@MainActor
enum ChromiumSpaceShareHost {
    private static var owners: [ChromiumLayoutOwner] { chromiumLayoutOwners.values.compactMap(\.value) }
    static func workspace(_ id: UUID) -> Workspace? { owners.lazy.compactMap { $0.document.layout.workspace(id) }.first }
    static func addShared(_ shared: SharedSpace) -> Result<UUID, Error> {
        guard let owner = owners.first else { return .failure(ChromiumLayoutFailure(code:"owner",message:"The Space library is not available.")) }
        do { return .success(try owner.addSharedSpace(shared)) } catch { return .failure(error) }
    }
}

@_cdecl("FlareLayoutDestroy")
public func flareLayoutDestroy(_ handle: UnsafeMutableRawPointer?) {
    guard let handle else { return }
    Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).release()
}

@_cdecl("FlareLayoutFreeString")
public func flareLayoutFreeString(_ text: UnsafeMutablePointer<CChar>?) { free(text) }

// Native panels borrow their parent window only for presentation. Their commit
// closures retain the canonical owner, never a second cached layout document.
@_cdecl("FlareLayoutShowImport")
public func flareLayoutShowImport(_ handle:UnsafeMutableRawPointer?, _ parent:UnsafeMutableRawPointer?, _ bytes:UnsafePointer<UInt8>?, _ count:Int) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let bytes, count == 36,
          let text = String(data:Data(bytes:bytes,count:count),encoding:.utf8), let windowID = UUID(uuidString:text) else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.windows[windowID] != nil else { return false }
    let window = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    MainActor.assumeIsolated {
        ChromiumBrowserTransfers.showImport(windowID:windowID,parent:window,count:{ owner.document.layout.workspaces.count },
            perform:{ owner.importPreview($0,window:windowID) },cancel:{ owner.cancelImport(window:windowID) })
    }
    return true
}

@_cdecl("FlareLayoutShowExport")
public func flareLayoutShowExport(_ handle:UnsafeMutableRawPointer?, _ parent:UnsafeMutableRawPointer?, _ bytes:UnsafePointer<UInt8>?, _ count:Int) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let bytes, count == 36,
          let text = String(data:Data(bytes:bytes,count:count),encoding:.utf8), let windowID = UUID(uuidString:text) else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.windows[windowID] != nil else { return false }
    let window = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    MainActor.assumeIsolated {
        if let problem = owner.loadProblem { ChromiumBrowserTransfers.showError(ChromiumLayoutFailure(code:"unreadable",message:problem),parent:window) }
        else { ChromiumBrowserTransfers.exportBookmarks(BookmarksHTML.render(owner.document.layout.workspaces),parent:window) }
    }
    return true
}

@_cdecl("FlareLayoutShowExportData")
public func flareLayoutShowExportData(_ handle:UnsafeMutableRawPointer?, _ parent:UnsafeMutableRawPointer?, _ bytes:UnsafePointer<UInt8>?, _ count:Int) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let bytes, count == 36,
          let text = String(data:Data(bytes:bytes,count:count),encoding:.utf8), let windowID = UUID(uuidString:text) else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.windows[windowID] != nil else { return false }
    let window = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    MainActor.assumeIsolated {
        if let problem = owner.loadProblem { ChromiumBrowserTransfers.showError(ChromiumLayoutFailure(code:"unreadable",message:problem),parent:window); return }
        // Test hook: --flare-test-export-dir=PATH exports there without a panel.
        let hook = "--flare-test-export-dir="
        let test = CommandLine.arguments.first { $0.hasPrefix(hook) }.map { URL(fileURLWithPath:String($0.dropFirst(hook.count)),isDirectory:true) }
        ChromiumBrowserTransfers.exportData(workspaces:owner.document.layout.workspaces,dataDirectory:owner.directory,parent:window,testDestination:test) { text,failed in
            owner.announce(windowID,text,failed:failed)
        }
    }
    return true
}

@_cdecl("FlareLayoutCloseTransfers")
public func flareLayoutCloseTransfers() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumBrowserTransfers.closeAll() }
}


/// Records the menu bar's commands and applies the saved shortcut changes to them. Call after the menu is installed.
@_cdecl("FlareLayoutInstallShortcuts")
public func flareLayoutInstallShortcuts(_ handle: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle, let menu = NSApp.mainMenu else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    MainActor.assumeIsolated { ChromiumShortcuts.install(menu: menu, overrides: owner.settings.shortcutOverrides) }
    return true
}

/// Asks the engine about extension commands for the browser window the shortcuts window was opened from: `operation` is
/// "list" (the reply is the engine's JSON list), or "set" (reply "1" or "0") with an extension ID, a command name and a
/// keystroke (empty clears). The reply is malloc'd and the caller frees it; NULL means the engine cannot.
public typealias FlareExtensionCommandCallback = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>?

@_cdecl("FlareLayoutShowShortcuts")
public func flareLayoutShowShortcuts(_ handle: UnsafeMutableRawPointer?, _ hook: FlareExtensionCommandCallback?) -> Bool {
    guard Thread.isMainThread, let handle else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    MainActor.assumeIsolated {
        ChromiumShortcuts.show(overrides: owner.settings.shortcutOverrides, save: { try owner.saveShortcuts($0) },
                               engine: ChromiumExtensionEngine(hook: hook))
    }
    return true
}

@_cdecl("FlareLayoutCloseShortcuts")
public func flareLayoutCloseShortcuts() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumShortcuts.closeAll() }
}

/// Runtime checks of the shortcuts window's extension rows, driven without a key press: "state" reports the rows, "record"
/// (argument: {"key","keystroke"} with Chrome's keystroke text) records that keystroke on the row as the recorder would,
/// "clear" (argument: the row key) removes it. The reply is JSON the caller frees, or NULL when no editor is open.
@_cdecl("FlareLayoutShortcutsForTest")
public func flareLayoutShortcutsForTest(_ operation: UnsafePointer<CChar>?, _ argument: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let operation else { return nil }
    let name = String(cString: operation), text = argument.map { String(cString: $0) } ?? ""
    return MainActor.assumeIsolated { () -> UnsafeMutablePointer<CChar>? in
        guard let model = ChromiumShortcuts.openModel else { return nil }
        if let found = (try? JSONSerialization.jsonObject(with: Data(text.utf8))) as? [String: String] ?? (name == "clear" ? ["key": text] : nil),
           let key = found["key"], let target = model.extensionCommands?.first(where: { $0.key == key }) {
            if name == "record", let stroke = found["keystroke"], let binding = ChromiumKeystroke.binding(from: stroke) {
                model.start(ChromiumShortcutModel.rowID(target)); model.handle(binding, for: ChromiumShortcutModel.rowID(target)); model.stop()
            } else if name == "clear" { model.clear(target) }
        }
        let rows: Any = model.extensionCommands.map { list in
            list.map { ["key": $0.key, "title": $0.title, "extension": $0.extName, "shortcut": $0.shortcut, "display": $0.shortcutDisplay ?? "",
                        "problem": model.rowProblems[ChromiumShortcutModel.rowID($0)] ?? ""] }
        } ?? NSNull()
        guard let data = try? JSONSerialization.data(withJSONObject: ["extensions": rows]) else { return nil }
        return strdup(String(decoding: data, as: UTF8.self))
    }
}

@_cdecl("FlareLayoutShowTheme")
public func flareLayoutShowTheme(_ handle:UnsafeMutableRawPointer?, _ parent:UnsafeMutableRawPointer?, _ bytes:UnsafePointer<UInt8>?, _ count:Int, _ spaceBytes:UnsafePointer<UInt8>?, _ spaceCount:Int) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let bytes, count == 36, let spaceBytes, spaceCount == 36,
          let text = String(data:Data(bytes:bytes,count:count),encoding:.utf8), let windowID = UUID(uuidString:text),
          let spaceText = String(data:Data(bytes:spaceBytes,count:spaceCount),encoding:.utf8), let workspaceID = UUID(uuidString:spaceText) else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.windows[windowID] != nil, let workspace = owner.document.layout.workspace(workspaceID) else { return false }
    let parentWindow = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    MainActor.assumeIsolated {
        weak var editor:ChromiumWorkspaceThemeWindow?
        let settings = owner.settings
        // While the panel is open its theme is drawn in this window only (sidebar, page card, strip, bottom bar and the
        // contrast that follows them), without a save; the panel clears it when it closes. A monochrome window draws no theme,
        // so it previews none either.
        weak var weakParent = parentWindow
        let preview: ((ChromiumThemePreviewChange) -> Void)? = settings.monochromeInterface ? nil : { change in
            guard let window = weakParent else { return }
            ChromiumThemePreviewRule.send(change, workspace: workspaceID, window: window)
        }
        let shown = ChromiumWorkspaceThemePanel.show(workspace:workspace,parent:parentWindow,inheritedTheme:settings.inheritedWorkspaceTheme(for:workspace),
                                                     monochromeActive:settings.monochromeInterface,save:{ theme in
            do {
                let result = try owner.execute(ChromiumLayoutRequest(operation:.setWorkspaceTheme,window:windowID,id:workspaceID,theme:theme))
                return result.ok
            } catch { editor?.draft.error = error.localizedDescription; return false }
        },preview:preview)
        editor = shown
    }
    return true
}

/// Restores one archived record through the browser window's native binding path. Returns false when the window or
/// record is no longer valid. `record` is a NUL-terminated UUID string.
public typealias FlareArchiveRestoreCallback = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Bool

@_cdecl("FlareLayoutShowArchive")
public func flareLayoutShowArchive(_ handle: UnsafeMutableRawPointer?, _ parent: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int,
                                 _ callback: FlareArchiveRestoreCallback?, _ context: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let bytes, count == 36, let callback,
          let text = String(data: Data(bytes: bytes, count: count), encoding: .utf8), let windowID = UUID(uuidString: text) else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.windows[windowID] != nil else { return false }
    let window = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    MainActor.assumeIsolated {
        ChromiumArchivePanel.show(windowID: windowID, parent: window, entries: { owner.document.layout.archive }, restore: { id in
            guard owner.document.layout.archive.contains(where: { $0.id == id }) else { return "That tab is no longer in the archive." }
            let restored = id.uuidString.lowercased().withCString { callback($0, context) }
            return restored ? nil : "That tab could not be restored."
        })
    }
    return true
}

/// Runs one Chromium step of a Downloads action (JSON of `ChromiumDownloadNative`) and returns whether Chromium could.
public typealias FlareDownloadStepCallback = @convention(c) (UnsafePointer<CChar>?, Bool, UnsafeMutableRawPointer?) -> Bool

/// Shows the Downloads window for a browser window. Open, Reveal, Remove and Clear are done here; steps that need Chromium
/// (pause, resume, cancel, restart) go to `step`. A private window's panel shows the private session's list.
/// A layout window id passed across the C boundary as its 36 UTF-8 bytes; nil for none or a malformed one.
private func layoutWindowID(_ bytes: UnsafePointer<UInt8>?, _ count: Int) -> UUID? {
    guard let bytes, count == 36, let text = String(data: Data(bytes: bytes, count: count), encoding: .utf8) else { return nil }
    return UUID(uuidString: text)
}

/// `window` is the browser window's layout id (36 bytes; none for a window without one); its own Space themes the panel.
@_cdecl("FlareLayoutShowDownloads")
public func flareLayoutShowDownloads(_ handle: UnsafeMutableRawPointer?, _ parent: UnsafeMutableRawPointer?, _ window: UnsafePointer<UInt8>?, _ count: Int,
                                   _ isPrivate: Bool, _ step: FlareDownloadStepCallback?, _ context: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let step else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    let parentWindow = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    let theme = isPrivate ? nil : layoutWindowID(window, count).flatMap { owner.theme(window: $0) }
    MainActor.assumeIsolated {
        ChromiumDownloadsPanel.show(parent: parentWindow, isPrivate: isPrivate, ledger: owner.downloads.ledger(isPrivate: isPrivate), directory: owner.directory,
                                       theme: theme) { action, record in
            do {
                let outcome = try owner.downloads.perform(action, record: record, isPrivate: isPrivate)
                for native in outcome.natives {
                    guard let data = try? JSONEncoder().encode(native), let text = String(data: data, encoding: .utf8) else { continue }
                    if !text.withCString({ step($0, isPrivate, context) }), native.action == "retry", let record {
                        _ = try? owner.downloads.perform("retryUnavailable", record: record, isPrivate: isPrivate)
                        return "The download could not be started again."
                    }
                }
                return nil
            } catch let failure as ChromiumDownloadFailure { return failure.message }
            catch { return error.localizedDescription }
        }
    }
    return true
}

@_cdecl("FlareLayoutCloseDownloadsPanels")
public func flareLayoutCloseDownloadsPanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumDownloadsPanel.closeAll() }
}

/// Runtime checks: Open and Reveal name their file but open nothing, so no application or Finder window appears.
@_cdecl("FlareLayoutDownloadFilesSimulated")
public func flareLayoutDownloadFilesSimulated(_ simulated: Bool) { chromiumDownloadFilesSimulated = simulated }

/// Shows Profile Settings: each profile's own download, search and document choices. A change is one `setSetting` request,
/// so it is checked and saved exactly as the runtime checks' requests are.
@_cdecl("FlareLayoutShowProfileSettings")
public func flareLayoutShowProfileSettings(_ handle: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    MainActor.assumeIsolated {
        ChromiumProfileSettingsPanel.show(load: {
            switch owner.profileState {
            case .success(let document): return ChromiumProfileSettingsData(profiles: document.profiles, flare: owner.settings)
            case .failure(let failure): return ChromiumProfileSettingsData(profiles: [], flare: owner.settings, problem: failure.message)
            }
        }, set: { profile, key, value in
            var fields: [String: Any] = ["operation": "setSetting", "profile": profile.uuidString, "name": key]
            if let value { fields["value"] = value }
            return owner.profileRequest(fields)
        }, editing: owner.profileEditing(delete: ChromiumProfileDeleteRequest.post))
    }
    return true
}

/// Windowless handle to the Profile Settings window's editing handlers (checks).
func chromiumLayoutProfileEditing(_ handle: UnsafeMutableRawPointer, delete: @escaping (UUID, String) -> String?) -> ChromiumProfileEditing {
    Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner.profileEditing(delete: delete)
}

/// A profile's removal needs the native shell (its data folder belongs to Chromium's
/// contexts). The shell observes this notification, deletes through its own flow without asking again (the panel has
/// already confirmed) and fills `reply`: `handled`, and `error` when the removal was refused. Nobody listening is a refusal.
enum ChromiumProfileDeleteRequest {
    static let name = Notification.Name("FlareDeleteProfile")
    static func post(_ profile: UUID, _ displayName: String) -> String? {
        let reply = NSMutableDictionary()
        NotificationCenter.default.post(name: name, object: nil, userInfo: ["profile": profile.uuidString, "name": displayName, "reply": reply])
        guard reply["handled"] as? Bool == true else { return "Deleting a profile is not available right now." }
        return reply["error"] as? String
    }
}

extension ChromiumLayoutOwner {
    /// One layout request on behalf of a panel (no window). Returns the refusal to show, or nil once it is saved.
    func profileRequest(_ fields: [String: Any]) -> String? {
        var fields = fields
        fields["window"] = UUID().uuidString
        guard let data = try? JSONSerialization.data(withJSONObject: fields), let request = try? FlareJSON.decoder().decode(ChromiumLayoutRequest.self, from: data) else {
            return "The change could not be made."
        }
        do { _ = try boostReply(request); return nil }
        catch let failure as ChromiumLayoutFailure { return failure.message }
        catch { return error.localizedDescription }
    }

    /// Profile Settings' create, rename and delete. Create and rename go through the same requests as the sidebar's; delete
    /// takes the profile's name for the native flow, which owns the data-folder cleanup.
    func profileEditing(delete: @escaping (UUID, String) -> String?) -> ChromiumProfileEditing {
        ChromiumProfileEditing(
            create: { [self] name in profileRequest(["operation": "createProfile", "name": name]) },
            rename: { [self] id, name in profileRequest(["operation": "renameProfile", "id": id.uuidString, "name": name]) },
            delete: { [self] id in
                guard let profile = (try? profileState.get())?.profiles.first(where: { $0.id == id }) else { return "That profile no longer exists." }
                return delete(id, profile.name)
            })
    }
}

/// Runtime checks: the Profile Settings window's state as JSON (free with FlareLayoutFreeString).
@_cdecl("FlareLayoutProfileSettingsState")
public func flareLayoutProfileSettingsState() -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread else { return nil }
    let state = MainActor.assumeIsolated { ChromiumProfileSettingsPanel.state() }
    guard let data = try? JSONSerialization.data(withJSONObject: state), let text = String(data: data, encoding: .utf8) else { return nil }
    return strdup(text)
}

@_cdecl("FlareProfileRemovalReport")
public func flareProfileRemovalReport(_ name: UnsafePointer<CChar>?, _ outcome: Int32, _ reason: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    let profile = name.map { String(cString: $0) } ?? "profile"
    let data: ChromiumProfileRemoval.DataOutcome
    switch outcome {
    case 0: data = .removed
    case 1: data = .noFolder
    case 2: data = .deferred
    default: data = .failed(reason.map { String(cString: $0) } ?? "unknown reason")
    }
    return strdup(ChromiumProfileRemoval.report(name: profile, data: data))
}

/// Shows Flare ▸ Settings…: the local assistant (server address and model) and the command bar's keyword searches.
@_cdecl("FlareLayoutShowSiteSearch")
public func flareLayoutShowSiteSearch(_ handle: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    MainActor.assumeIsolated {
        ChromiumSiteSearchPanel.show(
            load: { owner.settings.siteSearches }, save: { owner.saveSiteSearches($0) },
            assistant: ChromiumAssistantAccess(load: { (owner.settings.assistantEndpoint, owner.settings.assistantModel) },
                                               save: { owner.saveAssistant(endpoint: $0, model: $1) }))
    }
    return true
}

@_cdecl("FlareLayoutCloseSiteSearch")
public func flareLayoutCloseSiteSearch() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumSiteSearchPanel.closeAll() }
}

@_cdecl("FlareLayoutCloseProfileSettings")
public func flareLayoutCloseProfileSettings() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumProfileSettingsPanel.closeAll() }
}

/// Shows Site Settings for a page: `url` (NUL-terminated), the profile's UUID string (nil or empty for Default) and whether
/// the window is private. Each choice is one `setSitePermission` request, checked and saved as the runtime checks' are.
/// Native action behind Site Settings ▸ "Clear Cache for This Site": it clears the cache of the page the panel was opened for.
/// Registered by the native shell (NULL removes it); the panel shows the button only while one is registered.
nonisolated(unsafe) private var siteCacheClear: (@convention(c) () -> Bool)?

@_cdecl("FlareLayoutSetSiteCacheClear")
public func flareLayoutSetSiteCacheClear(_ clear: (@convention(c) () -> Bool)?) { siteCacheClear = clear }

@_cdecl("FlareLayoutShowSiteSettings")
public func flareLayoutShowSiteSettings(_ handle: UnsafeMutableRawPointer?, _ url: UnsafePointer<CChar>?, _ profile: UnsafePointer<CChar>?, _ isPrivate: Bool) -> Bool {
    guard Thread.isMainThread, let handle, let url else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    let address = String(cString: url)
    let profileID = profile.flatMap { UUID(uuidString: String(cString: $0)) }
    func run(_ operation: String, _ fields: [String: Any] = [:]) -> String? {
        var input = fields
        input["operation"] = operation; input["window"] = UUID().uuidString; input["url"] = address; input["isPrivate"] = isPrivate
        if let profileID { input["profile"] = profileID.uuidString }
        guard let data = try? JSONSerialization.data(withJSONObject: input), let request = try? FlareJSON.decoder().decode(ChromiumLayoutRequest.self, from: data) else {
            return "The change could not be made."
        }
        do { _ = try owner.boostReply(request); return nil }
        catch let failure as ChromiumLayoutFailure { return failure.message }
        catch { return error.localizedDescription }
    }
    MainActor.assumeIsolated {
        ChromiumSiteSettingsPanel.show(url: URL(string: address), sites: owner.sites(profile: profileID, isPrivate: isPrivate),
                                       set: { run("setSitePermission", ["name": $0, "value": $1]) }, forget: { run("forgetSite") },
                                       clearCache: siteCacheClear.map { clear in { clear() ? nil : "Open a web page to clear its cache." } },
                                       theme: isPrivate ? nil : owner.activeTheme)
    }
    return true
}

/// The native side's copy of a notification answer changed in Flare: origin, "allow" | "block" | "ask", the profile's UUID string
/// (NULL for Default) and whether the window is private. Registered once at startup; called on the main thread.
public typealias FlareSiteSyncCallback = @convention(c) (UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, Bool) -> Void

@_cdecl("FlareLayoutSetSiteSync")
public func flareLayoutSetSiteSync(_ handle: UnsafeMutableRawPointer?, _ sync: FlareSiteSyncCallback?) {
    guard Thread.isMainThread, let handle else { return }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard let sync else { owner.siteSync = nil; return }
    owner.siteSync = { origin, value, profile, isPrivate in
        origin.withCString { o in value.withCString { v in
            if let profile { profile.uuidString.lowercased().withCString { sync(o, v, $0, isPrivate) } } else { sync(o, v, nil, isPrivate) }
        } }
    }
    // Models opened before this registration are observed on first use, so apply nothing retroactively.
}

/// Opens Translate Page for the page at `url` (NUL-terminated), titled `title`, in the profile's site choices (`profile` is a
/// UUID string, NULL for Default). `evaluate` and `ready` stay valid until FlareLayoutCloseTranslation.
@_cdecl("FlareLayoutShowTranslation")
public func flareLayoutShowTranslation(_ handle: UnsafeMutableRawPointer?, _ url: UnsafePointer<CChar>?, _ title: UnsafePointer<CChar>?, _ profile: UnsafePointer<CChar>?,
                                     _ isPrivate: Bool, _ evaluate: FlareEvaluateCallback?, _ ready: FlarePageReadyCallback?, _ context: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle, let url, let evaluate, let ready else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    let address = String(cString: url)
    let profileID = profile.flatMap { UUID(uuidString: String(cString: $0)) }
    return MainActor.assumeIsolated {
        guard WebOrigin(url: URL(string: address)) != nil else { return false }
        return ChromiumTranslationPanel.show(title: title.map { String(cString: $0) } ?? "", url: URL(string: address),
                                             sites: owner.sites(profile: profileID, isPrivate: isPrivate),
                                             host: ChromiumTranslationHost(evaluate: evaluate, ready: ready, context: context))
    }
}

/// Runtime checks: the Site Settings window's state as JSON (free with FlareLayoutFreeString).
@_cdecl("FlareLayoutSiteSettingsState")
public func flareLayoutSiteSettingsState() -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread else { return nil }
    let state = MainActor.assumeIsolated { ChromiumSiteSettingsPanel.state() }
    guard let data = try? JSONSerialization.data(withJSONObject: state), let text = String(data: data, encoding: .utf8) else { return nil }
    return strdup(text)
}

@_cdecl("FlareLayoutCloseSiteSettings")
public func flareLayoutCloseSiteSettings() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumSiteSettingsPanel.closeAll() }
}

/// A page's reported icon addresses (a JSON array of strings, possibly empty). `isPrivate` pages never write to disk.
@_cdecl("FlareLayoutFaviconDeclared")
public func flareLayoutFaviconDeclared(_ browser: Int32, _ page: UnsafePointer<CChar>?, _ icons: UnsafePointer<CChar>?, _ isPrivate: Bool) {
    guard Thread.isMainThread, let page, let icons,
          let list = try? JSONDecoder().decode([String].self, from: Data(String(cString: icons).utf8)) else { return }
    let address = String(cString: page)
    MainActor.assumeIsolated { ChromiumFavicons.shared.declare(browser: Int(browser), page: address, icons: list, isPrivate: isPrivate) }
}

@_cdecl("FlareLayoutFaviconClosed")
public func flareLayoutFaviconClosed(_ browser: Int32) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumFavicons.shared.closed(browser: Int(browser)) }
}

public typealias FlareBoostsChangedCallback = @convention(c) () -> Void
public typealias FlareBoostPickStartCallback = @convention(c) () -> Bool
public typealias FlareBoostPickCancelCallback = @convention(c) () -> Void

/// Opens the shared Site Styles window. `changed` runs after every saved edit so native code can restyle open pages.
@_cdecl("FlareLayoutShowBoosts")
public func flareLayoutShowBoosts(_ handle: UnsafeMutableRawPointer?, _ changed: FlareBoostsChangedCallback?) -> Bool {
    guard Thread.isMainThread, let handle, let changed else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    func run(_ fields: [String: Any]) -> String? {
        var request = fields
        request["window"] = UUID().uuidString
        guard let data = try? JSONSerialization.data(withJSONObject: request),
              let decoded = try? FlareJSON.decoder().decode(ChromiumLayoutRequest.self, from: data) else { return "That change could not be made." }
        do { _ = try owner.boostReply(decoded); changed(); return nil }
        catch let failure as ChromiumLayoutFailure { return failure.message }
        catch { return error.localizedDescription }
    }
    MainActor.assumeIsolated {
        ChromiumBoostsPanel.show(
            entries: { (try? owner.boostState.get().boosts.map(ChromiumBoostInfo.init)) ?? [] },
            problem: { if case .failure(let failure) = owner.boostState { return failure.message } else { return nil } },
            toggle: { id, on in run(["operation": "setBoostEnabled", "id": id.uuidString, "select": on]) },
            toggleScript: { id, on in run(["operation": "setBoostScript", "id": id.uuidString, "select": on]) },
            delete: { id in run(["operation": "deleteBoost", "id": id.uuidString]) },
            importFile: { url in run(["operation": "importBoost", "path": url.path]) },
            save: { id, name, site, css, js in
                var fields: [String: Any] = ["operation": "saveBoost", "name": name, "url": site, "css": css, "js": js]
                if let id { fields["id"] = id.uuidString }
                return run(fields)
            })
    }
    return true
}

/// Opens a visual Site Style draft for the captured page origin. No draft follows later navigation.
@_cdecl("FlareLayoutShowBoostEditor")
public func flareLayoutShowBoostEditor(_ handle: UnsafeMutableRawPointer?, _ urlBytes: UnsafePointer<UInt8>?,
                                    _ urlCount: Int, _ changed: FlareBoostsChangedCallback?,
                                    _ pickStart: FlareBoostPickStartCallback?, _ pickCancel: FlareBoostPickCancelCallback?) -> Bool {
    guard Thread.isMainThread, let handle, let changed, let urlBytes, urlCount > 0, urlCount <= 8192,
          let text = String(bytes: UnsafeBufferPointer(start: urlBytes, count: urlCount), encoding: .utf8),
          case .success(let site) = WebOrigin.parse(text) else { return false }
    guard flareLayoutShowBoosts(handle, changed) else { return false }
    return MainActor.assumeIsolated {
        ChromiumBoostsPanel.pickStart = pickStart.map { start in { start() } }
        ChromiumBoostsPanel.pickCancel = pickCancel.map { cancel in { cancel() } }
        ChromiumBoostsPanel.pickSite = site.description
        return ChromiumBoostsPanel.editSite(site)
    }
}

/// The answer of a pick: a validated selector, a failure message, or neither when the pick was cancelled.
@_cdecl("FlareLayoutBoostPicked")
public func flareLayoutBoostPicked(_ selector: UnsafePointer<CChar>?, _ problem: UnsafePointer<CChar>?) {
    guard Thread.isMainThread else { return }
    let chosen = selector.map { String(cString: $0) }, message = problem.map { String(cString: $0) }
    MainActor.assumeIsolated { ChromiumBoostsPanel.picked(selector: chosen, problem: message) }
}

/// Runtime checks: the editor's Pick button (`action` "toggle"), and its state as JSON (caller frees with FlareLayoutFreeString).
@_cdecl("FlareLayoutBoostEditorForTest")
public func flareLayoutBoostEditorForTest(_ action: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let action else { return nil }
    return MainActor.assumeIsolated {
        if String(cString: action) == "toggle" { ChromiumBoostsPanel.togglePick() }
        return strdup(ChromiumBoostsPanel.editorState())
    }
}

/// Tells the Media Library and Downloads which data root they use, and makes panels follow the active Space's theme.
@_cdecl("FlareLayoutSetMediaDirectory")
public func flareLayoutSetMediaDirectory(_ handle: UnsafeMutableRawPointer?) {
    guard Thread.isMainThread, let handle else { return }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    MainActor.assumeIsolated {
        ChromiumMediaLibrary.directory = owner.directory
        // Panels follow the active Space's theme and accent (PanelKit.swift), not the system accent.
        PanelSpaceTheme.provider = { [weak owner] in owner?.activeTheme }
    }
}

public typealias FlareAssistantCaptureCallback = @convention(c) (UInt64) -> Void

/// Opens Ask on Page. Returns false when the Powerup is off. `capture` asks native code for the front page's text;
/// it answers with `FlareLayoutAssistantDeliver` and the same token.
@_cdecl("FlareLayoutShowAssistant")
public func flareLayoutShowAssistant(_ handle: UnsafeMutableRawPointer?, _ capture: FlareAssistantCaptureCallback?) -> Bool {
    guard Thread.isMainThread, let handle, let capture else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.settings.askPageEnabled else { return false }
    MainActor.assumeIsolated { ChromiumAskPanel.show(settings: { [weak owner] in owner?.settings ?? AppSettings() }, capture: { capture($0) }) }
    return true
}

@_cdecl("FlareLayoutAssistantDeliver")
public func flareLayoutAssistantDeliver(_ token: UInt64, _ title: UnsafePointer<CChar>?, _ url: UnsafePointer<CChar>?, _ text: UnsafePointer<CChar>?) {
    guard Thread.isMainThread else { return }
    let read = { (value: UnsafePointer<CChar>?) in value.map { String(cString: $0) } ?? "" }
    MainActor.assumeIsolated { ChromiumAskPanel.deliver(token: token, title: read(title), url: read(url), text: read(text)) }
}

/// Summarizes a link from its context menu. Returns false, logging why, when the Powerup is off or the link is not a
/// public web page.
@_cdecl("FlareLayoutSummarizeLink")
public func flareLayoutSummarizeLink(_ handle: UnsafeMutableRawPointer?, _ url: UnsafePointer<CChar>?, _ parent: UnsafeMutableRawPointer?, _ automatic: Bool) -> Bool {
    guard Thread.isMainThread, let handle, let url else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    let window = parent.map { Unmanaged<NSWindow>.fromOpaque($0).takeUnretainedValue() }
    let problem = MainActor.assumeIsolated {
        ChromiumLinkSummaryPanel.show(String(cString: url), trigger: automatic ? .automatic : .shiftHover, over: window,
                                      settings: { [weak owner] in owner?.settings ?? AppSettings() })
    }
    if let problem {
        fputs("Flare: link summary refused: \(problem)\n", stderr)
        // A refusal of something the person asked for is shown in the window; an automatic preview stays quiet.
        if !automatic, let window { NotificationCenter.default.post(name: Notification.Name("FlareLinkSummaryRefused"), object: window, userInfo: ["text": problem]) }
    }
    return problem == nil
}

/// The find bar's text becomes the question being typed in the open Ask on Page window; nothing is asked.
@_cdecl("FlareLayoutAssistantDraft")
public func flareLayoutAssistantDraft(_ question: UnsafePointer<CChar>?) {
    guard Thread.isMainThread, let question else { return }
    let text = String(cString: question)
    MainActor.assumeIsolated { ChromiumAskPanel.setDraft(text) }
}

@_cdecl("FlareLayoutAssistantAskForTest")
public func flareLayoutAssistantAskForTest(_ question: UnsafePointer<CChar>?) {
    guard Thread.isMainThread, let question else { return }
    let text = String(cString: question)
    MainActor.assumeIsolated { ChromiumAskPanel.askForTest(text) }
}

@_cdecl("FlareLayoutCloseAssistantPanels")
public func flareLayoutCloseAssistantPanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumAskPanel.close(); ChromiumLinkSummaryPanel.close() }
}

@_cdecl("FlareLayoutCloseBoostPanels")
public func flareLayoutCloseBoostPanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumBoostsPanel.close() }
}

@_cdecl("FlareLayoutCloseArchivePanels")
public func flareLayoutCloseArchivePanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumArchivePanel.closeAll() }
}

@_cdecl("FlareLayoutCloseThemePanels")
public func flareLayoutCloseThemePanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumWorkspaceThemePanel.closeAll() }
}

// Panel entry points. The C callback has the same shape as FlareSidebarAction.
public typealias FlareLibraryActionCallback = @convention(c) (UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void
public typealias FlareSettingsOpenCallback = @convention(c) (UnsafePointer<CChar>?) -> Void

/// Opens the Library over `parent` (a borrowed NSWindow) for the layout window `window` (36 UUID bytes), on `section` (a
/// `LibrarySection` raw value; NULL or unknown is Spaces). Its actions arrive as sidebar action JSON through `action`, with
/// `context` (the window's `FlareSidebarActions` box). False when the window is not registered.
@_cdecl("FlareLayoutShowLibrary")
public func flareLayoutShowLibrary(_ handle: UnsafeMutableRawPointer?, _ parent: UnsafeMutableRawPointer?, _ window: UnsafePointer<UInt8>?,
                                 _ count: Int, _ section: UnsafePointer<CChar>?, _ action: FlareLibraryActionCallback?,
                                 _ context: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let handle, let parent, let window, count == 36, let action,
          let text = String(data: Data(bytes: window, count: count), encoding: .utf8), let windowID = UUID(uuidString: text) else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    guard owner.windows[windowID] != nil else { return false }
    let chosen = ChromiumLibraryProjection.section(section.map { String(cString: $0) })
    let parentWindow = Unmanaged<NSWindow>.fromOpaque(parent).takeUnretainedValue()
    MainActor.assumeIsolated {
        ChromiumLibraryPanel.show(section: chosen, parent: parentWindow, load: { owner.libraryData(window: windowID) }, act: { data in
            guard let request = ChromiumLibraryProjection.actionText(data) else { return }
            request.withCString { action($0, context) }
        })
    }
    return true
}

/// The Library's projection for one window, without opening anything (the Library's `load` and windowless checks).
func chromiumLayoutLibraryData(_ handle: UnsafeMutableRawPointer, window: UUID) -> ChromiumLibraryData? {
    Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner.libraryData(window: window)
}

@_cdecl("FlareLayoutCloseLibraryPanels")
public func flareLayoutCloseLibraryPanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumLibraryPanel.closeAll() }
}

/// Opens the Settings window on `pane` (a `ChromiumSettingsPane` raw value; NULL keeps the last). It reads and saves Flare's
/// settings only through the layout owner; `open` names a panel or action for the native shell (may be NULL).
@_cdecl("FlareLayoutShowSettings")
public func flareLayoutShowSettings(_ handle: UnsafeMutableRawPointer?, _ pane: UnsafePointer<CChar>?, _ open: FlareSettingsOpenCallback?) -> Bool {
    guard Thread.isMainThread, let handle else { return false }
    let owner = Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner
    let name = pane.map { String(cString: $0) }
    MainActor.assumeIsolated {
        ChromiumSettingsWindow.show(pane: name, load: { owner.settings }, save: { owner.saveAllSettings($0) }, open: { panel in
            guard let open, let target = ChromiumSettingsRules.openTarget(panel) else { return }
            target.withCString { open($0) }
        })
    }
    return true
}

/// The Settings window's load and save, without opening it (windowless checks).
func chromiumLayoutSettings(_ handle: UnsafeMutableRawPointer) -> AppSettings {
    Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner.settings
}
func chromiumLayoutSaveSettings(_ handle: UnsafeMutableRawPointer, _ next: AppSettings) -> String? {
    Unmanaged<ChromiumLayoutConnection>.fromOpaque(handle).takeUnretainedValue().owner.saveAllSettings(next)
}

@_cdecl("FlareLayoutCloseSettings")
public func flareLayoutCloseSettings() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumSettingsWindow.closeAll() }
}

/// The Dock icons Flare's settings offer: the bundled Flare artwork (`Resources/*.icns`); the bundle is never modified.
/// Sunrise, the default, is the bundle's own `Flare.icns`; the setting values stay `sunrise`, `ocean` and `monochrome`.
enum ChromiumAppIcon {
    /// Whether this run replaced the Dock icon, so going back to the default has to reset it.
    nonisolated(unsafe) static var customizedThisRun = false
    static func resourceName(_ style: FlareIconStyle) -> String {
        switch style {
        case .sunrise: return "Flare"
        case .ocean: return "FlareOcean"
        case .monochrome: return "FlareMonochrome"
        }
    }

    /// `resources` is the directory holding the `.icns` files: the app bundle's Resources by default.
    static func image(_ style: FlareIconStyle, resources: URL? = Bundle.main.resourceURL) -> NSImage? {
        guard let resources else { return nil }
        return NSImage(contentsOf: resources.appendingPathComponent(resourceName(style)).appendingPathExtension("icns"))
    }
}

/// Main thread. Applies the Dock icon for a style name returned by the `appIcon` or `setAppIcon` operation.
@_cdecl("FlareLayoutApplyAppIcon")
public func flareLayoutApplyAppIcon(_ style: UnsafePointer<CChar>?) -> Bool {
    guard Thread.isMainThread, NSApp != nil, let style, let value = FlareIconStyle(rawValue: String(cString: style)) else { return false }
    // The default icon is the bundle's own, which the Dock already shows: loading it and redrawing the Dock tile took
    // ~23 ms on the main thread at every launch, just before the first page frame.
    if value == .sunrise {
        if ChromiumAppIcon.customizedThisRun { MainActor.assumeIsolated { NSApp.applicationIconImage = nil } }
        ChromiumAppIcon.customizedThisRun = false
        return true
    }
    guard let image = ChromiumAppIcon.image(value) else { return false }
    MainActor.assumeIsolated { NSApp.applicationIconImage = image }
    ChromiumAppIcon.customizedThisRun = true
    return true
}

/// Which profile a new Space gets (the Create a Space panel): a named profile; else Default when `defaultProfile` is true;
/// else the window's own profile (nil is Default throughout).
enum ChromiumSpaceProfileRule {
    static func resolve(requested: UUID?, defaultProfile: Bool, window: UUID?) -> UUID? {
        if let requested { return requested }
        return defaultProfile ? nil : window
    }
}

/// The "+" menu's shortcut hints: the effective binding (menu default plus the user's change) of each registry command.
enum ChromiumShortcutHints {
    static let commands: [(key: String, id: String)] = [
        ("newTab", "IDC_NEW_TAB"), ("newSplit", "newSplit:"),
        ("newBoost", "newBoost:"), ("newFolder", "newFolder:"), ("newSpace", "newSpace:"),
    ]
    static func hints(defaults: [String: KeyBinding], overrides: [String: KeyBinding]) -> [String: String] {
        let effective = ShortcutOverrides.effective(defaults: defaults, overrides: overrides)
        var hints: [String: String] = [:]
        for command in commands {
            guard let binding = effective[command.id], !binding.isNone else { continue }
            hints[command.key] = binding.display
        }
        return hints
    }
}

/// The Library's view of the layout: every Space in sidebar order, the opening window's Space, profiles and each Space's
/// effective theme (none while the interface is Monochrome, as the sidebar draws it).
enum ChromiumLibraryProjection {
    static func data(layout: BrowserModel, current: UUID, profiles: ProfileDocument?, settings: AppSettings,
                     downloads: [DownloadRecord]? = nil, archived: [ArchivedTab]? = nil,
                     downloadRows: [ChromiumDownloadRow]? = nil, boosts: [ChromiumBoostInfo]? = nil) -> ChromiumLibraryData {
        let ids = Set(layout.workspaces.map(\.id))
        var themes: [UUID: WorkspaceTheme] = [:]
        if !settings.monochromeInterface {
            for space in layout.workspaces { themes[space.id] = space.theme ?? settings.inheritedWorkspaceTheme(for: space) }
        }
        return ChromiumLibraryData(spaces: layout.workspaces, current: current,
                                   profiles: profiles.map { ChromiumProfiles($0).profiles } ?? [],
                                   spaceProfiles: profiles?.assignments.filter { ids.contains($0.key) } ?? [:],
                                   themes: themes, downloads: downloads, archived: archived,
                                   downloadRows: downloadRows, boosts: boosts, tidyEnabled: settings.tidyTabsEnabled)
    }
    /// Library operations that act on a list row, as `LibraryActions.data` names them (the native shell answers them):
    /// `restoreArchived` (record: the archive entry), the download rows (record: the download's UUID; `clearDownloads` has no
    /// record) and the Site Style rows (record: the Site Style's UUID; `setBoostEnabled` also carries `enabled`).
    static let rowOperations: Set<String> = ["restoreArchived", "openDownload", "revealDownload", "pauseDownload", "resumeDownload",
                                             "retryDownload", "cancelDownload", "removeDownload", "clearDownloads", "setBoostEnabled", "editBoost"]
    /// The Downloads action (`ChromiumDownloads.perform`) each download row operation runs; the native shell applies the same table.
    static let downloadActions: [String: String] = [
        "openDownload": "open", "revealDownload": "reveal", "pauseDownload": "pause", "resumeDownload": "resume",
        "retryDownload": "retry", "cancelDownload": "cancel", "removeDownload": "remove", "clearDownloads": "clear",
    ]
    /// The section a `showLibrary` request names; absent or unknown opens Spaces.
    static func section(_ name: String?) -> LibrarySection { name.flatMap(LibrarySection.init(rawValue:)) ?? .spaces }
    /// A Library action as the C string the sidebar callback takes: a JSON object of at most 1 MiB, without NUL bytes.
    static func actionText(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= 1_048_576, let text = String(data: data, encoding: .utf8), !text.contains("\0"),
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else { return nil }
        return text
    }
}

/// What the Settings window may save. The value is sanitized as the settings store reads it; a value the sanitizer would
/// drop or a refused assistant address is reported instead of being silently changed. Unchanged fields are not re-checked.
enum ChromiumSettingsRules {
    /// The panels and actions the Settings window may ask the native shell for.
    static let openNames: Set<String> = ["profiles", "shortcuts", "siteSearch", "import", "downloads", "defaultBrowser"]
    /// What the native shell is told for an `open` name: the panel name itself, or for a Chrome page name (`chromePasswords`, ...)
    /// that page's chrome:// address, which the shell opens in a Flare tab. nil for anything else.
    static func openTarget(_ name: String) -> String? {
        openNames.contains(name) ? name : ChromiumEnginePage.page(named: name)?.url
    }

    static func accept(_ proposed: AppSettings, current: AppSettings) throws -> AppSettings {
        func refuse(_ message: String) -> ChromiumLayoutFailure { ChromiumLayoutFailure(code: "settings", message: message) }
        let clean = proposed.sanitized()
        if proposed.assistantEndpoint != current.assistantEndpoint, case .failure(let reason) = ChromiumAssistantRules.endpoint(proposed.assistantEndpoint) {
            throw refuse(reason.description)
        }
        if proposed.assistantModel != current.assistantModel, case .failure(let reason) = ChromiumAssistantRules.model(proposed.assistantModel) {
            throw refuse(reason.description)
        }
        if proposed.homepage != current.homepage, proposed.homepage != nil, clean.homepage == nil {
            throw refuse("The start page must be an http or https address.")
        }
        if proposed.siteSearches != current.siteSearches, clean.siteSearches != proposed.siteSearches {
            throw refuse("That list of site searches is not valid.")
        }
        if proposed.shortcutOverrides.count > 256 { throw refuse("Too many shortcut changes.") }
        if proposed.shortcutOverrides != current.shortcutOverrides, clean.shortcutOverrides != proposed.shortcutOverrides {
            throw refuse("A shortcut must use one key with ⌘, ⌃ or ⌥.")
        }
        if proposed.downloadFolder != current.downloadFolder, proposed.downloadFolder != nil, clean.downloadFolder == nil {
            throw refuse("Choose an absolute folder path for downloads.")
        }
        return clean
    }
}
