import Foundation

/// One persistent owner for normal-window browser facts. Window selection and live pages are stored elsewhere.
struct SharedBrowserDocument: VersionedDocument {
    static let fileName = "browser-document.json"
    static let currentVersion = 1
    var version = currentVersion
    var layout: BrowserModel
    var splits: SplitDocument
    /// Older per-window sessions already incorporated into this document. Stored with the content atomically.
    var importedWindows: [UUID] = []

    func sanitized() -> SharedBrowserDocument { sanitized(reusing: nil) }

    /// `previous` is a document this function already returned (the one in memory): its Archive and its unchanged Spaces are
    /// not checked again (see `BrowserModel.sanitized(cleanArchive:cleanWorkspaces:)`).
    func sanitized(reusing previous: SharedBrowserDocument?) -> SharedBrowserDocument {
        let clean = layout.sanitized(cleanArchive: previous?.layout.archive, cleanWorkspaces: previous?.layout.workspaces)
        var seen = Set<UUID>()
        return SharedBrowserDocument(layout: clean, splits: splits.reconciled(with: clean), importedWindows: importedWindows.filter { seen.insert($0).inserted })
    }

    func including(_ window: UUID, layout old: BrowserModel, splits oldSplits: SplitDocument) -> Result<SharedBrowserDocument, FailureReason> {
        if importedWindows.contains(window) { return .success(self) }
        guard layout.workspaces.count + old.workspaces.count <= BrowserModel.maxWorkspaces,
              layout.archive.count + old.archive.count <= BrowserModel.maxArchived else {
            return .failure(FailureReason("This older window exceeds the shared document's limits. Its original session is kept and opens separately."))
        }
        func identities(_ model: BrowserModel) -> Set<UUID> {
            func nodes(_ list: [PinNode]) -> [UUID] {
                list.flatMap { node -> [UUID] in
                    switch node {
                    case .page(let page): return [page.id]
                    case .folder(let folder): return [folder.id] + nodes(folder.children)
                    }
                }
            }
            return Set(model.allTabIDs + model.workspaces.map(\.id) + model.workspaces.flatMap { nodes($0.pinTree) })
        }
        guard identities(layout).isDisjoint(with: identities(old)) else {
            return .failure(FailureReason("This older window has conflicting identities. Its session is kept and opens separately."))
        }
        var next = self
        next.layout.workspaces += old.workspaces
        next.layout.archive += old.archive
        next.layout.archive.sort { $0.archivedAt < $1.archivedAt }
        next.splits.groups += oldSplits.groups
        guard next.splits.sanitized().groups.count == next.splits.groups.count else {
            return .failure(FailureReason("This older window has conflicting split layouts. Its session is kept and opens separately."))
        }
        next.importedWindows.append(window)
        return .success(next)
    }
}

/// Window-owned presentation only: no duplicate tabs, URLs, cookie stores or layout trees.
struct WindowSelectionDocument: VersionedDocument {
    static let fileName = "window-selection.json"
    static let currentVersion = 1
    var version = currentVersion
    var workspace: UUID?
    var pages: [UUID: UUID] = [:]
    func sanitized() -> WindowSelectionDocument { self }

    private enum CodingKeys: String, CodingKey { case version, workspace, pages }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encodeIfPresent(workspace, forKey: .workspace)
        try c.encodeSorted(pages, forKey: .pages)
    }

    init(model: BrowserModel) {
        workspace = model.selectedWorkspaceID
        pages = Dictionary(uniqueKeysWithValues: model.workspaces.compactMap { ws in ws.selectedID.map { (ws.id, $0) } })
    }

    /// After a Space is deleted by another window: a selection that names a Space that no longer exists moves to `fallback`
    /// (the deleting window's choice) or, failing that, the shared model's own selection; page choices of gone Spaces are
    /// dropped. A selection that still resolves is returned unchanged.
    func reconciled(with shared: BrowserModel, fallback: UUID?) -> WindowSelectionDocument {
        var next = self
        if let workspace, shared.workspace(workspace) == nil {
            next.workspace = fallback.flatMap { shared.workspace($0) != nil ? $0 : nil } ?? shared.selectedWorkspaceID
        }
        let live = Set(shared.workspaces.map(\.id))
        next.pages = pages.filter { live.contains($0.key) }
        return next
    }

    func projecting(_ shared: BrowserModel) -> BrowserModel {
        var next = shared
        if let workspace, next.workspace(workspace) != nil { next.selectedWorkspaceID = workspace }
        for index in next.workspaces.indices {
            let space = next.workspaces[index]
            if let selected = pages[space.id], space.selectableIDs.contains(selected) { next.workspaces[index].selectedID = selected }
            else { next.workspaces[index].selectedID = space.tabs.first?.id ?? space.pinnedPages.first?.id ?? space.favorites.first?.id }
        }
        return next
    }
}

extension SharedBrowserDocument {
    private enum CodingKeys: String, CodingKey { case version, layout, splits, importedWindows }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        layout = try c.decode(BrowserModel.self, forKey: .layout)
        splits = try c.decode(SplitDocument.self, forKey: .splits)
        importedWindows = try c.decodeIfPresent([UUID].self, forKey: .importedWindows) ?? []
        guard layout.version == BrowserModel.currentVersion, splits.version == SplitDocument.currentVersion else {
            throw DecodingError.dataCorruptedError(forKey: .layout, in: c, debugDescription: "Unsupported nested browser or split document version")
        }
    }
}
