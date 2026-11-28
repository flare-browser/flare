import Foundation

/// Read-only UI facts. Keep archive data and other Spaces' page addresses out
/// of sidebar updates. The shared BrowserModel remains the only layout owner.
struct ChromiumSidebarLayout: Codable, Equatable {
    struct Space: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var badge: String
        var glyph: WorkspaceGlyph?
        /// nil is Default.
        var profile: UUID? = nil
        /// The Space's own emoji (any one grapheme), as saved; nil when it has none. The Space dots draw it, else the badge.
        var icon: String? = nil
        /// The first colour of the Space's own theme (`#RRGGBB`); the switcher's disc wears it. nil when the Space has no theme.
        var tint: String? = nil
    }
    var workspace: Workspace
    var profiles: [ChromiumProfiles.Profile] = []
    /// The profile of the window showing this sidebar; nil is Default.
    var windowProfile: UUID? = nil
    var spaces: [Space]
    var canReopen:Bool
    var canUndoTidy = false
    var canUndoTitles = false
    /// The selected page is in a split, and that split shows only its focused pane.
    var hasSplit = false
    var splitExpanded = false
    /// The Space's tabs that are already panes of a split.
    var splitTabs: [UUID] = []
    /// Each split of the current Space as its member page records in pane order (the split pill). Filled by the
    /// owner's sidebar reply; empty until then.
    var splitGroups: [[UUID]] = []
    /// Display strings for the "+" menu's shortcut hints (such as "⌘T"), from the effective menu shortcuts. Keys: `newTab`,
    /// `newSplit`, `newSpace`, `newFolder`, `newBoost`; a missing key means no shortcut.
    var shortcutHints: [String: String] = [:]
    /// Two to four chosen tabs, none already in a split, can open side by side (WebKit's `canSplitMultiSelection`).
    func canSplit(_ ids: [UUID]) -> Bool {
        (2...SplitDocument.maxPanes).contains(ids.count) && Set(ids).count == ids.count
            && ids.allSatisfy { workspace.selectableIDs.contains($0) && !splitTabs.contains($0) }
    }
    var neighbors:[ChromiumSpacePreview]
    /// The pages each other Space lists when the pointer rests on its button (capped; see `ChromiumSpaceHover`).
    var hovers:[ChromiumSpaceHover] = []
    /// Another Space shares this Space's profile, so its pages can join a split here (command bar: "split").
    var offersCrossSpaceSplit: Bool {
        let profile = spaces.first { $0.id == workspace.id }?.profile
        return spaces.contains { $0.id != workspace.id && $0.profile == profile }
    }
    /// What the window draws, as in the WebKit app: the Space's own theme, else the theme it inherits from the
    /// settings; nil (the plain window background) in Monochrome.
    var effectiveTheme: WorkspaceTheme? = nil
    /// Settings the view reads, as stored in Flare's settings (`AppSettings`); the owner stays the only writer.
    var toolbarVisible = true
    /// Settings ▸ Advanced ▸ Developer Mode bar; nil (older snapshots) counts as on.
    var developerModeBar: Bool? = nil
    /// Full screen: the top strip hides until the pointer reaches the top edge. nil (not sent) keeps it shown.
    var fullScreenStripAutoHides: Bool? = nil
    var folderPreviews = true
    var soundEffects = false
    var reorderHaptics = true
    var uiFontFamily = ""
    var uiFontSize = AppSettings.defaultUIFontSize
    /// Instant Links (Shift-Return in the command bar) is on.
    var instantLinks = true
    /// Tidy Tabs groups by topic with the local model (and by website when it is unavailable).
    var tidyByTopic = false
    /// The Tidy Powerup is on: the sidebar offers Tidy and Undo Tidy only then.
    var tidyEnabled = false
    /// The saved sidebar width, in points.
    var sidebarWidth = AppSettings.defaultSidebarWidth
    /// Ask on Page is on, so the find bar offers to carry its text there.
    var askPage = false
    mutating func apply(_ settings: AppSettings) {
        sidebarWidth = settings.sidebarWidth
        uiFontFamily = settings.uiFontFamily; uiFontSize = settings.uiFontSize
        SidebarMetrics.fontFamily = uiFontFamily; SidebarMetrics.fontSize = CGFloat(uiFontSize)
        developerModeBar = settings.developerModeBar
        toolbarVisible = settings.showToolbar; folderPreviews = settings.folderPreviews
        soundEffects = settings.soundEffects; reorderHaptics = settings.reorderHaptics; instantLinks = settings.instantLinks; tidyByTopic = settings.tidyByTopic; tidyEnabled = settings.tidyTabsEnabled; askPage = settings.askPageEnabled
    }
    init(model: BrowserModel) {
        workspace = model.currentWorkspace
        canReopen = model.reopenable != nil
        neighbors = model.workspaces.enumerated().filter { $0.offset != model.currentIndex && abs($0.offset-model.currentIndex) == 1 }.map { ChromiumSpacePreview($0.element) }
        hovers = model.workspaces.enumerated().filter { $0.offset != model.currentIndex }.map { ChromiumSpaceHover($0.element) }
        spaces = model.workspaces.map { Space(id:$0.id,name:$0.name,badge:$0.plainBadge,glyph:$0.glyph,icon:$0.icon,tint:$0.theme?.points.first?.hex) }
    }
}

/// The pages a hovered collapsed pinned folder previews, as in the WebKit app's `FolderPreview`: shown for a collapsed
/// folder with pages when the setting is on; the first `limit` pages and a count of the rest.
struct ChromiumFolderPreview: Equatable {
    static let limit = 12
    /// How long the pointer rests on the folder before the preview opens.
    static let delay: UInt64 = 600_000_000
    var pages: [SavedPage]
    var more: Int
    init?(_ folder: PinFolder, enabled: Bool) {
        let all = folder.children.pages
        guard enabled, folder.collapsed, !all.isEmpty else { return nil }
        pages = Array(all.prefix(Self.limit)); more = all.count - pages.count
    }
}

/// The pages a Space's button lists when the pointer rests on it (like the folder preview): favorites, pinned pages
/// and tabs in sidebar order, the first `limit` of them and a count of the rest. Display facts only, no addresses.
struct ChromiumSpaceHover: Codable, Equatable, Identifiable {
    static let limit = 12
    /// How long the pointer rests on the button before the preview opens.
    static let delay: UInt64 = 500_000_000
    var id: UUID
    var name: String
    var rows: [ChromiumSpacePreview.Row]
    var more: Int
    init(_ workspace: Workspace) {
        let preview = ChromiumSpacePreview(workspace)
        let all = preview.favorites + preview.pins.filter { !$0.folder } + preview.tabs
        id = workspace.id; name = workspace.name
        rows = Array(all.prefix(Self.limit)); more = all.count - rows.count
    }
}

/// Inactive swipe pages contain display facts only: no navigation URLs, archive
/// entries or actions. They cannot create browser views while following a finger.
struct ChromiumSpacePreview: Codable, Equatable, Identifiable {
    struct Row: Codable, Equatable, Identifiable {
        var id:UUID
        var title:String
        var host:String?
        /// The page's origin (scheme, host, port), the key its site icon is stored under. Never the page address.
        var origin:String? = nil
        var icon:String?
        var depth:Int
        var folder:Bool
        var collapsed:Bool
    }
    var id:UUID
    var name:String
    var badge:String
    var glyph:WorkspaceGlyph?
    var selected:UUID?
    var theme:WorkspaceTheme?
    var favorites:[Row]
    var pins:[Row]
    var tabs:[Row]

    init(_ workspace:Workspace) {
        id = workspace.id; name = workspace.name; badge = workspace.plainBadge; glyph = workspace.glyph
        selected = workspace.selectedID; theme = workspace.theme
        func saved(_ page:SavedPage, depth:Int = 0) -> Row {
            Row(id:page.id,title:page.displayTitle,host:URL(string:page.url)?.host,origin:Self.origin(page.url),icon:page.customIcon,depth:depth,folder:false,collapsed:false)
        }
        favorites = workspace.favorites.map { saved($0) }
        pins = workspace.pinTree.rows().map { row in
            switch row.node {
            case .page(let page): return saved(page,depth:row.depth)
            case .folder(let folder): return Row(id:folder.id,title:folder.name,depth:row.depth,folder:true,collapsed:folder.collapsed)
            }
        }
        tabs = workspace.tabs.map { Row(id:$0.id,title:$0.title.isEmpty ? (URL(string:$0.url ?? "")?.host ?? "New Tab") : $0.title,host:URL(string:$0.url ?? "")?.host,origin:Self.origin($0.url),depth:0,folder:false,collapsed:false) }
    }
    /// What a preview keeps of an address so the site's icon can be found: its origin, without path, query or fragment.
    static func origin(_ address: String?) -> String? {
        address.flatMap { URL(string: $0) }.flatMap { WebOrigin(url: $0) }?.description
    }
}
