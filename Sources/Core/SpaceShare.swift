import Foundation

// Share a Space: a `.flarespace` file holding one Space's name, icon, theme, and its pinned pages and folders (titles and
// web addresses only). Open tabs ("Today") are written only when the sender asks. Nothing else is ever written: no
// cookies, history, passwords, favorites, selection or activity times. The reader is hostile-input safe: it is capped
// by size, count and nesting before anything is built, ignores unknown keys, drops addresses that are not http(s) (and
// strips embedded credentials), and gives every item a new identity on import.

/// What a `.flarespace` file carries, already sanitized. Built only by `SpaceShare`.
struct SharedSpace: Equatable {
    struct Page: Equatable { var title: String; var url: String }
    indirect enum Item: Equatable {
        case page(Page)
        case folder(name: String, children: [Item])
    }
    var name: String
    var icon: String?
    var theme: WorkspaceTheme?
    var pinned: [Item]
    var today: [Page]
    /// Items left out because their address was missing, unusable or not http(s).
    var skipped: Int

    var pinnedPageCount: Int { Self.pages(in: pinned) }
    var folderCount: Int { Self.folders(in: pinned) }
    private static func pages(in items: [Item]) -> Int {
        items.reduce(0) { total, item in
            switch item { case .page: return total + 1; case .folder(_, let children): return total + pages(in: children) }
        }
    }
    private static func folders(in items: [Item]) -> Int {
        items.reduce(0) { total, item in
            switch item { case .page: return total; case .folder(_, let children): return total + 1 + folders(in: children) }
        }
    }
}

enum SpaceShare {
    static let formatName = "flarespace"
    static let currentVersion = 1
    /// The one extension Flare writes.
    static let fileExtension = "flarespace"
    /// 250 addresses of 8 KiB plus titles is under 3 MB; a file larger than this is not a Space.
    static let maxFileBytes = 3_000_000

    /// Whether a path names a Space file by extension, (case-insensitive). Content is judged by `decode`.
    static func isSpaceFile(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return ext == fileExtension
    }

    enum Failure: Error, Equatable, CustomStringConvertible {
        case tooLarge, notSpaceFile(String), unsupportedVersion(String), invalidName, limitExceeded(String)
        var description: String {
            switch self {
            case .tooLarge: return "That file is too large to be a Flare Space."
            case .notSpaceFile(let why): return "That isn't a Flare Space file (\(why))."
            case .unsupportedVersion(let v): return "This Space file uses format version \(v); this Flare reads version \(SpaceShare.currentVersion)."
            case .invalidName: return "The Space file has no usable name."
            case .limitExceeded(let what): return "The Space is over Flare's limits (\(what)); nothing was imported."
            }
        }
    }

    // MARK: Export

    /// The file for a Space. `includeToday` adds its open tabs; otherwise only pinned pages and folders are written.
    static func export(_ workspace: Workspace, includeToday: Bool) -> Data? {
        var object: [String: Any] = ["format": formatName, "version": currentVersion, "name": workspace.name]
        if let icon = SessionSanitizer.cleanIcon(workspace.icon) { object["icon"] = icon }
        if let theme = workspace.theme, let data = try? JSONEncoder().encode(theme),
           let json = try? JSONSerialization.jsonObject(with: data) { object["theme"] = json }
        object["pinned"] = workspace.pinTree.compactMap(encode)
        if includeToday { object["today"] = workspace.tabs.compactMap { tab in tab.url.flatMap { encodePage(title: tab.customTitle ?? tab.title, url: $0) } } }
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]),
              data.count <= maxFileBytes else { return nil }
        return data
    }

    private static func encode(_ node: PinNode) -> [String: Any]? {
        switch node {
        case .page(let page):
            return encodePage(title: page.customTitle ?? page.title, url: page.url)
        case .folder(let folder):
            return ["folder": folder.name, "children": folder.children.compactMap(encode)]
        }
    }

    private static func encodePage(title: String, url: String) -> [String: Any]? {
        guard let clean = URL(string: url).flatMap({ SessionSanitizer.persistableURL($0) }) else { return nil }
        return ["title": SessionSanitizer.cleanTitle(title), "url": clean]
    }

    /// A save-panel name: the Space's name without path separators.
    static func suggestedFileName(for workspace: Workspace) -> String {
        let name = (SessionSanitizer.cleanName(workspace.name) ?? "Space")
            .components(separatedBy: CharacterSet(charactersIn: "/\\:")).joined(separator: "-")
            .trimmingCharacters(in: CharacterSet(charactersIn: ". ").union(.whitespacesAndNewlines))
        return (name.isEmpty ? "Space" : name) + "." + fileExtension
    }

    // MARK: Import

    static func load(from url: URL) -> Result<SharedSpace, Failure> {
        let resolved = url.resolvingSymlinksInPath()
        guard let values = try? resolved.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]), values.isRegularFile == true else {
            return .failure(.notSpaceFile("not a readable file"))
        }
        if let size = values.fileSize, size > maxFileBytes { return .failure(.tooLarge) }
        guard let data = try? Data(contentsOf: resolved) else { return .failure(.notSpaceFile("not readable")) }
        return decode(data)
    }

    static func decode(_ data: Data) -> Result<SharedSpace, Failure> {
        guard data.count <= maxFileBytes else { return .failure(.tooLarge) }
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return .failure(.notSpaceFile("not a JSON object")) }
        guard root["format"] as? String == formatName else { return .failure(.notSpaceFile("wrong or missing format")) }
        guard let version = root["version"] as? Int, version == currentVersion else {
            return .failure(.unsupportedVersion(root["version"].map { "\($0)" } ?? "(missing)"))
        }
        guard let name = (root["name"] as? String).flatMap(SessionSanitizer.cleanName) else { return .failure(.invalidName) }
        var skipped = 0
        var counts = Counts()
        let pinned: [SharedSpace.Item]
        do { pinned = try items(root["pinned"], depth: 1, counts: &counts, skipped: &skipped) } catch let failure as Failure { return .failure(failure) } catch { return .failure(.notSpaceFile("unreadable")) }
        var today: [SharedSpace.Page] = []
        if let raw = root["today"] as? [Any] {
            guard raw.count <= BrowserModel.maxTabsPerWorkspace else { return .failure(.limitExceeded("\(BrowserModel.maxTabsPerWorkspace) open tabs")) }
            for entry in raw {
                if let page = (entry as? [String: Any]).flatMap(page) { today.append(page) } else { skipped += 1 }
            }
        }
        let theme = (root["theme"] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap { try? JSONDecoder().decode(WorkspaceTheme.self, from: $0) }
        return .success(SharedSpace(name: name, icon: SessionSanitizer.cleanIcon(root["icon"] as? String), theme: theme, pinned: pinned, today: today, skipped: skipped))
    }

    private struct Counts { var pages = 0, folders = 0 }

    private static func items(_ raw: Any?, depth: Int, counts: inout Counts, skipped: inout Int) throws -> [SharedSpace.Item] {
        guard let list = raw as? [Any] else { return [] }
        guard list.count <= BrowserModel.maxPinnedPerWorkspace + BrowserModel.maxFoldersPerWorkspace else { throw Failure.limitExceeded("too many pinned items") }
        var out: [SharedSpace.Item] = []
        for entry in list {
            guard let dictionary = entry as? [String: Any] else { skipped += 1; continue }
            if let folder = dictionary["folder"] as? String {
                guard depth <= BrowserModel.maxFolderDepth else { throw Failure.limitExceeded("folders nested \(BrowserModel.maxFolderDepth) levels deep") }
                counts.folders += 1
                guard counts.folders <= BrowserModel.maxFoldersPerWorkspace else { throw Failure.limitExceeded("\(BrowserModel.maxFoldersPerWorkspace) folders") }
                out.append(.folder(name: SessionSanitizer.cleanName(folder) ?? "Folder",
                                   children: try items(dictionary["children"], depth: depth + 1, counts: &counts, skipped: &skipped)))
            } else if let page = page(dictionary) {
                counts.pages += 1
                guard counts.pages <= BrowserModel.maxPinnedPerWorkspace else { throw Failure.limitExceeded("\(BrowserModel.maxPinnedPerWorkspace) pinned tabs") }
                out.append(.page(page))
            } else { skipped += 1 }
        }
        return out
    }

    private static func page(_ dictionary: [String: Any]) -> SharedSpace.Page? {
        guard let address = dictionary["url"] as? String, address.utf8.count <= SessionSanitizer.maxURLBytes,
              let url = URL(string: address), let clean = SessionSanitizer.persistableURL(url) else { return nil }
        return SharedSpace.Page(title: SessionSanitizer.cleanTitle(dictionary["title"] as? String ?? ""), url: clean)
    }

    // MARK: Adopting

    /// A name not in `existing` (case-insensitive): "Name", then "Name 2", "Name 3"... within the name length cap.
    static func uniqueName(_ name: String, existing: [String]) -> String {
        let taken = Set(existing.map { $0.lowercased() })
        guard taken.contains(name.lowercased()) else { return name }
        for n in 2...(existing.count + 2) {
            let suffix = " \(n)"
            let candidate = String(name.prefix(SessionSanitizer.maxNameLength - suffix.count)) + suffix
            if !taken.contains(candidate.lowercased()) { return candidate }
        }
        return name
    }

    /// The Space as a new workspace: fresh identities everywhere, a deduped name, nothing selected.
    static func workspace(from shared: SharedSpace, existingNames: [String], now: Date = Date()) -> Workspace {
        func node(_ item: SharedSpace.Item) -> PinNode {
            switch item {
            case .page(let page): return .page(SavedPage(id: UUID(), url: page.url, title: page.title, customTitle: nil))
            case .folder(let name, let children): return .folder(PinFolder(id: UUID(), name: name, collapsed: false, children: children.map(node)))
            }
        }
        return Workspace(id: UUID(), name: uniqueName(shared.name, existing: existingNames), icon: shared.icon, color: .gray, theme: shared.theme,
                         selectedID: nil, pinTree: shared.pinned.map(node),
                         tabs: shared.today.map { TabRecord(id: UUID(), url: $0.url, title: $0.title, lastActiveAt: now) })
    }
}

extension BrowserModel {
    /// Appends a shared Space (additively; existing Spaces are untouched, the selection stays) and returns its ID.
    @discardableResult
    mutating func addSharedSpace(_ shared: SharedSpace, now: Date = Date()) throws -> UUID {
        guard workspaces.count < Self.maxWorkspaces else { throw ModelError.limitReached("\(Self.maxWorkspaces) workspaces") }
        let workspace = SpaceShare.workspace(from: shared, existingNames: workspaces.map(\.name), now: now)
        workspaces.append(workspace)
        return workspace.id
    }
}
