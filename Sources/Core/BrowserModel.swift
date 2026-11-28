import Foundation

// The persisted browser layout: workspaces (each with favorites, a pinned tree and ordinary tabs), the archive
// of tabs that were closed or went inactive, and selection. Pure value types with no WebKit dependency. The engine
// owns live pages; this owns what is saved and where each page lives.
//
// Every tab has exactly one home, and the same UUID follows it when it moves:
//   favorite  – a tile at the top of one workspace's sidebar; remembers a URL to return to
//   pinned    – saved in one workspace's pinned tree (top level or inside a folder); remembers a URL to return to
//   regular   – ordinary tab in one workspace
//   archived  – not open; kept with its source workspace so it can be restored

enum WorkspaceColor: String, Codable, CaseIterable, Equatable {
    case blue, purple, pink, red, orange, yellow, green, teal, gray

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = WorkspaceColor(rawValue: raw) ?? .blue
    }
}

struct TabRecord: Codable, Equatable, Identifiable {
    var id: UUID
    /// nil for a blank tab. Only sanitized http(s) URLs are ever stored.
    var url: String?
    var title: String
    /// User-chosen name for an open tab (Rename in its menu); wins over the live page title. Survives title updates.
    var customTitle: String? = nil
    /// The last moment this tab was the one in use. Auto-archive measures inactivity from here.
    var lastActiveAt: Date = Date()
}

extension TabRecord {
    /// A pinned form of an ordinary tab, or nil when it has no page to keep.
    func savedPage(liveURL: String?) -> SavedPage? {
        guard let url = SessionSanitizer.persistableURL(URL(string: liveURL ?? self.url ?? "")) else { return nil }
        return SavedPage(id: id, url: url, title: title, customTitle: customTitle)
    }
}

/// A pinned tab or favorite: a page Flare returns to.
struct SavedPage: Codable, Equatable, Identifiable {
    var id: UUID
    /// The address this entry resets to. Navigating inside the live tab does not change it.
    var url: String
    /// Last known page title.
    var title: String
    /// User-chosen name; wins over the page title when set.
    var customTitle: String?
    /// User-chosen icon (one emoji); shown instead of the site's icon.
    var customIcon: String? = nil

    var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        if !title.isEmpty { return title }
        return URL(string: url)?.host ?? url
    }
}

struct Workspace: Codable, Equatable, Identifiable {
    static let defaultName = "Home"

    var id: UUID
    var name: String
    /// A single emoji (any one grapheme); nil shows the name's first letter.
    var icon: String?
    var color: WorkspaceColor
    var theme: WorkspaceTheme? = nil
    /// The tab shown when this workspace is current: one of its own tabs, pinned pages or favorites.
    var selectedID: UUID?
    /// Pinned pages and folders. The only record of pinned hierarchy and order.
    var pinTree: [PinNode]
    var tabs: [TabRecord]
    /// This workspace's favorite tiles, in display order. Owned here and nowhere else: a favorite's UUID appears in exactly
    /// one workspace, so selection, moves and deletion all follow the workspace that holds it.
    var favorites: [SavedPage] = []
    /// An optional symbol shown instead of the letter. Independent of `icon`, which stays as the user saved it.
    var glyph: WorkspaceGlyph? = nil
    var topics: [TabTopic] = []

    private enum CodingKeys: String, CodingKey { case id, name, icon, color, theme, selectedID, pinTree = "pinned", tabs, favorites, glyph, topics }

    /// Neutral chrome uses a letter while retaining the user’s original icon in saved data.
    var plainBadge: String {
        if let icon, icon.count == 1, icon.allSatisfy({ $0.isLetter || $0.isNumber }) { return icon.uppercased() }
        return name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "W"
    }

    var badge: String { icon ?? String(name.first.map { Character($0.uppercased()) } ?? "?") }
    /// Every pinned page in display order, folders flattened.
    var pinnedPages: [SavedPage] { pinTree.pages }
    /// Pinned pages and ordinary tabs: what ⌘N, tab cycling and splits operate on. Favorites are not part of the cycle.
    var entryIDs: [UUID] { pinnedPages.map(\.id) + tabs.map(\.id) }
    /// Everything this workspace can have selected.
    var selectableIDs: [UUID] { favorites.map(\.id) + entryIDs }
}

extension Workspace {
    /// An empty `favorites` list is not written, so a workspace with none encodes as it did before favorites were
    /// per-workspace (the portable `.flarespace` format never carries favorites; `WorkspaceTransfer` also clears them on a legacy read).
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encodeIfPresent(icon, forKey: .icon)
        try c.encode(color, forKey: .color)
        try c.encodeIfPresent(theme, forKey: .theme)
        try c.encodeIfPresent(selectedID, forKey: .selectedID)
        try c.encode(pinTree, forKey: .pinTree)
        try c.encode(tabs, forKey: .tabs)
        if !favorites.isEmpty { try c.encode(favorites, forKey: .favorites) }
        try c.encodeIfPresent(glyph, forKey: .glyph)
        if !topics.isEmpty { try c.encode(topics, forKey: .topics) }
    }

    /// `favorites` is absent from sessions written before version 4 (they kept one global list); it reads as empty so
    /// those files can still be decoded and migrated.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.init(id: try c.decode(UUID.self, forKey: .id), name: try c.decode(String.self, forKey: .name),
                  icon: try c.decodeIfPresent(String.self, forKey: .icon), color: try c.decode(WorkspaceColor.self, forKey: .color),
                  theme: try c.decodeIfPresent(WorkspaceTheme.self, forKey: .theme),
                  selectedID: try c.decodeIfPresent(UUID.self, forKey: .selectedID),
                  pinTree: try c.decode([PinNode].self, forKey: .pinTree), tabs: try c.decode([LegacyTolerantTab].self, forKey: .tabs).compactMap(\.tab),
                  favorites: try c.decodeIfPresent([SavedPage].self, forKey: .favorites) ?? [],
                  glyph: WorkspaceGlyph(stored: try? c.decodeIfPresent(String.self, forKey: .glyph)),
                  topics: try c.decodeIfPresent([TabTopic].self, forKey: .topics) ?? [])
    }
}

/// A saved tab that may have been written by an older version. A tab that showed a page Flare once drew itself (it carries an
/// `internalPage` key) has nothing to load now and is dropped on read; every other tab decodes as before.
private struct LegacyTolerantTab: Decodable {
    let tab: TabRecord?
    private struct Keys: CodingKey {
        var stringValue: String; var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
    init(from decoder: Decoder) throws {
        let keys = try decoder.container(keyedBy: Keys.self)
        tab = keys.contains(Keys(stringValue: "internalPage")!) ? nil : try TabRecord(from: decoder)
    }
}

enum ModelError: Error, Equatable, CustomStringConvertible {
    case unknownWorkspace, unknownTab, unknownFolder, unknownArchive, invalidName, lastWorkspace, wrongLocation, cycle
    case unusableURL, limitReached(String), invalidIcon

    var description: String {
        switch self {
        case .unknownWorkspace: return "That workspace no longer exists."
        case .unknownTab: return "That tab no longer exists."
        case .unknownFolder: return "That folder no longer exists."
        case .unknownArchive: return "That archived tab no longer exists."
        case .invalidName: return "Enter a name."
        case .lastWorkspace: return "Flare always keeps at least one workspace."
        case .wrongLocation: return "That item can't be moved there."
        case .cycle: return "A folder can't be moved into itself."
        case .unusableURL: return "Only pages with an http(s) address can be pinned or favorited."
        case .limitReached(let what): return "Limit reached: \(what)."
        case .invalidIcon: return "Choose a single emoji for the icon."
        }
    }
}

enum DeletionDisposition: Equatable {
    /// Pinned tabs, folders and tabs with a page move; blank tabs are discarded.
    case moveTabs(to: UUID)
    /// Pages are archived (restorable); blank tabs are discarded.
    case closeTabs
}

enum TabLocation: Equatable {
    case favorite
    case pinned(workspace: UUID)
    case regular(workspace: UUID)
    case archived
}

struct BrowserModel: Codable, Equatable {
    static let currentVersion = 4
    static let maxWorkspaces = 16
    static let maxTabsPerWorkspace = 200
    static let maxPinnedPerWorkspace = 50
    static let maxFoldersPerWorkspace = 50
    static let maxFolderDepth = 6
    /// Per workspace.
    static let maxFavorites = 24
    /// The archive is a rolling record: past this many, the oldest entries are dropped (and the user is told).
    static let maxArchived = 10_000

    var version = BrowserModel.currentVersion
    var selectedWorkspaceID: UUID
    var workspaces: [Workspace]
    /// Oldest first.
    var archive: [ArchivedTab] = []

    init(selectedWorkspaceID: UUID, workspaces: [Workspace], archive: [ArchivedTab] = []) {
        self.selectedWorkspaceID = selectedWorkspaceID
        self.workspaces = workspaces
        self.archive = archive
    }

    static func fresh() -> BrowserModel {
        let home = Workspace(id: UUID(), name: Workspace.defaultName, icon: nil, color: .blue, selectedID: nil, pinTree: [], tabs: [])
        return BrowserModel(selectedWorkspaceID: home.id, workspaces: [home])
    }

    // MARK: Lookup

    func index(of workspace: UUID) -> Int? { workspaces.firstIndex { $0.id == workspace } }
    func workspace(_ id: UUID) -> Workspace? { index(of: id).map { workspaces[$0] } }
    var currentIndex: Int { index(of: selectedWorkspaceID) ?? 0 }
    var currentWorkspace: Workspace { workspaces[currentIndex] }
    var selectedID: UUID? { currentWorkspace.selectedID }

    /// Every workspace's favorites in workspace order. For lookup and identity only; what the sidebar shows is
    /// `currentFavorites`.
    var favorites: [SavedPage] { workspaces.flatMap(\.favorites) }
    var currentFavorites: [SavedPage] { currentWorkspace.favorites }

    /// The workspace whose favorites hold `id`.
    func favoriteOwner(of id: UUID) -> UUID? { workspaces.first { $0.favorites.contains { $0.id == id } }?.id }

    /// Position of a favorite: workspace index and index within that workspace's favorites.
    func favoriteIndex(of id: UUID) -> (workspace: Int, favorite: Int)? {
        for (w, ws) in workspaces.enumerated() { if let f = ws.favorites.firstIndex(where: { $0.id == id }) { return (w, f) } }
        return nil
    }

    func location(of id: UUID) -> TabLocation? {
        for ws in workspaces {
            if ws.favorites.contains(where: { $0.id == id }) { return .favorite }
            if case .page(_)? = ws.pinTree.node(id) { return .pinned(workspace: ws.id) }
            if ws.tabs.contains(where: { $0.id == id }) { return .regular(workspace: ws.id) }
        }
        if archive.contains(where: { $0.id == id }) { return .archived }
        return nil
    }

    /// The workspace whose pinned tree holds this folder or page.
    func pinnedWorkspace(of id: UUID) -> Workspace? { workspaces.first { $0.pinTree.containsNode(id) } }

    func folder(_ id: UUID) -> PinFolder? {
        for ws in workspaces { if case .folder(let f)? = ws.pinTree.node(id) { return f } }
        return nil
    }

    func savedPage(_ id: UUID) -> SavedPage? {
        for ws in workspaces {
            if let f = ws.favorites.first(where: { $0.id == id }) { return f }
            if case .page(let p)? = ws.pinTree.node(id) { return p }
        }
        return nil
    }

    /// Tab-cycling and ⌘N order for the current workspace: pinned (folders flattened, collapsed or not), then ordinary tabs.
    var visibleOrder: [UUID] { currentWorkspace.entryIDs }

    var allTabIDs: [UUID] { workspaces.flatMap(\.selectableIDs) + archive.map(\.id) }

    // MARK: Workspaces

    @discardableResult
    mutating func addWorkspace(name: String, icon: String?, color: WorkspaceColor) throws -> UUID {
        guard workspaces.count < Self.maxWorkspaces else { throw ModelError.limitReached("\(Self.maxWorkspaces) workspaces") }
        guard let cleaned = SessionSanitizer.cleanName(name) else { throw ModelError.invalidName }
        let ws = Workspace(id: UUID(), name: cleaned, icon: SessionSanitizer.cleanIcon(icon), color: color,
                           selectedID: nil, pinTree: [], tabs: [])
        workspaces.append(ws)
        return ws.id
    }

    mutating func updateWorkspace(_ id: UUID, name: String, icon: String?, color: WorkspaceColor) throws {
        guard let i = index(of: id) else { throw ModelError.unknownWorkspace }
        guard let cleaned = SessionSanitizer.cleanName(name) else { throw ModelError.invalidName }
        workspaces[i].name = cleaned
        workspaces[i].icon = SessionSanitizer.cleanIcon(icon)
        if workspaces[i].color != color { workspaces[i].theme = nil }
        workspaces[i].color = color
    }

    /// Makes `id` current. The tab being left and the tab being returned to both count as active at `now`.
    mutating func selectWorkspace(_ id: UUID, now: Date = Date()) throws {
        guard index(of: id) != nil else { throw ModelError.unknownWorkspace }
        touch(selectedID, now)
        selectedWorkspaceID = id
        touch(selectedID, now)
    }

    /// Moves a workspace to sit before `anchor` (last when nil). The current workspace stays current.
    mutating func moveWorkspace(_ id: UUID, before anchor: UUID?) throws {
        guard let from = index(of: id) else { throw ModelError.unknownWorkspace }
        if let anchor { guard index(of: anchor) != nil else { throw ModelError.unknownWorkspace } }
        guard anchor != id else { return }
        let moving = workspaces.remove(at: from)
        let to = anchor.flatMap(index(of:)) ?? workspaces.count
        workspaces.insert(moving, at: to)
    }

    /// Moves a workspace one step (-1 earlier, +1 later). False at either end.
    @discardableResult
    mutating func nudgeWorkspace(_ id: UUID, by delta: Int) throws -> Bool {
        guard let i = index(of: id) else { throw ModelError.unknownWorkspace }
        let j = i + delta
        guard workspaces.indices.contains(j) else { return false }
        try moveWorkspace(id, before: delta < 0 ? workspaces[j].id : (j + 1 < workspaces.count ? workspaces[j + 1].id : nil))
        return true
    }

    /// Removes a workspace. Returns the tab IDs that left the live set; moved tabs keep their identity.
    /// `.closeTabs` archives every page it held (blank tabs are discarded).
    @discardableResult
    mutating func deleteWorkspace(_ id: UUID, _ disposition: DeletionDisposition, now: Date = Date()) throws -> [UUID] {
        guard let i = index(of: id) else { throw ModelError.unknownWorkspace }
        guard workspaces.count > 1 else { throw ModelError.lastWorkspace }
        let doomed = workspaces[i]
        var removed: [UUID] = []
        var nextSelection: UUID

        switch disposition {
        case .moveTabs(let targetID):
            guard targetID != id, let t = index(of: targetID) else { throw ModelError.unknownWorkspace }
            let moving = doomed.tabs.filter { $0.url != nil }
            guard workspaces[t].favorites.count + doomed.favorites.count <= Self.maxFavorites else {
                throw ModelError.limitReached("\(Self.maxFavorites) favorites per workspace; remove some before moving this workspace's favorites")
            }
            guard workspaces[t].pinnedPages.count + doomed.pinnedPages.count <= Self.maxPinnedPerWorkspace,
                  workspaces[t].pinTree.folderCount + doomed.pinTree.folderCount <= Self.maxFoldersPerWorkspace,
                  workspaces[t].tabs.count + moving.count <= Self.maxTabsPerWorkspace
            else { throw ModelError.limitReached("too many tabs to move into that workspace") }
            workspaces[t].pinTree += doomed.pinTree
            workspaces[t].favorites += doomed.favorites
            workspaces[t].tabs += moving
            removed = doomed.tabs.filter { $0.url == nil }.map(\.id)
            nextSelection = targetID
        case .closeTabs:
            removed = doomed.selectableIDs
            archive += (doomed.pinnedPages + doomed.favorites).map {
                ArchivedTab(id: $0.id, url: $0.url, title: $0.displayTitle, archivedAt: now, lastActiveAt: now,
                            workspaceID: doomed.id, workspaceName: doomed.name, reason: .spaceDeleted)
            }
            archive += doomed.tabs.compactMap { record in
                record.url.map {
                    ArchivedTab(id: record.id, url: $0, title: record.title, archivedAt: now, lastActiveAt: record.lastActiveAt,
                                workspaceID: doomed.id, workspaceName: doomed.name, reason: .spaceDeleted, customTitle: record.customTitle)
                }
            }
            let neighbour = workspaces[i == workspaces.count - 1 ? i - 1 : i + 1]
            nextSelection = neighbour.id
        }
        workspaces.remove(at: i)
        if selectedWorkspaceID == id { selectedWorkspaceID = nextSelection }
        repairSelections()
        return removed
    }

    // MARK: Tabs

    mutating func addTab(_ record: TabRecord, select: Bool) throws {
        let i = currentIndex
        guard workspaces[i].tabs.count < Self.maxTabsPerWorkspace else {
            throw ModelError.limitReached("\(Self.maxTabsPerWorkspace) tabs per workspace")
        }
        let previous = workspaces[i].selectedID
        workspaces[i].tabs.append(record)
        if select {
            touch(previous, record.lastActiveAt)
            workspaces[i].selectedID = record.id
        }
    }

    /// Selects a tab, pinned page or favorite of the current workspace. The tab being left and the new one count as active at `now`.
    @discardableResult
    mutating func select(_ id: UUID, now: Date = Date()) -> Bool {
        let i = currentIndex
        guard workspaces[i].selectableIDs.contains(id) else { return false }
        touch(workspaces[i].selectedID, now)
        workspaces[i].selectedID = id
        touch(id, now)
        return true
    }

    /// Records activity for an ordinary tab (pinned tabs and favorites are never auto-archived, so they keep no clock).
    mutating func touch(_ id: UUID?, _ now: Date) {
        guard let id else { return }
        for w in workspaces.indices {
            if let t = workspaces[w].tabs.firstIndex(where: { $0.id == id }) {
                workspaces[w].tabs[t].lastActiveAt = max(workspaces[w].tabs[t].lastActiveAt, now)
                return
            }
        }
    }

    /// The page workspace `w` selects once `id` closes: an ordinary tab's neighbour, else the first ordinary tab or other pinned page.
    func selectionAfterClosing(_ id: UUID, in w: Int) -> UUID? {
        let space = workspaces[w]
        if let t = space.tabs.firstIndex(where: { $0.id == id }) {
            let rest = space.tabs.filter { $0.id != id }
            return rest.isEmpty ? space.pinnedPages.first?.id : rest[min(t, rest.count - 1)].id
        }
        return space.tabs.first?.id ?? space.pinnedPages.first { $0.id != id }?.id
    }

    /// The page that becomes selected when `id` closes, when `id` is its Space's selection; nil otherwise. The shell selects it
    /// before the engine closes the page, so the engine's own choice (which ignores Spaces) never decides.
    func successorOfClosing(_ id: UUID) -> UUID? {
        guard let w = workspaces.indices.first(where: { workspaces[$0].selectableIDs.contains(id) }), workspaces[w].selectedID == id else { return nil }
        return selectionAfterClosing(id, in: w)
    }

    /// Removes an ordinary tab and moves its workspace's selection to a neighbour if it was selected.
    @discardableResult
    mutating func removeTab(_ id: UUID) -> Bool {
        guard case .regular(let wsID)? = location(of: id), let w = index(of: wsID),
              let t = workspaces[w].tabs.firstIndex(where: { $0.id == id }) else { return false }
        let next = workspaces[w].selectedID == id ? selectionAfterClosing(id, in: w) : nil
        workspaces[w].tabs.remove(at: t)
        workspaces[w].topics = TabTopic.reconciled(workspaces[w].topics, tabs: workspaces[w].tabs)
        if workspaces[w].selectedID == id { workspaces[w].selectedID = next }
        return true
    }

    /// Moves the current workspace's selection off `id` (used when a pinned tab or favorite is closed).
    mutating func deselect(_ id: UUID) {
        let i = currentIndex
        guard workspaces[i].selectedID == id else { return }
        workspaces[i].selectedID = selectionAfterClosing(id, in: i)
    }

    // Conversions between homes are all `place`; these keep the named entry points.

    /// `url` is the address the live page shows. It is validated as a web address through `place`; without one the tab's own
    /// saved address is used.
    mutating func pin(_ id: UUID, url: String? = nil) throws {
        guard case .regular(let wsID)? = location(of: id) else { throw ModelError.wrongLocation }
        try place(id, to: .pinned(workspace: wsID, folder: nil, before: nil), liveURL: url)
    }

    /// A pinned tab goes back to the top of its workspace's ordinary tabs, showing `url`.
    mutating func unpin(_ id: UUID, url: String?) throws {
        guard case .pinned(let wsID)? = location(of: id), let w = index(of: wsID) else { throw ModelError.wrongLocation }
        try place(id, to: .regular(workspace: wsID, before: workspaces[w].tabs.first?.id), liveURL: url)
    }

    /// Promotes a regular or pinned tab to a favorite of the workspace that holds it.
    mutating func favorite(_ id: UUID, url: String) throws {
        switch location(of: id) {
        case .regular(let ws)?, .pinned(let ws)?:
            try place(id, to: .favorites(workspace: ws, before: nil), liveURL: url)
        case .favorite?, .archived?: throw ModelError.wrongLocation
        case nil: throw ModelError.unknownTab
        }
    }

    /// Turns a favorite back into an ordinary tab of the workspace that holds it.
    mutating func unfavorite(_ id: UUID, url: String?) throws {
        guard let owner = favoriteOwner(of: id) else { throw ModelError.wrongLocation }
        try place(id, to: .regular(workspace: owner, before: nil), liveURL: url)
    }

    /// Moves a favorite, pinned or ordinary tab to another workspace (a favorite stays a favorite there, at the end).
    mutating func move(_ id: UUID, to targetID: UUID) throws {
        guard index(of: targetID) != nil else { throw ModelError.unknownWorkspace }
        switch location(of: id) {
        case .regular(let wsID)?:
            guard wsID != targetID else { return }
            try place(id, to: .regular(workspace: targetID, before: nil))
        case .pinned(let wsID)?:
            guard wsID != targetID else { return }
            try place(id, to: .pinned(workspace: targetID, folder: nil, before: nil))
        case .favorite?:
            guard favoriteOwner(of: id) != targetID else { return }
            try place(id, to: .favorites(workspace: targetID, before: nil))
        case .archived?: throw ModelError.wrongLocation
        case nil: throw ModelError.unknownTab
        }
    }

    /// Renames a pinned tab, favorite or open tab. A blank name clears the custom title.
    mutating func rename(_ id: UUID, to name: String?) throws {
        let custom = name.flatMap { SessionSanitizer.cleanName($0) }
        if let at = favoriteIndex(of: id) { workspaces[at.workspace].favorites[at.favorite].customTitle = custom; return }
        for w in workspaces.indices where workspaces[w].pinTree.updatePage(id, { $0.customTitle = custom }) { return }
        for w in workspaces.indices { if let t = workspaces[w].tabs.firstIndex(where: { $0.id == id }) { workspaces[w].tabs[t].customTitle = custom; return } }
        throw ModelError.unknownTab
    }

    /// Sets (or, for nil, clears) the emoji icon of a pinned tab or favorite.
    mutating func setIcon(_ id: UUID, to icon: String?) throws {
        let clean = SessionSanitizer.cleanIcon(icon)
        if icon != nil && !(icon ?? "").trimmingCharacters(in: .whitespaces).isEmpty && clean == nil { throw ModelError.invalidIcon }
        if let at = favoriteIndex(of: id) { workspaces[at.workspace].favorites[at.favorite].customIcon = clean; return }
        for w in workspaces.indices where workspaces[w].pinTree.updatePage(id, { $0.customIcon = clean }) { return }
        throw ModelError.unknownTab
    }

    /// Points a pinned tab or favorite at a new address.
    mutating func setSavedURL(_ id: UUID, to url: String) throws {
        guard let clean = SessionSanitizer.persistableURL(URL(string: url)) else { throw ModelError.unusableURL }
        if let at = favoriteIndex(of: id) { workspaces[at.workspace].favorites[at.favorite].url = clean; return }
        for w in workspaces.indices where workspaces[w].pinTree.updatePage(id, { $0.url = clean }) { return }
        throw ModelError.unknownTab
    }

    /// Records what a live tab currently shows. Ordinary tabs follow the page; pinned tabs and favorites only keep the
    /// title (their saved address is a user decision). Returns whether anything changed.
    @discardableResult
    mutating func updateLive(_ id: UUID, url: String?, title: String) -> Bool {
        switch location(of: id) {
        case .regular(let wsID)?:
            let w = index(of: wsID)!
            let t = workspaces[w].tabs.firstIndex { $0.id == id }!
            guard workspaces[w].tabs[t].url != url || workspaces[w].tabs[t].title != title else { return false }
            workspaces[w].tabs[t].url = url
            workspaces[w].tabs[t].title = title
            return true
        case .pinned(let wsID)?:
            let w = index(of: wsID)!
            var changed = false
            _ = workspaces[w].pinTree.updatePage(id) { page in
                guard page.title != title else { return }
                page.title = title
                changed = true
            }
            return changed
        case .favorite?:
            let at = favoriteIndex(of: id)!
            guard workspaces[at.workspace].favorites[at.favorite].title != title else { return false }
            workspaces[at.workspace].favorites[at.favorite].title = title
            return true
        case .archived?, nil:
            return false
        }
    }

    /// Reconciles selection and topic membership after a structural transaction.
    mutating func repairSelections() {
        for w in workspaces.indices {
            workspaces[w].topics = TabTopic.reconciled(workspaces[w].topics, tabs: workspaces[w].tabs)
            if let selected = workspaces[w].selectedID, workspaces[w].selectableIDs.contains(selected) { continue }
            workspaces[w].selectedID = workspaces[w].tabs.first?.id ?? workspaces[w].pinnedPages.first?.id
        }
    }

    // MARK: Validation

    /// Re-validates every field, whether from memory or disk. Identity collisions keep the first holder's identity and
    /// give later entries fresh IDs, so no saved page is lost to a collision.
    func sanitized() -> BrowserModel { sanitized(cleanArchive: nil) }

    /// `cleanArchive` is an Archive this function already returned. When this model still holds that same Archive (a tab
    /// switch or a title change leaves it alone), its entries keep their checked addresses and titles and only their
    /// identities are checked again: the Archive holds up to 10,000 entries, and re-parsing every address on each change
    /// was most of the cost of a tab switch.
    ///
    /// `cleanWorkspaces` are Spaces this function already returned, in the same way: a Space still equal to one of them (every
    /// Space but the one a title or address change touched) keeps its checked fields, and only its identities are checked again.
    func sanitized(cleanArchive: [ArchivedTab]?, cleanWorkspaces: [Workspace]? = nil) -> BrowserModel {
        var workspaceIDs = Set<UUID>()
        var tabIDs = Set<UUID>()
        func unique(_ id: UUID, in set: inout Set<UUID>) -> UUID {
            var candidate = id
            while !set.insert(candidate).inserted { candidate = UUID() }
            return candidate
        }
        func savedPage(_ page: SavedPage) -> SavedPage? {
            guard let url = SessionSanitizer.persistableURL(URL(string: page.url)) else { return nil }
            return SavedPage(id: unique(page.id, in: &tabIDs), url: url, title: SessionSanitizer.cleanTitle(page.title),
                             customTitle: page.customTitle.flatMap { SessionSanitizer.cleanName($0) },
                             customIcon: SessionSanitizer.cleanIcon(page.customIcon))
        }
        func nodes(_ list: [PinNode]) -> [PinNode] {
            list.compactMap { node in
                switch node {
                case .page(let page): return savedPage(page).map(PinNode.page)
                case .folder(let folder):
                    let id = unique(folder.id, in: &tabIDs)
                    return .folder(PinFolder(id: id, name: SessionSanitizer.cleanName(folder.name) ?? "Folder",
                                             collapsed: folder.collapsed, children: nodes(folder.children)))
                }
            }
        }
        // A Space's identities in the order the full check below claims them: its pinned tree (each folder before its
        // children), then its tabs, then its favorites.
        func identities(of ws: Workspace) -> [UUID] {
            func walk(_ list: [PinNode], into ids: inout [UUID]) {
                for node in list {
                    switch node {
                    case .page(let page): ids.append(page.id)
                    case .folder(let folder): ids.append(folder.id); walk(folder.children, into: &ids)
                    }
                }
            }
            var ids: [UUID] = []
            walk(ws.pinTree, into: &ids)
            ids += ws.tabs.map(\.id) + ws.favorites.map(\.id)
            return ids
        }
        let cleanByID = Dictionary((cleanWorkspaces ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [Workspace] = []
        for ws in workspaces {
            // Unchanged since it was checked, and none of its identities taken by an earlier Space: kept as is.
            if let clean = cleanByID[ws.id], clean == ws, !workspaceIDs.contains(ws.id) {
                let ids = identities(of: ws)
                if !ids.contains(where: tabIDs.contains) {
                    workspaceIDs.insert(ws.id)
                    tabIDs.formUnion(ids)
                    out.append(ws)
                    continue
                }
            }
            let wsID = unique(ws.id, in: &workspaceIDs)
            let tree = nodes(ws.pinTree)
            var tabs: [TabRecord] = []
            for record in ws.tabs {
                tabs.append(TabRecord(id: unique(record.id, in: &tabIDs),
                                      url: record.url.flatMap { URL(string: $0) }.flatMap(SessionSanitizer.persistableURL),
                                      title: SessionSanitizer.cleanTitle(record.title), customTitle: record.customTitle.flatMap { SessionSanitizer.cleanName($0) },
                                      lastActiveAt: record.lastActiveAt))
            }
            let favorites = ws.favorites.compactMap(savedPage)
            out.append(Workspace(id: wsID, name: SessionSanitizer.cleanName(ws.name) ?? "Workspace \(out.count + 1)",
                                 icon: SessionSanitizer.cleanIcon(ws.icon), color: ws.color, theme: ws.theme?.sanitized(),
                                 selectedID: ws.selectedID, pinTree: tree, tabs: tabs, favorites: favorites, glyph: ws.glyph,
                                 topics: TabTopic.reconciled(ws.topics, tabs: tabs)))
        }
        let archived: [ArchivedTab]
        if let cleanArchive, cleanArchive == archive, !archive.contains(where: { tabIDs.contains($0.id) }) {
            // This function returned this Archive, so its identities are already distinct from each other; only a live page
            // can have taken one since. None has: the Archive is kept as is, without re-inserting thousands of identities.
            archived = archive
        } else if let cleanArchive, cleanArchive == archive {
            var kept = archive
            for index in kept.indices {
                let id = unique(kept[index].id, in: &tabIDs)
                if id != kept[index].id { kept[index].id = id }
            }
            archived = kept
        } else { archived = archive.compactMap { entry in
            guard let url = SessionSanitizer.persistableURL(URL(string: entry.url)) else { return nil }
            return ArchivedTab(id: unique(entry.id, in: &tabIDs), url: url, title: SessionSanitizer.cleanTitle(entry.title),
                               archivedAt: entry.archivedAt, lastActiveAt: entry.lastActiveAt, workspaceID: entry.workspaceID,
                               workspaceName: SessionSanitizer.cleanName(entry.workspaceName) ?? "Workspace", reason: entry.reason,
                               customTitle: entry.customTitle.flatMap { SessionSanitizer.cleanName($0) })
        } }

        var model = out.isEmpty ? BrowserModel.fresh() : BrowserModel(selectedWorkspaceID: selectedWorkspaceID, workspaces: out)
        if model.workspace(model.selectedWorkspaceID) == nil { model.selectedWorkspaceID = model.workspaces[0].id }
        model.archive = archived
        model.repairSelections()
        return model
    }
}
