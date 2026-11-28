import Foundation

// Bringing bookmarks, sidebars and history over from another browser on this Mac. Parsing is pure: each reader
// turns the other browser's own file into the neutral shapes below, and `ImportBuilder` turns those into Flare
// Spaces within Flare's limits, counting whatever it had to leave out. Passwords, cookies and extensions are never read.

indirect enum ImportedNode: Equatable, Sendable {
    case page(title: String, url: String)
    case folder(name: String, children: [ImportedNode])

    var pageCount: Int {
        switch self {
        case .page: return 1
        case .folder(_, let children): return children.reduce(0) { $0 + $1.pageCount }
        }
    }
}

struct ImportedSpace: Equatable, Sendable {
    var name: String
    var icon: String?
    var pinned: [ImportedNode] = []
    var tabs: [ImportedNode] = []
    var favorites: [ImportedNode] = []

    var pageCount: Int { (pinned + tabs + favorites).reduce(0) { $0 + $1.pageCount } }
}

struct ImportedVisit: Equatable, Sendable {
    var url: String
    var title: String
    var lastVisit: Date
    var visitCount: Int
}

enum ImportSource: String, CaseIterable, Identifiable, Sendable {
    case arc, chrome, brave, edge, vivaldi, opera, operaGX, chromium, safari, firefox, zen
    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .arc: return "Arc"
        case .chrome: return "Google Chrome"
        case .brave: return "Brave"
        case .edge: return "Microsoft Edge"
        case .vivaldi: return "Vivaldi"
        case .opera: return "Opera"
        case .operaGX: return "Opera GX"
        case .chromium: return "Chromium"
        case .safari: return "Safari"
        case .firefox: return "Firefox"
        case .zen: return "Zen"
        }
    }

    private static func support(_ home: URL) -> URL { home.appendingPathComponent("Library/Application Support", isDirectory: true) }

    /// Opera keeps its one profile directly in its support folder instead of a "Default" subfolder.
    var hasSingleProfile: Bool { self == .opera || self == .operaGX }

    /// The Chromium profile folder ("Default") for Chromium-family browsers.
    func chromiumProfile(home: URL) -> URL? {
        let support = Self.support(home)
        switch self {
        case .chrome: return support.appendingPathComponent("Google/Chrome/Default")
        case .brave: return support.appendingPathComponent("BraveSoftware/Brave-Browser/Default")
        case .edge: return support.appendingPathComponent("Microsoft Edge/Default")
        case .vivaldi: return support.appendingPathComponent("Vivaldi/Default")
        case .chromium: return support.appendingPathComponent("Chromium/Default")
        case .opera: return support.appendingPathComponent("com.operasoftware.Opera")
        case .operaGX: return support.appendingPathComponent("com.operasoftware.OperaGX")
        case .arc, .safari, .firefox, .zen: return nil
        }
    }

    /// The folder this browser keeps its data in. When it exists but macOS refuses to list it, the browser is still
    /// listed, with a Full Disk Access hint instead of contents.
    func dataFolder(home: URL) -> URL {
        let support = Self.support(home)
        switch self {
        case .arc: return support.appendingPathComponent("Arc", isDirectory: true)
        case .chrome: return support.appendingPathComponent("Google/Chrome", isDirectory: true)
        case .brave: return support.appendingPathComponent("BraveSoftware/Brave-Browser", isDirectory: true)
        case .edge: return support.appendingPathComponent("Microsoft Edge", isDirectory: true)
        case .vivaldi: return support.appendingPathComponent("Vivaldi", isDirectory: true)
        case .chromium: return support.appendingPathComponent("Chromium", isDirectory: true)
        case .opera: return support.appendingPathComponent("com.operasoftware.Opera", isDirectory: true)
        case .operaGX: return support.appendingPathComponent("com.operasoftware.OperaGX", isDirectory: true)
        case .safari: return home.appendingPathComponent("Library/Safari", isDirectory: true)
        case .firefox: return support.appendingPathComponent("Firefox", isDirectory: true)
        case .zen: return support.appendingPathComponent("zen", isDirectory: true)
        }
    }

    /// The application bundle's file names, as installed in /Applications.
    var appNames: [String] {
        switch self {
        case .chrome: return ["Google Chrome.app"]
        case .brave: return ["Brave Browser.app"]
        case .zen: return ["Zen.app", "Zen Browser.app"]
        default: return [displayName + ".app"]
        }
    }

    /// True when the browser's app is in one of `folders` (by default /Applications and ~/Applications).
    func isInstalled(home: URL, folders: [URL]? = nil) -> Bool {
        let folders = folders ?? [URL(fileURLWithPath: "/Applications", isDirectory: true), home.appendingPathComponent("Applications", isDirectory: true)]
        return folders.contains { folder in appNames.contains { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) } }
    }

    /// The folder holding one subfolder per Firefox-family profile.
    func firefoxProfilesFolder(home: URL) -> URL? {
        switch self {
        case .firefox: return Self.support(home).appendingPathComponent("Firefox/Profiles", isDirectory: true)
        case .zen: return Self.support(home).appendingPathComponent("zen/Profiles", isDirectory: true)
        default: return nil
        }
    }

    /// The files this source is read from (bookmarks, then history).
    func files(home: URL) -> (structure: URL?, history: URL?) {
        switch self {
        case .safari:
            return (home.appendingPathComponent("Library/Safari/Bookmarks.plist"), home.appendingPathComponent("Library/Safari/History.db"))
        case .arc:
            // Arc's sidebar (Spaces, pinned tabs, Favorites) is its own JSON file; history is a Chromium database.
            let arc = dataFolder(home: home)
            return (arc.appendingPathComponent("StorableSidebar.json"), arc.appendingPathComponent("User Data/Default/History"))
        case .firefox, .zen:
            let places = BrowserImportProfiles.firefoxPlaces(self, home: home).first
            return (places, places)
        default:
            let profile = chromiumProfile(home: home)
            return (profile?.appendingPathComponent("Bookmarks"), profile?.appendingPathComponent("History"))
        }
    }
}

// MARK: Readers

enum ChromiumBookmarks {
    static func parse(_ data: Data) -> Result<[ImportedNode], FailureReason> {
        guard data.count <= BookmarkFile.maxBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let roots = object["roots"] as? [String: Any] else { return .failure(FailureReason("The bookmarks file isn’t in the expected format or exceeds 16 MB.")) }
        var count = 0
        func nodes(_ value: Any?, depth: Int) throws -> [ImportedNode] {
            guard depth <= BookmarkFile.maxDepth else { throw FailureReason("The bookmarks are nested too deeply.") }
            guard let value else { return [] }
            guard let children = value as? [[String: Any]] else { throw FailureReason("The bookmarks contain an invalid folder.") }
            return try children.compactMap { node in
                count += 1
                guard count <= BookmarkFile.maxNodes else { throw FailureReason("The bookmarks have too many entries.") }
                let name = node["name"] as? String ?? ""
                switch node["type"] as? String {
                case "url":
                    guard let url = node["url"] as? String else { throw FailureReason("A bookmark is missing its URL.") }
                    return .page(title: name, url: url)
                case "folder": return .folder(name: name, children: try nodes(node["children"], depth: depth + 1))
                default: throw FailureReason("The bookmarks contain an unsupported entry type.")
                }
            }
        }
        do {
            var out: [ImportedNode] = []
            for (key, name) in [("bookmark_bar", "Bookmarks Bar"), ("other", "Other Bookmarks"), ("synced", "Mobile Bookmarks")] {
                guard let root = roots[key] as? [String: Any] else { continue }
                let children = try nodes(root["children"], depth: 0)
                if !children.isEmpty { out.append(.folder(name: name, children: children)) }
            }
            return .success(out)
        } catch { return .failure(FailureReason(error.localizedDescription)) }
    }
}

enum SafariBookmarks {
    static func parse(_ data: Data) -> Result<[ImportedNode], FailureReason> {
        guard data.count <= BookmarkFile.maxBytes,
              let root = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] else {
            return .failure(FailureReason("The Safari bookmarks file isn’t in the expected format or exceeds 16 MB."))
        }
        var count = 0
        func children(of folder: [String: Any], depth: Int) throws -> [ImportedNode] {
            guard depth <= BookmarkFile.maxDepth else { throw FailureReason("The Safari bookmarks are nested too deeply.") }
            return try (folder["Children"] as? [[String: Any]] ?? []).compactMap { node in
                count += 1
                guard count <= BookmarkFile.maxNodes else { throw FailureReason("The Safari bookmarks have too many entries.") }
                switch node["WebBookmarkType"] as? String {
                case "WebBookmarkTypeLeaf":
                    let title = (node["URIDictionary"] as? [String: Any])?["title"] as? String ?? ""
                    return (node["URLString"] as? String).map { .page(title: title, url: $0) }
                case "WebBookmarkTypeList":
                    let title = node["Title"] as? String ?? ""
                    let name = title == "BookmarksBar" ? "Favorites Bar" : title == "BookmarksMenu" ? "Bookmarks Menu"
                        : title == "com.apple.ReadingList" ? "Reading List" : title
                    let kids = try children(of: node, depth: depth + 1)
                    return kids.isEmpty ? nil : .folder(name: name, children: kids)
                default: return nil
                }
            }
        }
        do { return .success(try children(of: root, depth: 0)) }
        catch { return .failure(FailureReason(error.localizedDescription)) }
    }
}

/// Arc's StorableSidebar.json: `sidebar.containers[]`, one of which holds `spaces`, `items` and `topAppsContainerIDs`.
/// Those arrays mix id strings with the objects themselves, so only the objects are read. Each Space names its pinned
/// and unpinned containers in `containerIDs` ("pinned", id, "unpinned", id); items form a tree through `childrenIds`
/// (or `parentID`). Favorites (Top Apps) are shared by every Space in Arc and go on the first imported Space.
enum ArcSidebar {
    static func parse(_ data: Data) -> Result<[ImportedSpace], FailureReason> {
        guard data.count <= BookmarkFile.maxBytes,
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let sidebar = object["sidebar"] as? [String: Any],
              let containers = sidebar["containers"] as? [Any] else {
            return .failure(FailureReason("Arc’s sidebar file isn’t in the expected format or exceeds 16 MB."))
        }
        var spaceObjects: [[String: Any]] = []
        var items: [String: [String: Any]] = [:]
        var itemOrder: [String] = []
        var topApps: [String] = []
        for case let container as [String: Any] in containers {
            spaceObjects += (container["spaces"] as? [Any] ?? []).compactMap { $0 as? [String: Any] }
            for case let item as [String: Any] in container["items"] as? [Any] ?? [] {
                guard let id = item["id"] as? String, items[id] == nil else { continue }
                items[id] = item
                itemOrder.append(id)
            }
            topApps += (container["topAppsContainerIDs"] as? [Any] ?? []).compactMap { $0 as? String }
        }
        guard items.count <= BookmarkFile.maxNodes, spaceObjects.count <= BookmarkFile.maxNodes else {
            return .failure(FailureReason("Arc’s sidebar has too many entries."))
        }
        var byParent: [String: [String]] = [:]
        for id in itemOrder { if let parent = items[id]?["parentID"] as? String { byParent[parent, default: []].append(id) } }

        var count = 0
        func childIDs(_ id: String) -> [String] {
            if let ids = items[id]?["childrenIds"] as? [Any] { return ids.compactMap { $0 as? String } }
            return byParent[id] ?? []
        }
        func nodes(under id: String, depth: Int, visiting: Set<String>) throws -> [ImportedNode] {
            guard depth <= BookmarkFile.maxDepth else { throw FailureReason("Arc’s sidebar is nested too deeply.") }
            var out: [ImportedNode] = []
            for child in childIDs(id) where !visiting.contains(child) {
                guard let item = items[child] else { continue }
                count += 1
                guard count <= BookmarkFile.maxNodes else { throw FailureReason("Arc’s sidebar has too many entries.") }
                let data = item["data"] as? [String: Any] ?? [:]
                let title = (item["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                if let tab = data["tab"] as? [String: Any] {
                    guard let url = tab["savedURL"] as? String, !url.isEmpty else { continue }
                    out.append(.page(title: title ?? tab["savedTitle"] as? String ?? "", url: url))
                    continue
                }
                let inner = try nodes(under: child, depth: depth + 1, visiting: visiting.union([child]))
                if data["list"] != nil {
                    if !inner.isEmpty { out.append(.folder(name: title ?? "Folder", children: inner)) }
                } else {
                    // Split views and other groupings: keep their pages, without a folder of their own.
                    out += inner
                }
            }
            return out
        }
        func container(_ space: [String: Any], _ key: String) -> String? {
            let ids = space["containerIDs"] as? [Any] ?? []
            guard let index = ids.firstIndex(where: { $0 as? String == key }), index + 1 < ids.count else { return nil }
            return ids[index + 1] as? String
        }
        func icon(_ space: [String: Any]) -> String? {
            let type = (space["customInfo"] as? [String: Any])?["iconType"] as? [String: Any]
            if let emoji = type?["emoji_v2"] as? String, !emoji.isEmpty { return emoji }
            if let code = type?["emoji"] as? Int, let scalar = Unicode.Scalar(code) { return String(Character(scalar)) }
            return nil
        }
        do {
            var spaces: [ImportedSpace] = []
            for space in spaceObjects {
                var imported = ImportedSpace(name: (space["title"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "Space", icon: icon(space))
                if let pinned = container(space, "pinned") { imported.pinned = try nodes(under: pinned, depth: 0, visiting: [pinned]) }
                if let unpinned = container(space, "unpinned") { imported.tabs = try nodes(under: unpinned, depth: 0, visiting: [unpinned]) }
                spaces.append(imported)
            }
            var favorites: [ImportedNode] = []
            var seen = Set<String>()
            for id in topApps {
                for case .page(let title, let url) in ImportBuilder.flatten(try nodes(under: id, depth: 0, visiting: [id])) where seen.insert(url).inserted {
                    favorites.append(.page(title: title, url: url))
                }
            }
            if !favorites.isEmpty {
                if let first = spaces.indices.first(where: { spaces[$0].pageCount > 0 }) ?? spaces.indices.first { spaces[first].favorites = favorites }
                else { spaces.append(ImportedSpace(name: "Arc Favorites", favorites: favorites)) }
            }
            return .success(spaces)
        } catch { return .failure(FailureReason(error.localizedDescription)) }
    }
}

// MARK: Building Flare Spaces

struct ImportReport: Equatable, Codable {
    var spaces = 0
    var pages = 0
    var historyEntries = 0
    /// Pages left out: not web addresses, or over Flare's per-Space limits.
    var skipped = 0
    var problems: [String] = []

    var summary: String {
        var parts: [String] = []
        if spaces > 0 { parts.append("\(spaces) \(spaces == 1 ? "Space" : "Spaces") with \(pages) \(pages == 1 ? "page" : "pages")") }
        if historyEntries > 0 { parts.append("\(historyEntries) history \(historyEntries == 1 ? "entry" : "entries")") }
        var text = parts.isEmpty ? "Nothing was imported." : "Imported " + parts.joined(separator: " and ") + "."
        if skipped > 0 { text += " \(skipped) \(skipped == 1 ? "item was" : "items were") left out (unsupported addresses or Flare’s capacity limits)." }
        return text
    }
}

enum ImportBuilder {
    struct Plan {
        var workspaces: [Workspace] = []
        var skipped = 0
        var spaceLimitReached = false
    }

    /// Preview and commit use the same capacity calculation, including empty or entirely invalid Spaces.
    static func plan(_ spaces: [ImportedSpace], existing: Int, existingNames: [String] = []) -> Plan {
        var plan = Plan()
        var taken = Set(existingNames.map { $0.lowercased() })
        for space in spaces where space.pageCount > 0 {
            guard existing + plan.workspaces.count < BrowserModel.maxWorkspaces else {
                plan.skipped += space.pageCount; plan.spaceLimitReached = true; continue
            }
            let colors = WorkspaceColor.allCases
            let (workspace, skipped) = workspace(from: space, color: colors[(existing + plan.workspaces.count) % colors.count])
            plan.skipped += skipped
            if !workspace.selectableIDs.isEmpty {
                var named = workspace
                named.name = uniqueName(workspace.name, taken: &taken)
                plan.workspaces.append(named)
            }
        }
        return plan
    }

    /// `name`, or `name 2`, `name 3`… when a Space (existing or earlier in this import) already uses it.
    static func uniqueName(_ name: String, taken: inout Set<String>) -> String {
        var candidate = name
        var n = 1
        while taken.contains(candidate.lowercased()) {
            n += 1
            let suffix = " \(n)"
            candidate = String(name.prefix(max(1, SessionSanitizer.maxNameLength - suffix.count))) + suffix
        }
        taken.insert(candidate.lowercased())
        return candidate
    }

    /// A Flare Space for `space`, within Flare's limits. Returns the Space and how many pages were left out.
    static func workspace(from space: ImportedSpace, color: WorkspaceColor) -> (Workspace, skipped: Int) {
        var budget = Budget()
        let pinned = nodes(space.pinned, depth: 1, budget: &budget)
        var tabs: [TabRecord] = []
        for case .page(let title, let url) in flatten(space.tabs) {
            guard tabs.count < BrowserModel.maxTabsPerWorkspace, let clean = SessionSanitizer.persistableURL(URL(string: url)) else { budget.skipped += 1; continue }
            tabs.append(TabRecord(id: UUID(), url: clean, title: SessionSanitizer.cleanTitle(title), lastActiveAt: Date()))
        }
        var favorites: [SavedPage] = []
        for case .page(let title, let url) in flatten(space.favorites) {
            guard favorites.count < BrowserModel.maxFavorites, let clean = SessionSanitizer.persistableURL(URL(string: url)) else { budget.skipped += 1; continue }
            favorites.append(SavedPage(id: UUID(), url: clean, title: SessionSanitizer.cleanTitle(title), customTitle: nil))
        }
        let name = SessionSanitizer.cleanName(space.name) ?? "Imported"
        var workspace = Workspace(id: UUID(), name: name, icon: SessionSanitizer.cleanIcon(space.icon), color: color, selectedID: nil, pinTree: pinned, tabs: tabs)
        workspace.favorites = favorites
        return (workspace, budget.skipped)
    }

    static func flatten(_ nodes: [ImportedNode]) -> [ImportedNode] {
        nodes.flatMap { node -> [ImportedNode] in
            if case .folder(_, let children) = node { return flatten(children) }
            return [node]
        }
    }

    private struct Budget { var pages = 0; var folders = 0; var skipped = 0 }

    private static func nodes(_ list: [ImportedNode], depth: Int, budget: inout Budget) -> [PinNode] {
        var out: [PinNode] = []
        for node in list {
            switch node {
            case .page(let title, let url):
                guard budget.pages < BrowserModel.maxPinnedPerWorkspace, let clean = SessionSanitizer.persistableURL(URL(string: url)) else { budget.skipped += 1; continue }
                budget.pages += 1
                out.append(.page(SavedPage(id: UUID(), url: clean, title: SessionSanitizer.cleanTitle(title), customTitle: nil)))
            case .folder(let name, let children):
                guard depth <= BrowserModel.maxFolderDepth, budget.folders < BrowserModel.maxFoldersPerWorkspace else { budget.skipped += node.pageCount; continue }
                budget.folders += 1
                let inner = nodes(children, depth: depth + 1, budget: &budget)
                if inner.isEmpty { budget.folders -= 1; continue }
                out.append(.folder(PinFolder(id: UUID(), name: SessionSanitizer.cleanName(name) ?? "Folder", collapsed: true, children: inner)))
            }
        }
        return out
    }
}

extension HistoryLog {
    /// Adds visits from another browser: an address already here keeps one entry with the later visit and the summed
    /// count. The log stays ordered by last visit and within `maxEntries`. Returns how many addresses were new.
    mutating func merging(_ visits: [ImportedVisit], scope: HistoryScope = .defaultProfile) -> Int {
        var byURL: [String: Int] = [:]
        for (index, entry) in entries.enumerated() where entry.scope == scope { byURL[entry.url] = index }
        var added = 0
        for visit in visits {
            guard let clean = SessionSanitizer.persistableURL(URL(string: visit.url)) else { continue }
            if let index = byURL[clean] {
                entries[index].lastVisit = max(entries[index].lastVisit, visit.lastVisit)
                entries[index].firstVisit = min(entries[index].firstVisit, visit.lastVisit)
                entries[index].visitCount = Self.addingVisits(entries[index].visitCount, visit.visitCount)
                if entries[index].title.isEmpty { entries[index].title = SessionSanitizer.cleanTitle(visit.title) }
            } else {
                byURL[clean] = entries.count
                entries.append(HistoryEntry(id: UUID(), url: clean, title: SessionSanitizer.cleanTitle(visit.title), firstVisit: visit.lastVisit,
                                            lastVisit: visit.lastVisit, visitCount: max(1, visit.visitCount), scope: scope))
                added += 1
            }
        }
        entries.sort { $0.lastVisit < $1.lastVisit }
        trim(scope)
        return added
    }
}
