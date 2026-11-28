import Foundation

// Every move between homes or within one goes through `place`: pin, unpin, favorite, reorder, drag and drop, move up/down,
// moving to another workspace. A favorite's destination always names the workspace that will own it.
// It validates the destination, limits and conversion first and changes nothing if any of them fails.

enum Destination: Equatable {
    /// `before` must be one of that workspace's favorites (end when nil).
    case favorites(workspace: UUID, before: UUID?)
    /// `folder` nil is the top level of the pinned area. `before` must be a sibling in that container (end when nil).
    case pinned(workspace: UUID, folder: UUID?, before: UUID?)
    case regular(workspace: UUID, before: UUID?)

    /// The item this destination inserts before, if any.
    var anchor: UUID? {
        switch self {
        case .favorites(_, let before), .pinned(_, _, let before), .regular(_, let before): return before
        }
    }
}

/// Where a dragged item lands relative to the row it is dropped on.
enum DropIntent: Equatable { case before, after, into }

private enum Container {
    case favorites(workspace: UUID)
    case pinned(workspace: UUID, folder: UUID?)
    case regular(workspace: UUID)

    func destination(before anchor: UUID?) -> Destination {
        switch self {
        case .favorites(let workspace): return .favorites(workspace: workspace, before: anchor)
        case .pinned(let workspace, let folder): return .pinned(workspace: workspace, folder: folder, before: anchor)
        case .regular(let workspace): return .regular(workspace: workspace, before: anchor)
        }
    }
}

private enum Held {
    case favorite(SavedPage, workspace: Int)
    case pinned(SavedPage, workspace: Int)
    case regular(TabRecord, workspace: Int)
    case folder(PinFolder, workspace: Int)
}

extension BrowserModel {
    private func held(_ id: UUID) -> Held? {
        for (w, ws) in workspaces.enumerated() {
            if let page = ws.favorites.first(where: { $0.id == id }) { return .favorite(page, workspace: w) }
            switch ws.pinTree.node(id) {
            case .page(let page)?: return .pinned(page, workspace: w)
            case .folder(let folder)?: return .folder(folder, workspace: w)
            case nil: break
            }
            if let record = ws.tabs.first(where: { $0.id == id }) { return .regular(record, workspace: w) }
        }
        return nil
    }

    private func siblingList(of id: UUID) -> (container: Container, ids: [UUID])? {
        for ws in workspaces {
            if ws.favorites.contains(where: { $0.id == id }) { return (.favorites(workspace: ws.id), ws.favorites.map(\.id)) }
            if let hit = ws.pinTree.siblings(of: id) { return (.pinned(workspace: ws.id, folder: hit.parent), hit.ids) }
            if ws.tabs.contains(where: { $0.id == id }) { return (.regular(workspace: ws.id), ws.tabs.map(\.id)) }
        }
        return nil
    }

    /// Moves a tab or pinned folder. `liveURL` is the address the live page shows; it is used when a tab changes
    /// between ordinary and saved homes. Pinned folders can only go to a pinned destination.
    mutating func place(_ id: UUID, to destination: Destination, liveURL: String? = nil, now: Date = Date()) throws {
        var draft = self
        try draft.performPlace(id, to: destination, liveURL: liveURL, now: now)
        self = draft
    }

    private mutating func performPlace(_ id: UUID, to destination: Destination, liveURL: String?, now: Date) throws {
        guard let held = held(id) else { throw ModelError.unknownTab }

        // Destination must exist, and the anchor must already be a sibling there.
        var targetWS: Int?
        var targetFolder: UUID?
        let anchor: UUID?
        switch destination {
        case .favorites(let wsID, let before):
            guard let w = index(of: wsID) else { throw ModelError.unknownWorkspace }
            if let before, !workspaces[w].favorites.contains(where: { $0.id == before }) { throw ModelError.wrongLocation }
            targetWS = w; anchor = before
        case .pinned(let wsID, let folder, let before):
            guard let w = index(of: wsID) else { throw ModelError.unknownWorkspace }
            if let folder {
                guard case .folder? = workspaces[w].pinTree.node(folder) else { throw ModelError.unknownFolder }
            }
            if let before {
                guard let hit = workspaces[w].pinTree.siblings(of: before), hit.parent == folder else { throw ModelError.wrongLocation }
            }
            targetWS = w; targetFolder = folder; anchor = before
        case .regular(let wsID, let before):
            guard let w = index(of: wsID) else { throw ModelError.unknownWorkspace }
            if let before, !workspaces[w].tabs.contains(where: { $0.id == before }) { throw ModelError.wrongLocation }
            targetWS = w; anchor = before
        }
        if anchor == id { return }  // already exactly there

        // What the item becomes, and the limits that apply, before anything is touched.
        var saved: SavedPage?
        var record: TabRecord?
        var sourceWS: Int?
        var fallbackSelection: UUID?

        switch held {
        case .folder(let folder, let source):
            guard case .pinned = destination, let w = targetWS else { throw ModelError.wrongLocation }
            if let target = targetFolder, target == folder.id || folder.children.containsNode(target) { throw ModelError.cycle }
            let base = targetFolder.flatMap { workspaces[w].pinTree.folderDepth($0) } ?? 0
            guard base + PinNode.folder(folder).folderLevels <= Self.maxFolderDepth else {
                throw ModelError.limitReached("folders can be nested \(Self.maxFolderDepth) levels deep")
            }
            if w != source {
                guard workspaces[w].pinnedPages.count + folder.children.pages.count <= Self.maxPinnedPerWorkspace else {
                    throw ModelError.limitReached("\(Self.maxPinnedPerWorkspace) pinned tabs per workspace")
                }
                guard workspaces[w].pinTree.folderCount + 1 + folder.children.folderCount <= Self.maxFoldersPerWorkspace else {
                    throw ModelError.limitReached("\(Self.maxFoldersPerWorkspace) folders per workspace")
                }
            }
        case .favorite(let page, _), .pinned(let page, _):
            switch destination {
            case .favorites:
                saved = page
            case .pinned: saved = page
            case .regular:
                record = TabRecord(id: page.id, url: liveURL.flatMap { SessionSanitizer.persistableURL(URL(string: $0)) } ?? page.url,
                                   title: page.title, customTitle: page.customTitle, lastActiveAt: now)
            }
        case .regular(let tab, let source):
            sourceWS = source
            switch destination {
            case .favorites, .pinned:
                guard let page = tab.savedPage(liveURL: liveURL) else { throw ModelError.unusableURL }
                saved = page
            case .regular: record = tab
            }
        }

        switch destination {
        case .favorites:
            if saved != nil, let w = targetWS {
                var already = 0
                if case .favorite(_, let source) = held, source == w { already = 1 }
                guard workspaces[w].favorites.count - already < Self.maxFavorites else {
                    throw ModelError.limitReached("\(Self.maxFavorites) favorites per workspace")
                }
            }
        case .pinned:
            if saved != nil, let w = targetWS {
                var already = 0
                if case .pinned(_, let source) = held, source == w { already = 1 }
                guard workspaces[w].pinnedPages.count - already < Self.maxPinnedPerWorkspace else {
                    throw ModelError.limitReached("\(Self.maxPinnedPerWorkspace) pinned tabs per workspace")
                }
            }
        case .regular:
            if record != nil, let w = targetWS {
                var already = 0
                if case .regular(_, let source) = held, source == w { already = 1 }
                guard workspaces[w].tabs.count - already < Self.maxTabsPerWorkspace else {
                    throw ModelError.limitReached("\(Self.maxTabsPerWorkspace) tabs per workspace")
                }
            }
        }

        // Take it out of where it is.
        switch held {
        case .favorite(_, let w): workspaces[w].favorites.removeAll { $0.id == id }
        case .pinned(_, let w), .folder(_, let w): workspaces[w].pinTree.removeNode(id)
        case .regular(_, let w):
            let t = workspaces[w].tabs.firstIndex { $0.id == id }!
            workspaces[w].tabs.remove(at: t)
            let tabs = workspaces[w].tabs
            fallbackSelection = tabs.isEmpty ? workspaces[w].pinnedPages.first?.id : tabs[min(t, tabs.count - 1)].id
        }

        // Put it in.
        switch destination {
        case .favorites:
            guard let w = targetWS, let saved else { throw ModelError.wrongLocation }
            workspaces[w].favorites.insert(saved, at: anchor.flatMap { a in workspaces[w].favorites.firstIndex { $0.id == a } } ?? workspaces[w].favorites.count)
        case .pinned:
            guard let w = targetWS else { throw ModelError.wrongLocation }
            let node: PinNode
            if let saved { node = .page(saved) } else if case .folder(let folder, _) = held { node = .folder(folder) } else { throw ModelError.wrongLocation }
            guard workspaces[w].pinTree.insertNode(node, parent: targetFolder, before: anchor) else { throw ModelError.wrongLocation }
        case .regular:
            guard let w = targetWS, let record else { throw ModelError.wrongLocation }
            workspaces[w].tabs.insert(record, at: anchor.flatMap { a in workspaces[w].tabs.firstIndex { $0.id == a } } ?? workspaces[w].tabs.count)
        }

        // A workspace that lost its selected tab takes the neighbour; then every workspace is checked.
        if let w = sourceWS, workspaces[w].selectedID == id, !workspaces[w].selectableIDs.contains(id),
           let fallbackSelection, workspaces[w].entryIDs.contains(fallbackSelection) {
            workspaces[w].selectedID = fallbackSelection
        }
        repairSelections()
    }

    /// Moves a tab or folder one step among its siblings (-1 earlier, +1 later). False at either end.
    @discardableResult
    mutating func nudge(_ id: UUID, by delta: Int) throws -> Bool {
        guard let (container, ids) = siblingList(of: id) else { throw ModelError.unknownTab }
        guard let i = ids.firstIndex(of: id), ids.indices.contains(i + delta), delta != 0 else { return false }
        let j = i + delta
        try place(id, to: container.destination(before: delta < 0 ? ids[j] : (j + 1 < ids.count ? ids[j + 1] : nil)))
        return true
    }

    /// Whether `nudge` would move this item (used to enable menu items).
    func canNudge(_ id: UUID, by delta: Int) -> Bool {
        guard let (_, ids) = siblingList(of: id), let i = ids.firstIndex(of: id) else { return false }
        return ids.indices.contains(i + delta)
    }

    /// The destination for dropping onto a row. `.into` on a folder appends inside it; elsewhere it behaves like `.before`.
    func destination(relativeTo target: UUID, _ intent: DropIntent) -> Destination? {
        if intent == .into, case .folder? = pinnedWorkspace(of: target)?.pinTree.node(target), let ws = pinnedWorkspace(of: target) {
            return .pinned(workspace: ws.id, folder: target, before: nil)
        }
        guard let (container, ids) = siblingList(of: target), let i = ids.firstIndex(of: target) else { return nil }
        return container.destination(before: intent == .after ? (i + 1 < ids.count ? ids[i + 1] : nil) : target)
    }

    /// Opens every folder above a pinned page so it is visible. Returns whether anything changed.
    @discardableResult
    mutating func expandFolders(above id: UUID) -> Bool {
        var changed = false
        for w in workspaces.indices {
            guard let ancestors = workspaces[w].pinTree.ancestorFolderIDs(of: id) else { continue }
            for folder in ancestors {
                workspaces[w].pinTree.withFolder(folder) { if $0.collapsed { $0.collapsed = false; changed = true } }
            }
        }
        return changed
    }

    // MARK: Folders

    @discardableResult
    mutating func createFolder(name: String, in workspaceID: UUID, parent: UUID? = nil, before anchor: UUID? = nil) throws -> UUID {
        guard let w = index(of: workspaceID) else { throw ModelError.unknownWorkspace }
        guard let cleaned = SessionSanitizer.cleanName(name) else { throw ModelError.invalidName }
        if let parent {
            guard case .folder? = workspaces[w].pinTree.node(parent) else { throw ModelError.unknownFolder }
        }
        if let anchor {
            guard let hit = workspaces[w].pinTree.siblings(of: anchor), hit.parent == parent else { throw ModelError.wrongLocation }
        }
        let depth = parent.flatMap { workspaces[w].pinTree.folderDepth($0) } ?? 0
        guard depth + 1 <= Self.maxFolderDepth else { throw ModelError.limitReached("folders can be nested \(Self.maxFolderDepth) levels deep") }
        guard workspaces[w].pinTree.folderCount < Self.maxFoldersPerWorkspace else {
            throw ModelError.limitReached("\(Self.maxFoldersPerWorkspace) folders per workspace")
        }
        let folder = PinFolder(id: UUID(), name: cleaned, collapsed: false, children: [])
        guard workspaces[w].pinTree.insertNode(.folder(folder), parent: parent, before: anchor) else { throw ModelError.wrongLocation }
        return folder.id
    }

    mutating func renameFolder(_ id: UUID, to name: String) throws {
        guard let cleaned = SessionSanitizer.cleanName(name) else { throw ModelError.invalidName }
        for w in workspaces.indices where workspaces[w].pinTree.withFolder(id, { $0.name = cleaned }) != nil { return }
        throw ModelError.unknownFolder
    }

    mutating func setFolderCollapsed(_ id: UUID, _ collapsed: Bool) throws {
        for w in workspaces.indices where workspaces[w].pinTree.withFolder(id, { $0.collapsed = collapsed }) != nil { return }
        throw ModelError.unknownFolder
    }

    /// Deletes a folder. `.keepPages` hoists its contents into the parent, in place; `.closePages` archives every page it
    /// held (pages and subfolders are gone from the pinned area). Returns the tab IDs that left the live set.
    @discardableResult
    mutating func deleteFolder(_ id: UUID, closingPages: Bool, now: Date = Date()) throws -> [UUID] {
        guard let w = workspaces.firstIndex(where: { $0.pinTree.containsNode(id) }), case .folder(let folder)? = workspaces[w].pinTree.node(id)
        else { throw ModelError.unknownFolder }
        guard closingPages else {
            workspaces[w].pinTree.replaceNode(id, with: folder.children)
            return []
        }
        let pages = folder.children.pages
        let ws = workspaces[w]
        archive += pages.map {
            ArchivedTab(id: $0.id, url: $0.url, title: $0.displayTitle, archivedAt: now, lastActiveAt: now,
                        workspaceID: ws.id, workspaceName: ws.name, reason: .closed)
        }
        workspaces[w].pinTree.removeNode(id)
        repairSelections()
        return pages.map(\.id)
    }
}

/// What a drag carries: a tab or folder, or a whole workspace. Plain text so it survives the pasteboard.
enum DragPayload: Equatable {
    static let pasteboardType = "local.flare.sidebar-item"
    static let maxTransferBytes = 128
    static func decode(_ data: Data) -> DragPayload? {
        guard data.count <= maxTransferBytes, let string = String(data: data, encoding: .utf8) else { return nil }
        return DragPayload(string)
    }
    case item(UUID)
    case workspace(UUID)

    var string: String {
        switch self {
        case .item(let id): return "flare-item:\(id.uuidString)"
        case .workspace(let id): return "flare-workspace:\(id.uuidString)"
        }
    }

    init?(_ string: String) {
        if string.hasPrefix("flare-item:"), let id = UUID(uuidString: String(string.dropFirst("flare-item:".count))) { self = .item(id) }
        else if string.hasPrefix("flare-workspace:"), let id = UUID(uuidString: String(string.dropFirst("flare-workspace:".count))) { self = .workspace(id) }
        else { return nil }
    }
}
