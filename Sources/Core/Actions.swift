import Foundation

// One vocabulary of things the user can do. Menus, the command bar and keyboard shortcuts all name an action here and
// the engine performs it in one place (`BrowserState.perform`); availability and titles live here so every surface
// agrees. Nothing in this file knows about WebKit.

enum LibrarySection: String, CaseIterable, Codable, Equatable {
    case media, downloads, spaces, boosts, archive, history

    var title: String {
        switch self {
        case .media: return "Media"
        case .boosts: return "Site Styles"
        case .spaces: return "Spaces"
        case .archive: return "Archive"
        case .history: return "History"
        case .downloads: return "Downloads"
        }
    }

    var symbol: String {
        switch self {
        case .media: return "photo.on.rectangle"
        case .boosts: return "paintbrush.pointed"
        case .spaces: return "square.stack"
        case .archive: return "archivebox"
        case .history: return "clock"
        case .downloads: return "arrow.down.circle"
        }
    }
}

enum BrowserAction: Equatable {
    // Tabs and pages
    case commandBar, newTab, closeTab, reopenClosedTab, duplicateTab
    /// Chromium windows only: the selected page's address in a new window of the Space, and its tab closes.
    case openInNewWindow
    case reload, stopLoading, goBack, goForward
    /// Reload bypassing the cache; and reloads after removing this site's cookies, or its cached files.
    case forceReload, clearCookiesAndReload, clearCacheAndReload
    case togglePin, toggleFavorite, resetPinned, setPinnedToCurrentPage, copyURL
    /// Every pinned tab and Favorite of the current Space back to its saved page.
    case resetSpaceTabs
    case moveTabUp, moveTabDown, moveTab(to: UUID)
    case selectNextTab, selectPreviousTab, selectTab(UUID), selectTabNumber(Int)
    case newFolder
    /// A new document in the chosen document app (Settings ▸ Profiles), in a new tab.
    case newDocument
    case performExtension(UUID, command: String?)
    // Workspaces
    case newSpace, editSpace, deleteSpace, switchSpace(UUID), nextSpace, previousSpace, moveSpaceBackward, moveSpaceForward
    // Window
    case toggleSidebar, focusAddress, openSettings, openLibrary(LibrarySection)
    /// Shows or hides the toolbar above the page (a saved setting).
    case toggleToolbar
    case find, findNext, findPrevious, zoomIn, zoomOut, zoomReset
    // Content
    case openInNewTab(URL), restoreArchived(UUID), archiveInactiveNow
    case pageTool(PageTool), copyMarkdownURL, copyQuotedURL
    case askPage, summarizePage, tidyTabs, undoTidyTabs, tidyTitles, undoTidyTitles
    case splitRight, splitLeft, splitAbove, splitBelow, separateSplit, removeFromSplit, focusNextPane, focusPreviousPane
    /// Shows only the selected pane of a split for a while; the same command restores the layout.
    case toggleSplitExpansion
    case splitWith(UUID, SplitDirection)
}

extension BrowserAction {
    /// An SF Symbol that says what a command does, for the command bar; nil uses the generic command glyph.
    var symbol: String? {
        switch self {
        case .newTab: return "plus.square"
        case .closeTab: return "xmark.square"
        case .reopenClosedTab: return "arrow.uturn.backward.square"
        case .duplicateTab: return "plus.square.on.square"
        case .openInNewWindow: return "macwindow.badge.plus"
        case .reload, .forceReload: return "arrow.clockwise"
        case .clearCookiesAndReload, .clearCacheAndReload: return "arrow.clockwise.circle"
        case .goBack: return "chevron.backward"
        case .goForward: return "chevron.forward"
        case .togglePin: return "pin"
        case .toggleFavorite: return "star"
        case .copyURL, .copyMarkdownURL, .copyQuotedURL: return "link"
        case .newFolder: return "folder.badge.plus"
        case .newDocument: return "doc.badge.plus"
        case .newSpace: return "square.stack.badge.plus"
        case .editSpace: return "paintpalette"
        case .deleteSpace: return "trash"
        case .nextSpace, .previousSpace: return "square.stack"
        case .toggleSidebar: return "sidebar.left"
        case .focusAddress: return "magnifyingglass"
        case .openSettings: return "gearshape"
        case .openLibrary(let section): return section.symbol
        case .toggleToolbar: return "menubar.rectangle"
        case .find, .findNext, .findPrevious: return "text.magnifyingglass"
        case .zoomIn: return "plus.magnifyingglass"
        case .zoomOut: return "minus.magnifyingglass"
        case .zoomReset: return "1.magnifyingglass"
        case .archiveInactiveNow: return "archivebox"
        case .askPage: return "bubble.left.and.text.bubble.right"
        case .summarizePage: return "text.append"
        case .tidyTabs, .undoTidyTabs, .tidyTitles, .undoTidyTitles: return "sparkles"
        case .splitRight, .splitLeft, .splitAbove, .splitBelow, .splitWith: return "rectangle.split.2x1"
        case .separateSplit, .removeFromSplit: return "rectangle"
        case .toggleSplitExpansion: return "arrow.up.left.and.arrow.down.right"
        case .pageTool(let tool):
            switch tool {
            case .printPage: return "printer"
            case .savePDF: return "doc.richtext"
            case .saveArchive: return "square.and.arrow.down"
            case .captureViewport, .captureLibrary: return "camera.viewfinder"
            case .renderedSource: return "chevron.left.forwardslash.chevron.right"
            }
        default: return nil
        }
    }
}

/// What availability and titles depend on: the saved layout plus facts about the page being viewed.
struct ActionContext {
    var model: BrowserModel
    /// Persistable address of the selected page, nil for a blank tab or a page that can't be saved.
    var selectedURL: String?
    var selectedIsBlank = true
    var canGoBack = false
    var canGoForward = false
    var isLoading = false
    var autoArchive = AutoArchiveInterval.off
    /// Dialogs and windows (Settings, Library) exist; false in headless runs.
    var hasUI = false
    var canAddSplit = false
    var hasSplit = false
    var splitExpanded = false
    var toolbarVisible = true
    var assistantEnabled = false
    var tidyEnabled = false
    var canUndoTidy = false
    var canUndoTitleTidy = false
    var splitDocument = SplitDocument()
    var tidyTitlesEnabled = false
    /// Set by a window that can open a page in another window (`WindowsPlan.canMoveToNewWindow`).
    var canOpenInNewWindow = false

    var selectedLocation: TabLocation? { model.selectedID.flatMap { model.location(of: $0) } }
}

extension BrowserAction {
    func isEnabled(in c: ActionContext) -> Bool {
        let m = c.model
        let selected = m.selectedID
        switch self {
        case .performExtension: return c.model.selectedID != nil
        case .askPage, .summarizePage: return c.assistantEnabled && !c.selectedIsBlank
        case .newDocument: return true
        case .tidyTabs: return c.tidyEnabled && c.model.currentWorkspace.tabs.count > 1
        case .undoTidyTabs: return c.canUndoTidy
        case .tidyTitles: return c.tidyTitlesEnabled && !(c.model.currentWorkspace.pinnedPages.isEmpty && c.model.currentWorkspace.favorites.isEmpty)
        case .undoTidyTitles: return c.canUndoTitleTidy
        case .splitWith(let source, _):
            return selected.map { c.splitDocument.placementProblem(.item(source), beside: $0, model: m) == nil } ?? false
        case .splitRight, .splitLeft, .splitAbove, .splitBelow: return c.canAddSplit
        case .separateSplit, .removeFromSplit, .focusNextPane, .focusPreviousPane, .toggleSplitExpansion: return c.hasSplit
        case .pageTool: return c.hasUI && !c.selectedIsBlank
        case .copyMarkdownURL, .copyQuotedURL: return c.selectedURL != nil
        case .newSpace, .newFolder, .openSettings, .openLibrary: return c.hasUI
        case .commandBar, .newTab, .toggleSidebar, .toggleToolbar, .focusAddress, .openInNewTab: return true
        case .closeTab: return selected != nil
        case .reopenClosedTab: return m.reopenable != nil
        case .duplicateTab, .copyURL: return c.selectedURL != nil
        case .openInNewWindow: return c.canOpenInNewWindow
        case .reload, .forceReload, .clearCookiesAndReload, .clearCacheAndReload, .zoomIn, .zoomOut, .zoomReset: return !c.selectedIsBlank
        case .find, .findNext, .findPrevious: return !c.selectedIsBlank
        case .stopLoading: return c.isLoading
        case .goBack: return c.canGoBack
        case .goForward: return c.canGoForward
        case .togglePin:
            switch c.selectedLocation {
            case .pinned?: return true
            case .regular?: return c.selectedURL != nil
            default: return false
            }
        case .toggleFavorite:
            switch c.selectedLocation {
            case .favorite?: return true
            case .regular?, .pinned?: return c.selectedURL != nil
            default: return false
            }
        case .resetSpaceTabs: return !c.model.currentWorkspace.pinnedPages.isEmpty || !c.model.currentFavorites.isEmpty
        case .resetPinned:
            switch c.selectedLocation {
            case .pinned?, .favorite?: return true
            default: return false
            }
        case .setPinnedToCurrentPage:
            switch c.selectedLocation {
            case .pinned?, .favorite?: return c.selectedURL != nil
            default: return false
            }
        case .moveTabUp: return selected.map { m.canNudge($0, by: -1) } ?? false
        case .moveTabDown: return selected.map { m.canNudge($0, by: 1) } ?? false
        case .moveTab(let target):
            switch c.selectedLocation {
            case .regular(let ws)?, .pinned(let ws)?: return ws != target && m.workspace(target) != nil
            case .favorite?: return selected.flatMap(m.favoriteOwner(of:)).map { $0 != target && m.workspace(target) != nil } ?? false
            default: return false
            }
        case .selectNextTab, .selectPreviousTab, .selectTabNumber: return !m.visibleOrder.isEmpty
        case .selectTab(let id):
            switch m.location(of: id) {
            case .favorite?, .pinned?, .regular?: return true
            default: return false
            }
        case .editSpace: return c.hasUI
        case .deleteSpace: return c.hasUI && m.workspaces.count > 1
        case .switchSpace(let id): return m.workspace(id) != nil && id != m.selectedWorkspaceID
        case .nextSpace, .previousSpace: return m.workspaces.count > 1
        case .moveSpaceBackward: return m.workspaces.first?.id != m.selectedWorkspaceID
        case .moveSpaceForward: return m.workspaces.last?.id != m.selectedWorkspaceID
        case .restoreArchived(let id): return m.archived(id) != nil
        case .archiveInactiveNow: return c.autoArchive != .off
        }
    }

    func title(in c: ActionContext) -> String {
        switch self {
        case .performExtension: return "Run Extension Command"
        case .askPage: return "Ask on Page…"
        case .summarizePage: return "Summarize Current Page"
        case .tidyTabs: return "Tidy Tabs"
        case .undoTidyTabs: return "Undo Tidy Tabs"
        case .tidyTitles: return "Tidy Pinned Titles"
        case .undoTidyTitles: return "Undo Tidy Titles"
        case .splitLeft: return "Add Left Split"
        case .splitAbove: return "Add Top Split"
        case .splitRight: return "Add Right Split"
        case .splitBelow: return "Add Bottom Split"
        case .separateSplit: return "Separate Split into Tabs"
        case .toggleSplitExpansion: return c.splitExpanded ? "Restore Split" : "Expand Current Split"
        case .removeFromSplit: return "Remove Page from Split"
        case .focusNextPane: return "Focus Next Split Pane"
        case .focusPreviousPane: return "Focus Previous Split Pane"
        case .splitWith(let id, let direction):
            let name = c.model.currentWorkspace.tabs.first(where: { $0.id == id })?.title ?? c.model.savedPage(id)?.displayTitle ?? "Page"
            return "Split \(direction.rawValue): \(name)"
        case .pageTool(let tool): return tool.title
        case .copyMarkdownURL: return "Copy Markdown Link"
        case .copyQuotedURL: return "Copy Link as Quote"
        case .commandBar: return "Command Bar"
        case .newTab: return "New Tab"
        case .newDocument: return "New Document"
        case .closeTab: return "Close Tab"
        case .reopenClosedTab: return "Reopen Closed Tab"
        case .duplicateTab: return "Duplicate Tab"
        case .openInNewWindow: return "Open in New Window"
        case .reload: return "Reload Page"
        case .forceReload: return "Force Reload Page"
        case .clearCookiesAndReload: return "Clear Cookies and Reload"
        case .clearCacheAndReload: return "Clear Cache and Reload"
        case .stopLoading: return "Stop Loading"
        case .goBack: return "Back"
        case .goForward: return "Forward"
        case .togglePin: return c.selectedLocation.map { if case .pinned = $0 { return "Unpin Tab" } else { return "Pin Tab" } } ?? "Pin Tab"
        case .toggleFavorite: return c.selectedLocation == .favorite ? "Remove from Favorites" : "Add to Favorites"
        case .resetSpaceTabs: return "Reset All Tabs in This Space…"
        case .resetPinned: return c.selectedLocation == .favorite ? "Reset to Saved Page" : "Reset to Pinned Page"
        case .setPinnedToCurrentPage: return c.selectedLocation == .favorite ? "Use Current Page as Saved Page" : "Use Current Page as Pinned Page"
        case .copyURL: return "Copy URL"
        case .moveTabUp: return "Move Tab Up"
        case .moveTabDown: return "Move Tab Down"
        case .moveTab(let id): return "Move Tab to \(c.model.workspace(id).map { "\($0.plainBadge) \($0.name)" } ?? "Workspace")"
        case .selectNextTab: return "Next Tab"
        case .selectPreviousTab: return "Previous Tab"
        case .selectTab(let id): return c.model.savedPage(id)?.displayTitle ?? "Tab"
        case .selectTabNumber(let n): return n == 9 ? "Last Tab" : "Tab \(n)"
        case .newFolder: return "New Folder…"
        case .newSpace: return "New Space…"
        case .editSpace: return "Edit Current Workspace…"
        case .deleteSpace: return "Delete Current Workspace…"
        case .switchSpace(let id): return "Switch to \(c.model.workspace(id).map { "\($0.plainBadge) \($0.name)" } ?? "Workspace")"
        case .nextSpace: return "Next Workspace"
        case .previousSpace: return "Previous Workspace"
        case .moveSpaceBackward: return "Move Workspace Earlier"
        case .moveSpaceForward: return "Move Workspace Later"
        case .toggleSidebar: return "Toggle Sidebar"
        case .toggleToolbar: return c.toolbarVisible ? "Hide Toolbar" : "Show Toolbar"
        case .focusAddress: return "Open Location"
        case .openSettings: return "Settings"
        case .openLibrary(let section): return section == .spaces ? "Library" : "Library: \(section.title)"
        case .find: return "Find in Page"
        case .findNext: return "Find Next"
        case .findPrevious: return "Find Previous"
        case .zoomIn: return "Zoom In"
        case .zoomOut: return "Zoom Out"
        case .zoomReset: return "Default Zoom"
        case .openInNewTab(let url): return url.host ?? url.absoluteString
        case .restoreArchived(let id): return c.model.archived(id).map { "Restore \($0.displayTitle)" } ?? "Restore Archived Tab"
        case .archiveInactiveNow: return "Archive Inactive Tabs Now"
        }
    }

    /// Display-only: the keyboard shortcut a menu item carries for this action.
    var shortcutHint: String? {
        switch self {
        case .splitRight: return "⌃⌘D"
        case .splitBelow: return "⌃⇧⌘D"
        case .splitLeft: return "⌃⌥⌘D"
        case .splitAbove: return "⌃⌥⇧⌘D"
        case .focusNextPane: return "⌃⌘E"
        case .toggleSplitExpansion: return "⇧⌘↩"
        case .focusPreviousPane: return "⌃⇧⌘E"
        case .commandBar, .newTab: return "⌘T"
        case .closeTab: return "⌘W"
        case .reopenClosedTab: return "⇧⌘T"
        case .reload: return "⌘R"
        case .forceReload: return "⇧⌘R"
        case .copyURL: return "⇧⌘C"
        case .copyMarkdownURL: return "⌥⇧⌘C"
        case .stopLoading: return "⌘."
        case .goBack: return "⌘["
        case .goForward: return "⌘]"
        case .togglePin: return "⌥⌘P"
        case .toggleFavorite: return "⌥⌘D"
        case .selectNextTab: return "⌃⇥"
        case .selectPreviousTab: return "⌃⇧⇥"
        case .newSpace: return "⌃⇧N"
        case .nextSpace: return "⌥⌘]"
        case .previousSpace: return "⌥⌘["
        case .toggleSidebar: return "⌘S"
        case .toggleToolbar: return "⇧⌘B"
        case .focusAddress: return "⌘L"
        case .openSettings: return "⌘,"
        case .openLibrary(let section):
            switch section {
            case .media, .boosts: return nil
            case .spaces: return "⇧⌘L"
            case .archive: return "⇧⌘A"
            case .history: return "⌘Y"
            case .downloads: return "⌥⌘L"
            }
        case .find: return "⌘F"
        case .findNext: return "⌘G"
        case .findPrevious: return "⇧⌘G"
        case .zoomIn: return "⌘+"
        case .zoomOut: return "⌘-"
        case .zoomReset: return "⌘0"
        default: return nil
        }
    }
}

extension BrowserAction {
    /// Stable menu command identity. Titles can change with selection, feature naming, or localization.
    var shortcutID: String? {
        switch self {
        case .commandBar, .newTab: return "newTab"
        case .closeTab: return "closeTab"
        case .reopenClosedTab: return "reopenTab"
        case .duplicateTab: return "duplicateTab"
        case .openInNewWindow: return "openInNewWindow"
        case .newDocument: return "newDocument"
        case .reload: return "reload"
        case .forceReload: return "forceReload"
        case .clearCookiesAndReload: return "clearCookiesAndReload"
        case .clearCacheAndReload: return "clearCacheAndReload"
        case .stopLoading: return "stopLoading"
        case .goBack: return "goBack"
        case .goForward: return "goForward"
        case .togglePin: return "togglePin"
        case .toggleFavorite: return "toggleFavorite"
        case .resetPinned: return "resetPinned"
        case .resetSpaceTabs: return "resetSpaceTabs"
        case .copyURL: return "copyURL"
        case .copyMarkdownURL: return "copyMarkdownURL"
        case .copyQuotedURL: return "copyQuotedURL"
        case .newFolder: return "newFolder"
        case .newSpace: return "newWorkspace"
        case .editSpace: return "renameSpace"
        case .deleteSpace: return "deleteWorkspace"
        case .nextSpace: return "nextWorkspace"
        case .previousSpace: return "previousWorkspace"
        case .toggleSidebar: return "toggleSidebar"
        case .toggleToolbar: return "toggleToolbar"
        case .focusAddress: return "openLocation"
        case .openSettings: return "settingsAction"
        case .find: return "findPage"
        case .findNext: return "findNext"
        case .findPrevious: return "findPrevious"
        case .zoomIn: return "zoomIn"
        case .zoomOut: return "zoomOut"
        case .zoomReset: return "zoomReset"
        case .askPage: return "askPage"
        case .summarizePage: return "summarizePage"
        case .tidyTabs: return "tidyTabs"
        case .undoTidyTabs: return "undoTidyTabs"
        case .tidyTitles: return "tidyTitles"
        case .undoTidyTitles: return "undoTidyTitles"
        case .splitRight: return "splitRight"
        case .splitLeft: return "splitLeft"
        case .splitAbove: return "splitAbove"
        case .splitBelow: return "splitBelow"
        case .separateSplit: return "separateSplit"
        case .removeFromSplit: return "removeFromSplit"
        case .focusNextPane: return "nextPane"
        case .focusPreviousPane: return "previousPane"
        case .toggleSplitExpansion: return "toggleSplitExpansion"
        case .selectNextTab: return "nextTab"
        case .selectPreviousTab: return "previousTab"
        case .openLibrary(let section):
            switch section {
            case .media: return "mediaLibrary"
            case .downloads: return "downloads"
            case .spaces: return "library"
            case .boosts: return "boostLibrary"
            case .archive: return "archive"
            case .history: return "history"
            }
        case .pageTool(let tool):
            switch tool {
            case .printPage: return "printPage"
            case .savePDF: return "savePDF"
            case .saveArchive: return "saveArchive"
            case .captureViewport: return "capturePage"
            case .captureLibrary: return "captureLibrary"
            case .renderedSource: return "renderedSource"
            }
        default: return nil
        }
    }
}
