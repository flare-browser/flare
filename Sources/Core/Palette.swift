import Foundation

// Command-bar search: open tabs, favorites and pinned pages, workspaces, named commands, history, archived tabs, and
// whatever was typed as an address or a search. Pure: it ranks and names results; the engine performs the action.

enum PaletteKind: String, Equatable {
    case address, search, siteSearch, suggestion, tab, favorite, pinned, space, command, archived, history

    var label: String {
        switch self {
        case .address: return "Go"
        case .search: return "Search"
        case .siteSearch: return "Site Search"
        case .suggestion: return "Suggestion"
        case .tab: return "Tab"
        case .favorite: return "Favorite"
        case .pinned: return "Pinned"
        case .space: return "Workspace"
        case .command: return "Command"
        case .archived: return "Archived"
        case .history: return "History"
        }
    }

    var symbol: String {
        switch self {
        case .address: return "arrow.right.circle"
        case .search, .suggestion: return "magnifyingglass"
        case .siteSearch: return "text.magnifyingglass"
        case .tab: return "rectangle.on.rectangle"
        case .favorite: return "star"
        case .pinned: return "pin"
        case .space: return "square.stack"
        case .command: return "command"
        case .archived: return "archivebox"
        case .history: return "clock"
        }
    }

    fileprivate var bias: Int {
        switch self {
        case .address, .search, .siteSearch, .suggestion: return 0
        case .tab, .favorite, .pinned: return 8
        case .space, .command: return 6
        case .archived: return 3
        case .history: return 2
        }
    }
}

struct PaletteResult: Identifiable, Equatable {
    var id: String
    var kind: PaletteKind
    var title: String
    var subtitle: String
    var shortcut: String?
    var action: BrowserAction

    /// Make switching to an existing page visibly different from starting another navigation to its URL.
    func intentLabel(opensNewTab: Bool) -> String {
        switch action {
        case .selectTab: return "Switch to " + kind.label.lowercased()
        case .openInNewTab: return opensNewTab ? "Open in new tab" : "Navigate"
        case .restoreArchived: return "Restore tab"
        case .switchSpace: return "Switch Space"
        default: return kind.label
        }
    }
}

struct PaletteSources {
    var context: ActionContext
    var history: [HistoryEntry]
    var searchEngine: SearchEngine
    var siteSearches: [SiteSearch] = []
    /// The search engine's suggestions for the typed text, already fetched.
    var suggestions: [String] = []
    /// Shift-Return opens the top web result (`InstantLink`); the search row says so.
    var instantLinks = false
    var extensionCommands: [ExtensionCommandDescriptor] = []
}

enum Palette {
    static let maxResults = 30

    /// Commands the bar offers. Parameterized ones (workspaces, move targets) are added per workspace.
    private static let catalogEntries: [(action: BrowserAction, id: String, keywords: String)] = catalog.map { ($0.action, "\($0.action)", $0.keywords) }
    private static let catalog: [(action: BrowserAction, keywords: String)] = [
        (.newTab, "new tab blank open start homepage"),
        (.newSpace, "new workspace space create"),
        (.newFolder, "new folder pinned create group"),
        (.newDocument, "new document doc docs sheet notion word write"),
        (.askPage, "powerups ai ask page question local assistant"),
        (.summarizePage, "powerups ai summary summarize page"),
        (.tidyTabs, "powerups tidy organize group tabs websites"),
        (.undoTidyTabs, "undo tidy organize tabs"),
        (.tidyTitles, "powerups tidy titles rename shorten pinned favorites"),
        (.undoTidyTitles, "undo tidy titles rename"),
        (.splitLeft, "split left pane"),
        (.splitAbove, "split top above pane"),
        (.splitRight, "split pane right horizontal add"),
        (.splitBelow, "split pane below vertical add"),
        (.separateSplit, "separate split panes tabs ungroup"),
        (.toggleSplitExpansion, "expand split pane maximize full restore collapse"),
        (.removeFromSplit, "remove page pane split keep tab"),
        (.focusNextPane, "focus next split pane"),
        (.focusPreviousPane, "focus previous split pane"),
        (.openLibrary(.media), "library media images pdf"),
        (.openLibrary(.boosts), "library site styles css site customization"),
        (.openLibrary(.spaces), "library home manage workspaces spaces"),
        (.openLibrary(.archive), "archive archived tabs closed restore"),
        (.openLibrary(.history), "history visited pages"),
        (.openLibrary(.downloads), "downloads files"),
        (.openSettings, "settings preferences options"),
        (.togglePin, "pin unpin pinned tab"),
        (.toggleFavorite, "favorite favourite star bookmark unfavorite"),
        (.resetPinned, "reset pinned original page unload"),
        (.resetSpaceTabs, "reset all pinned favorites tabs space original pages"),
        (.setPinnedToCurrentPage, "replace pinned url current page saved"),
        (.closeTab, "close tab archive"),
        (.reopenClosedTab, "reopen restore closed tab undo"),
        (.duplicateTab, "duplicate copy tab"),
        (.openInNewWindow, "open move page tab new window"),
        (.reload, "reload refresh page"),
        (.forceReload, "force hard reload refresh bypass cache"),
        (.clearCookiesAndReload, "clear cookies site data reload refresh sign out"),
        (.clearCacheAndReload, "clear cache cached files reload refresh"),
        (.stopLoading, "stop loading cancel"),
        (.goBack, "back previous page history"),
        (.goForward, "forward next page"),
        (.find, "find search in page text"),
        (.copyURL, "copy url address link"),
        (.copyMarkdownURL, "copy markdown link title address"),
        (.copyQuotedURL, "copy link quote title address"),
        (.pageTool(.printPage), "print page paper"),
        (.pageTool(.savePDF), "save page pdf export"),
        (.pageTool(.saveArchive), "save page webarchive offline export"),
        (.pageTool(.renderedSource), "view rendered source html dom"),
        (.moveTabUp, "move tab up reorder earlier"),
        (.moveTabDown, "move tab down reorder later"),
        (.toggleSidebar, "sidebar hide show toggle"),
        (.toggleToolbar, "toolbar hide show address bar url chrome"),
        (.focusAddress, "address location url bar"),
        (.editSpace, "edit rename workspace space"),
        (.deleteSpace, "delete remove workspace space"),
        (.moveSpaceBackward, "move workspace earlier reorder space"),
        (.moveSpaceForward, "move workspace later reorder space"),
        (.nextSpace, "next workspace space"),
        (.previousSpace, "previous workspace space"),
        (.selectNextTab, "next tab"),
        (.selectPreviousTab, "previous tab"),
        (.zoomIn, "zoom in larger"),
        (.zoomOut, "zoom out smaller"),
        (.zoomReset, "zoom reset default actual size"),
        (.archiveInactiveNow, "archive inactive old tabs tidy clean up now"),
    ]

    static func results(for query: String, sources: PaletteSources, limit: Int = maxResults) -> [PaletteResult] {
        let c = sources.context
        let m = c.model
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = SearchText.tokens(text)

        // Everything that can be matched, with the fields it is matched on.
        var candidates: [(PaletteResult, fields: [(String, Int)])] = []
        var openURLs = Set<String>()

        func add(_ kind: PaletteKind, id: String, title: String, subtitle: String, action: BrowserAction, keywords: String = "", url: String = "", shortcut: String? = nil) {
            candidates.append((PaletteResult(id: "\(kind.rawValue):\(id)", kind: kind, title: title, subtitle: subtitle,
                                             shortcut: shortcut ?? (kind == .command ? action.shortcutHint : nil), action: action),
                               [(SearchText.foldCached(title), 3), (SearchText.foldCached(keywords), 2), (SearchText.foldCached(url), 1)]))
        }

        for command in sources.extensionCommands {
            add(.command, id: "extension-" + command.id, title: command.title,
                subtitle: command.extensionName + " · Extension", action: .performExtension(command.installation, command: command.command),
                keywords: "extension " + command.extensionName, shortcut: command.shortcut)
        }
        if text.lowercased().contains("split") {
            for id in m.currentWorkspace.entryIDs where id != c.model.selectedID {
                for direction in SplitDirection.allCases {
                    let action = BrowserAction.splitWith(id, direction)
                    if action.isEnabled(in: c) { add(.command, id: "split-\(id)-\(direction)", title: action.title(in: c), subtitle: "Existing tab • \(m.currentWorkspace.name)", action: action, keywords: "split existing pane") }
                }
            }
        }
        // Favorites belong to a workspace; the current one's come first, and picking another's switches to it.
        for ws in [m.currentWorkspace] + m.workspaces.filter({ $0.id != m.selectedWorkspaceID }) {
            for page in ws.favorites {
                openURLs.insert(page.url)
                add(.favorite, id: page.id.uuidString, title: page.displayTitle,
                    subtitle: ws.id == m.selectedWorkspaceID ? page.url : "\(ws.name) · \(page.url)", action: .selectTab(page.id), url: page.url)
            }
        }
        for ws in m.workspaces {
            for page in ws.pinnedPages {
                openURLs.insert(page.url)
                add(.pinned, id: page.id.uuidString, title: page.displayTitle, subtitle: "\(ws.name) · \(page.url)", action: .selectTab(page.id), url: page.url)
            }
            for record in ws.tabs {
                guard let url = record.url else { continue }
                openURLs.insert(url)
                let title = record.title.isEmpty ? (URL(string: url)?.host ?? url) : record.title
                add(.tab, id: record.id.uuidString, title: title, subtitle: "\(ws.name) · \(url)", action: .selectTab(record.id), url: url)
            }
        }
        for ws in m.workspaces where ws.id != m.selectedWorkspaceID {
            add(.space, id: ws.id.uuidString, title: "\(ws.plainBadge)  \(ws.name)", subtitle: "Switch workspace", action: .switchSpace(ws.id), keywords: "workspace space switch")
        }
        // The catalog's ids (each action's description, built by reflection) are made once, not on every keystroke.
        for (action, id, keywords) in catalogEntries where action.isEnabled(in: c) {
            add(.command, id: id, title: action.title(in: c), subtitle: "", action: action, keywords: keywords)
        }
        for ws in m.workspaces {
            let move = BrowserAction.moveTab(to: ws.id)
            if move.isEnabled(in: c) {
                add(.command, id: "\(move)", title: move.title(in: c), subtitle: "", action: move, keywords: "move tab workspace space send \(ws.name)")
            }
        }

        var out: [PaletteResult] = []
        if tokens.isEmpty {
            // Nothing typed: the commands people reach for first, then this workspace's tabs.
            out += candidates.filter { $0.0.kind == .command }.prefix(6).map(\.0)
            out += candidates.filter { $0.0.kind == .favorite || $0.0.kind == .pinned || $0.0.kind == .tab }.prefix(12).map(\.0)
            out += candidates.filter { $0.0.kind == .space }.map(\.0)
            return Array(out.prefix(limit))
        }

        func score(_ fields: [(String, Int)]) -> Int? {
            var total = 0
            for token in tokens {
                var best = 0
                for (field, weight) in fields {
                    guard let at = SearchText.offset(of: token, in: field) else { continue }
                    let atStart = at == 0
                    let atWord = !atStart && SearchText.wordBreaks.contains(field.utf8[field.utf8.index(field.utf8.startIndex, offsetBy: at - 1)])
                    best = max(best, (atStart ? 30 : atWord ? 20 : 10) * weight)
                }
                if best == 0 { return nil }
                total += best
            }
            return total
        }

        var ranked: [(result: PaletteResult, score: Int)] = []
        for (result, fields) in candidates {
            if let s = score(fields) { ranked.append((result, s + result.kind.bias)) }
        }

        // History and archive only when they add something an open tab doesn't.
        var seenURLs = openURLs
        var archivedHits = 0
        // The query is split once and each entry's fields are folded once per launch, not once per entry per keystroke.
        for entry in m.archive.reversed() where archivedHits < 6 {
            let url = SearchText.foldCached(entry.url)
            guard SearchText.matches(tokens: tokens, folded: [SearchText.foldCached(entry.title), url]) else { continue }
            archivedHits += 1
            let r = PaletteResult(id: "archived:\(entry.id.uuidString)", kind: .archived, title: entry.displayTitle,
                                  subtitle: "\(entry.workspaceName) · \(entry.url)", shortcut: nil, action: .restoreArchived(entry.id))
            ranked.append((r, (score([(SearchText.foldCached(entry.displayTitle), 3), (url, 1)]) ?? 1) + PaletteKind.archived.bias))
            seenURLs.insert(entry.url)
        }
        var historyHits = 0
        for entry in sources.history.reversed() where historyHits < 6 {
            guard !seenURLs.contains(entry.url), SearchText.matches(tokens: tokens, folded: [SearchText.foldCached(entry.title), SearchText.foldCached(entry.url)]),
                  let url = URL(string: entry.url) else { continue }
            historyHits += 1
            let r = PaletteResult(id: "history:\(entry.id.uuidString)", kind: .history, title: entry.displayTitle,
                                  subtitle: entry.url, shortcut: nil, action: .openInNewTab(url))
            ranked.append((r, (score([(SearchText.foldCached(entry.displayTitle), 3), (SearchText.foldCached(entry.url), 1)]) ?? 1) + PaletteKind.history.bias))
        }

        out = ranked.enumerated().sorted { a, b in
            a.element.score != b.element.score ? a.element.score > b.element.score : a.offset < b.offset
        }.map(\.element.result)

        if let url = AddressResolver.address(text) {
            out.insert(PaletteResult(id: "address:\(url.absoluteString)", kind: .address, title: "Open \(url.host ?? url.absoluteString)",
                                     subtitle: url.absoluteString, shortcut: nil, action: .openInNewTab(url)), at: 0)
            return Array(out.prefix(limit))
        }
        if let (site, siteQuery) = SiteSearch.match(text, in: sources.siteSearches) {
            if !siteQuery.isEmpty, let url = site.url(for: siteQuery) {
                out.insert(PaletteResult(id: "site:\(site.id):\(siteQuery)", kind: .siteSearch, title: "Search \(site.name) for “\(siteQuery)”",
                                         subtitle: site.keyword, shortcut: nil, action: .openInNewTab(url)), at: 0)
                return Array(out.prefix(limit))
            }
            if siteQuery.isEmpty, let home = site.homeURL {
                out.insert(PaletteResult(id: "site:\(site.id)", kind: .siteSearch, title: "Search \(site.name)",
                                         subtitle: "Press Tab or Space, then type your search", shortcut: "Tab", action: .openInNewTab(home)), at: 0)
            }
        }
        if let url = AddressResolver.searchURL(for: text, engine: sources.searchEngine) {
            let suggestions = sources.suggestions.prefix(SearchSuggestions.maxShown).compactMap { suggestion in
                sources.searchEngine.searchURL(for: suggestion).map {
                    PaletteResult(id: "suggest:\(suggestion)", kind: .suggestion, title: suggestion,
                                  subtitle: sources.searchEngine.displayName, shortcut: nil, action: .openInNewTab($0))
                }
            }
            out = Array(out.prefix(max(0, limit - 1 - suggestions.count)))
            let search = PaletteResult(id: "search:\(text)", kind: .search, title: "Search for “\(text)”",
                                       subtitle: sources.instantLinks ? "\(sources.searchEngine.displayName) · Shift-Return opens the top result" : sources.searchEngine.displayName,
                                       shortcut: nil, action: .openInNewTab(url))
            // The best few local matches keep Enter; the search and its suggestions follow them, then the rest.
            if suggestions.isEmpty { out.append(contentsOf: [search]) }
            else { out.insert(contentsOf: [search] + suggestions, at: min(out.count, 3)) }
        }
        return Array(out.prefix(limit))
    }
}

/// Shared with the native command-bar view so a short list never reserves a full scroll viewport.
enum PaletteLayout {
    static let rowHeight: Double = 48
    static let rowSpacing: Double = 3
    static func resultsHeight(count: Int, viewportHeight: Double, top: Double) -> Double {
        let content = count == 0 ? 64 : Double(count) * (rowHeight + rowSpacing) - rowSpacing + 16
        return min(content, 400, max(0, viewportHeight - top - 64 - 30 - 26))
    }
}
