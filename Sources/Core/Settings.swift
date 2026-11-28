import Foundation

/// Where New Document makes a document: each service's own "new" address, opened in a tab with the user's session.
enum DocumentApp: String, Codable, CaseIterable, Equatable {
    case googleDocs, googleSheets, notion, word, coda

    var displayName: String {
        switch self {
        case .googleDocs: return "Google Docs"
        case .googleSheets: return "Google Sheets"
        case .notion: return "Notion"
        case .word: return "Microsoft Word"
        case .coda: return "Coda"
        }
    }

    var newDocumentURL: URL {
        switch self {
        case .googleDocs: return URL(string: "https://docs.new")!
        case .googleSheets: return URL(string: "https://sheets.new")!
        case .notion: return URL(string: "https://notion.new")!
        case .word: return URL(string: "https://word.new")!
        case .coda: return URL(string: "https://coda.new")!
        }
    }
}

enum SearchEngine: String, Codable, CaseIterable, Equatable {
    case duckDuckGo, google, bing, ecosia, brave, yahoo, kagi

    var displayName: String {
        switch self {
        case .duckDuckGo: return "DuckDuckGo"
        case .google: return "Google"
        case .bing: return "Bing"
        case .ecosia: return "Ecosia"
        case .brave: return "Brave Search"
        case .yahoo: return "Yahoo"
        case .kagi: return "Kagi"
        }
    }

    private var queryPrefix: String {
        switch self {
        case .duckDuckGo: return "https://duckduckgo.com/?q="
        case .google: return "https://www.google.com/search?q="
        case .bing: return "https://www.bing.com/search?q="
        case .ecosia: return "https://www.ecosia.org/search?q="
        case .brave: return "https://search.brave.com/search?q="
        case .yahoo: return "https://search.yahoo.com/search?p="
        case .kagi: return "https://kagi.com/search?q="
        }
    }

    /// The engine's OpenSearch suggestion endpoint; each answers `["query", ["suggestion", …], …]`.
    private var suggestionPrefix: String {
        switch self {
        case .duckDuckGo: return "https://duckduckgo.com/ac/?type=list&q="
        case .google: return "https://suggestqueries.google.com/complete/search?client=firefox&q="
        case .bing: return "https://api.bing.com/osjson.aspx?query="
        case .ecosia: return "https://ac.ecosia.org/autocomplete?type=list&q="
        case .brave: return "https://search.brave.com/api/suggest?q="
        case .yahoo: return "https://search.yahoo.com/sugg/os?output=fxjson&command="
        case .kagi: return "https://kagi.com/api/autosuggest?q="
        }
    }

    /// RFC 3986's unreserved characters, ASCII only. `CharacterSet.alphanumerics` also passes non-ASCII letters ("café",
    /// "日本語") through unencoded, and on macOS 13 `URL(string:)` returns nil for them, so such a search did nothing.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func encode(_ query: String) -> String? {
        query.addingPercentEncoding(withAllowedCharacters: unreserved)
    }

    func searchURL(for query: String) -> URL? {
        Self.encode(query).flatMap { URL(string: queryPrefix + $0) }
    }

    func suggestionURL(for query: String) -> URL? {
        Self.encode(query).flatMap { URL(string: suggestionPrefix + $0) }
    }
}

enum Appearance: String, Codable, CaseIterable, Equatable {
    case system, light, dark

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum ChromeTheme: String, Codable, CaseIterable { case aurora, dusk, ocean, forest, sunset, graphite
    var title: String { rawValue.capitalized }
}
enum SidebarFinish: String, Codable, CaseIterable { case glass, gradient, solid
    var title: String { rawValue.capitalized }
}
enum FlareIconStyle: String, Codable, CaseIterable { case sunrise, ocean, monochrome
    var title: String { rawValue.capitalized }
}

/// User preferences. Pure data; applying them is the job of the engine and app layers.
struct AppSettings: Codable, Equatable {
    static let currentVersion = 1
    static let defaultSidebarWidth = 242.0
    static let defaultThemeIntensity = 0.70
    static let zoomRange: ClosedRange<Double> = 0.5...3.0
    static let zoomPresets: [Double] = [0.5, 0.67, 0.75, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    var version = AppSettings.currentVersion
    var searchEngine = SearchEngine.google
    var appearance = Appearance.system
    /// When false, launch archives ordinary tabs instead of reopening them; pinned tabs, favorites and workspaces still come back.
    var restorePreviousSession = true
    /// Page zoom every tab starts at and ⌘0 returns to.
    var defaultZoom = 1.0
    /// Sanitized http(s) address opened by new tabs, or nil for the start page.
    var homepage: String?
    /// Ordinary tabs unused for this long are archived. One setting for every workspace (there are no profiles yet).
    var autoArchive = AutoArchiveInterval.days7
    /// Spaces unused this long have their live pages discarded; the tab rows stay and reload when chosen.
    var spaceSleep = SpaceSleepInterval.never

    var monochromeInterface = false
    var identityCardDesign = 0
    var showFullAddress = false
    var displayName = "Flare Explorer"
    var rememberHistory = true
    var allowExternalApps = true
    var chromeTheme = ChromeTheme.sunset
    var sidebarFinish = SidebarFinish.glass
    var themeIntensity = Self.defaultThemeIntensity
    var useWorkspaceColor = false
    var sidebarWidth = Self.defaultSidebarWidth
    var reduceMotion = false
    var iconStyle = FlareIconStyle.sunrise
    var minimumFontSize = 0.0
    var javaScriptEnabled = true
    var allowPopups = true
    var navigationGestures = true
    var developerTools = false
    /// Developer Mode bar on local development hosts (localhost, 127.0.0.1, *.local).
    var developerModeBar = true
    var openPopupsInBackground = false
    var tidyTabsEnabled = false
    var askPageEnabled = false
    /// Master switch for all local and remote AI models (Ask on Page, Tidy by Topic, Link Summaries, Tidy Titles by Model).
    var aiMasterEnabled = true
    var assistantEndpoint = "http://127.0.0.1:11434"
    var assistantModel = "llama3.2"
    /// Optional protection against accidental ⌘Q. Off uses the standard immediate macOS Quit behavior.
    var warnBeforeQuitting = false
    /// Links opened from other apps appear in a Quick Window instead of a new tab.
    var externalLinksInQuickWindow = true
    /// Leaving a tab with playing video moves the video into Picture in Picture; sites can override it.
    var automaticPictureInPicture = true
    /// A Shift-click on a link previews it in Peek.
    var shiftClickPeek = true
    /// In pinned tabs and Favorites, a click on a link to another site previews it in Peek.
    var peekOutgoingLinks = true
    /// The command bar asks the search engine for suggestions as you type (never in private windows).
    var searchSuggestions = true
    /// Shift-Return in the command bar opens the top result (via DuckDuckGo) instead of a results page.
    var instantLinks = true
    /// Holding Shift over a link shows a short summary of it from the local model.
    var linkSummaries = false
    var autoLinkSummaries = false
    var autoLinkSummarySites = AutoLinkSummarySites.defaultIDs
    var tidyTitlesByModel = false
    /// Pinning a page or making it a Favorite gives it a shorter name (Powerups ▸ Tidy Tab Titles).
    var tidyTabTitles = false
    /// Tidy Tabs groups by topic with the local model (falls back to grouping by website).
    var tidyByTopic = false
    /// What New Document opens.
    var documentApp = DocumentApp.googleDocs
    /// Keyword searches: "yt cats" searches YouTube.
    var siteSearches = SiteSearch.defaults
    /// Folder downloads are saved to; nil is the user's Downloads folder.
    var downloadFolder: String?
    /// Ask for a name and place for every download.
    var askWhereToSave = false
    /// Files with meaningless names ("download.pdf") are named after the page they came from.
    var smartDownloadNames = false
    /// Copy URL with text highlighted copies a link to that text.
    var sharedQuotes = true
    /// Short interface sounds for actions such as copying a link (also needs macOS interface sound effects on).
    var soundEffects = false
    /// A light trackpad tap as tabs are dragged into a new place.
    var reorderHaptics = true
    /// Interface font family for the sidebar; empty is the system font (SF Pro).
    var uiFontFamily = ""
    /// Interface font size in points for the sidebar.
    var uiFontSize = AppSettings.defaultUIFontSize
    static let defaultUIFontSize = 15.0
    /// Websites may read the current Space's colors as CSS variables (--flare-palette-*).
    var shareThemeWithWebsites = false
    /// Site Styles apply to the sites they target; off turns every Site Style off without deleting any.
    var boostsEnabled = true
    /// The top edge of a page can drag the window (useful with the toolbar hidden).
    var dragWindowFromPageTop = true
    /// The toolbar above the page; off gives the page the full height.
    var showToolbar = true
    /// Hovering a collapsed pinned folder previews its pages.
    var folderPreviews = true
    var libraryRecentFiles = true
    var libraryRecentImages = true
    var libraryRecentPDFs = true
    var libraryRecentVideos = true
    var libraryRecentOtherFiles = true
    /// Menu shortcuts the user changed, by menu action name; a binding with no key removes the shortcut.
    var shortcutOverrides: [String: KeyBinding] = [:]
    /// An Option-Command-click on a link opens it in Quick Window.
    var optionCommandClickQuickWindow = true
    /// Unused Quick Windows close after this long; their page goes to the Archive.
    var quickWindowArchive = QuickWindowArchiveInterval.hours12
    /// The system-wide shortcut that opens Quick Window from any app.
    var quickWindowHotKey = QuickWindowHotKey.off

    var effectiveIconStyle: FlareIconStyle { monochromeInterface ? .monochrome : iconStyle }

        /// The saved JSON keys.
    private enum CodingKeys: String, CodingKey {
        case version
        case searchEngine
        case appearance
        case restorePreviousSession
        case defaultZoom
        case homepage
        case autoArchive
        case spaceSleep
        case monochromeInterface
        case identityCardDesign
        case showFullAddress
        case displayName
        case rememberHistory
        case allowExternalApps
        case chromeTheme
        case sidebarFinish
        case themeIntensity
        case useWorkspaceColor
        case sidebarWidth
        case reduceMotion
        case iconStyle
        case minimumFontSize
        case javaScriptEnabled
        case allowPopups
        case navigationGestures
        case developerTools
        case developerModeBar
        case openPopupsInBackground
        case tidyTabsEnabled
        case askPageEnabled
        case aiMasterEnabled
        case assistantEndpoint
        case assistantModel
        case warnBeforeQuitting
        case externalLinksInQuickWindow = "externalLinksInQuickWindow"
        case automaticPictureInPicture
        case shiftClickPeek
        case peekOutgoingLinks
        case searchSuggestions
        case instantLinks
        case linkSummaries
        case autoLinkSummaries
        case autoLinkSummarySites
        case tidyTitlesByModel
        case tidyTabTitles
        case tidyByTopic
        case documentApp
        case siteSearches
        case downloadFolder
        case askWhereToSave
        case smartDownloadNames
        case sharedQuotes
        case soundEffects
        case reorderHaptics
        case uiFontFamily
        case uiFontSize
        case shareThemeWithWebsites
        case boostsEnabled
        case dragWindowFromPageTop
        case showToolbar
        case folderPreviews
        case libraryRecentFiles
        case libraryRecentImages
        case libraryRecentPDFs
        case libraryRecentVideos
        case libraryRecentOtherFiles
        case shortcutOverrides
        case optionCommandClickQuickWindow = "optionCommandClickQuickWindow"
        case quickWindowArchive = "quickWindowArchive"
        case quickWindowHotKey = "quickWindowHotKey"
    }

init() {}

    /// Missing or unrecognised fields fall back to defaults; the version is checked by the store before decoding.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = (try? c.decode(Int.self, forKey: .version)) ?? Self.currentVersion
        searchEngine = (try? c.decode(SearchEngine.self, forKey: .searchEngine)) ?? .google
        appearance = (try? c.decode(Appearance.self, forKey: .appearance)) ?? .system
        restorePreviousSession = (try? c.decode(Bool.self, forKey: .restorePreviousSession)) ?? true
        defaultZoom = (try? c.decode(Double.self, forKey: .defaultZoom)) ?? 1.0
        homepage = try? c.decode(String.self, forKey: .homepage)
        autoArchive = (try? c.decode(AutoArchiveInterval.self, forKey: .autoArchive)) ?? .days7
        spaceSleep = (try? c.decode(SpaceSleepInterval.self, forKey: .spaceSleep)) ?? .never
        monochromeInterface = (try? c.decode(Bool.self, forKey: .monochromeInterface)) ?? false
        identityCardDesign = (try? c.decode(Int.self, forKey: .identityCardDesign)) ?? 0
        showFullAddress = (try? c.decode(Bool.self, forKey: .showFullAddress)) ?? false
        displayName = (try? c.decode(String.self, forKey: .displayName)) ?? "Flare Explorer"
        rememberHistory = (try? c.decode(Bool.self, forKey: .rememberHistory)) ?? true
        allowExternalApps = (try? c.decode(Bool.self, forKey: .allowExternalApps)) ?? true
        chromeTheme = (try? c.decode(ChromeTheme.self, forKey: .chromeTheme)) ?? .sunset
        sidebarFinish = (try? c.decode(SidebarFinish.self, forKey: .sidebarFinish)) ?? .glass
        themeIntensity = (try? c.decode(Double.self, forKey: .themeIntensity)) ?? Self.defaultThemeIntensity
        useWorkspaceColor = (try? c.decode(Bool.self, forKey: .useWorkspaceColor)) ?? false
        sidebarWidth = (try? c.decode(Double.self, forKey: .sidebarWidth)) ?? Self.defaultSidebarWidth
        reduceMotion = (try? c.decode(Bool.self, forKey: .reduceMotion)) ?? false
        iconStyle = (try? c.decode(FlareIconStyle.self, forKey: .iconStyle)) ?? .sunrise
        minimumFontSize = (try? c.decode(Double.self, forKey: .minimumFontSize)) ?? 0
        javaScriptEnabled = (try? c.decode(Bool.self, forKey: .javaScriptEnabled)) ?? true
        allowPopups = (try? c.decode(Bool.self, forKey: .allowPopups)) ?? true
        navigationGestures = (try? c.decode(Bool.self, forKey: .navigationGestures)) ?? true
        developerTools = (try? c.decode(Bool.self, forKey: .developerTools)) ?? false
        developerModeBar = (try? c.decode(Bool.self, forKey: .developerModeBar)) ?? true
        openPopupsInBackground = (try? c.decode(Bool.self, forKey: .openPopupsInBackground)) ?? false
        tidyTabsEnabled = (try? c.decode(Bool.self, forKey: .tidyTabsEnabled)) ?? false
        askPageEnabled = (try? c.decode(Bool.self, forKey: .askPageEnabled)) ?? false
        aiMasterEnabled = (try? c.decode(Bool.self, forKey: .aiMasterEnabled)) ?? true
        assistantEndpoint = (try? c.decode(String.self, forKey: .assistantEndpoint)) ?? "http://127.0.0.1:11434"
        assistantModel = (try? c.decode(String.self, forKey: .assistantModel)) ?? "llama3.2"
        warnBeforeQuitting = (try? c.decode(Bool.self, forKey: .warnBeforeQuitting)) ?? false
        externalLinksInQuickWindow = (try? c.decode(Bool.self, forKey: .externalLinksInQuickWindow)) ?? true
        automaticPictureInPicture = (try? c.decode(Bool.self, forKey: .automaticPictureInPicture)) ?? true
        shiftClickPeek = (try? c.decode(Bool.self, forKey: .shiftClickPeek)) ?? true
        peekOutgoingLinks = (try? c.decode(Bool.self, forKey: .peekOutgoingLinks)) ?? true
        searchSuggestions = (try? c.decode(Bool.self, forKey: .searchSuggestions)) ?? true
        smartDownloadNames = (try? c.decode(Bool.self, forKey: .smartDownloadNames)) ?? false
        instantLinks = (try? c.decode(Bool.self, forKey: .instantLinks)) ?? true
        documentApp = (try? c.decode(DocumentApp.self, forKey: .documentApp)) ?? .googleDocs
        tidyByTopic = (try? c.decode(Bool.self, forKey: .tidyByTopic)) ?? false
        linkSummaries = (try? c.decode(Bool.self, forKey: .linkSummaries)) ?? false
        autoLinkSummaries = (try? c.decode(Bool.self, forKey: .autoLinkSummaries)) ?? false
        autoLinkSummarySites = (try? c.decode([String].self, forKey: .autoLinkSummarySites)) ?? AutoLinkSummarySites.defaultIDs
        tidyTitlesByModel = (try? c.decode(Bool.self, forKey: .tidyTitlesByModel)) ?? false
        tidyTabTitles = (try? c.decode(Bool.self, forKey: .tidyTabTitles)) ?? false
        siteSearches = (try? c.decode([SiteSearch].self, forKey: .siteSearches)) ?? SiteSearch.defaults
        downloadFolder = try? c.decode(String.self, forKey: .downloadFolder)
        askWhereToSave = (try? c.decode(Bool.self, forKey: .askWhereToSave)) ?? false
        sharedQuotes = (try? c.decode(Bool.self, forKey: .sharedQuotes)) ?? true
        soundEffects = (try? c.decode(Bool.self, forKey: .soundEffects)) ?? false
        reorderHaptics = (try? c.decode(Bool.self, forKey: .reorderHaptics)) ?? true
        uiFontFamily = (try? c.decode(String.self, forKey: .uiFontFamily)) ?? ""
        uiFontSize = (try? c.decode(Double.self, forKey: .uiFontSize)) ?? Self.defaultUIFontSize
        shareThemeWithWebsites = (try? c.decode(Bool.self, forKey: .shareThemeWithWebsites)) ?? false
        boostsEnabled = (try? c.decode(Bool.self, forKey: .boostsEnabled)) ?? true
        dragWindowFromPageTop = (try? c.decode(Bool.self, forKey: .dragWindowFromPageTop)) ?? true
        showToolbar = (try? c.decode(Bool.self, forKey: .showToolbar)) ?? true
        libraryRecentFiles = (try? c.decode(Bool.self, forKey: .libraryRecentFiles)) ?? true
        libraryRecentImages = (try? c.decode(Bool.self, forKey: .libraryRecentImages)) ?? true
        libraryRecentPDFs = (try? c.decode(Bool.self, forKey: .libraryRecentPDFs)) ?? true
        libraryRecentVideos = (try? c.decode(Bool.self, forKey: .libraryRecentVideos)) ?? true
        libraryRecentOtherFiles = (try? c.decode(Bool.self, forKey: .libraryRecentOtherFiles)) ?? true
        folderPreviews = (try? c.decode(Bool.self, forKey: .folderPreviews)) ?? true
        shortcutOverrides = (try? c.decode([String: KeyBinding].self, forKey: .shortcutOverrides)) ?? [:]
        optionCommandClickQuickWindow = (try? c.decode(Bool.self, forKey: .optionCommandClickQuickWindow)) ?? true
        quickWindowArchive = (try? c.decode(QuickWindowArchiveInterval.self, forKey: .quickWindowArchive)) ?? .hours12
        quickWindowHotKey = (try? c.decode(QuickWindowHotKey.self, forKey: .quickWindowHotKey)) ?? .off
    }

    func sanitized() -> AppSettings {
        var out = self
        out.version = Self.currentVersion
        out.identityCardDesign = min(5, max(0, identityCardDesign))
        out.defaultZoom = defaultZoom.isFinite ? min(Self.zoomRange.upperBound, max(Self.zoomRange.lowerBound, defaultZoom)) : 1.0
        out.homepage = homepage.flatMap { URL(string: $0) }.flatMap(SessionSanitizer.persistableURL)
        out.displayName = String(displayName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
        if out.displayName.isEmpty { out.displayName = "Flare Explorer" }
        out.themeIntensity = themeIntensity.isFinite ? min(0.85, max(0, themeIntensity)) : Self.defaultThemeIntensity
        out.sidebarWidth = sidebarWidth.isFinite ? SidebarWidthRule.clamped(sidebarWidth) : Self.defaultSidebarWidth
        out.minimumFontSize = minimumFontSize.isFinite ? min(32, max(0, minimumFontSize)) : 0
        out.assistantEndpoint = String(assistantEndpoint.trimmingCharacters(in: .whitespacesAndNewlines).prefix(512))
        out.siteSearches = SiteSearch.sanitized(siteSearches)
        out.autoLinkSummarySites = AutoLinkSummarySites.sanitized(autoLinkSummarySites)
        out.shortcutOverrides = shortcutOverrides.filter { $0.key.count <= 80 && ($0.value.isNone || $0.value.problem == nil) }
        out.downloadFolder = downloadFolder.flatMap { $0.hasPrefix("/") && !$0.contains("\0") ? String($0.prefix(1024)) : nil }
        out.assistantModel = String(assistantModel.trimmingCharacters(in: .whitespacesAndNewlines).prefix(128))
        return out
    }

    var homepageURL: URL? { homepage.flatMap { URL(string: $0) } }
    var downloadFolderURL: URL? { downloadFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } }
}

final class SettingsStore {
    enum LoadResult: Equatable {
        case none
        case loaded(AppSettings)
        /// Malformed or from an unknown version. The file is left untouched until the next save, which preserves it first.
        case unreadable(String)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("settings.json") }
    private var liveFileIsCurrent = false

    init(directory: URL) { self.directory = directory }

    func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .none }
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch { return .unreadable(error.localizedDescription) }
        switch Self.classify(data) {
        case .success(let settings):
            liveFileIsCurrent = true
            return .loaded(settings.sanitized())
        case .failure(let reason):
            return .unreadable(reason.description)
        }
    }

    /// Writes the settings. If the existing file is not a readable current-version file it is copied aside first;
    /// the copy's location is returned. Throws, without writing, if that copy cannot be made.
    @discardableResult
    func save(_ settings: AppSettings) throws -> URL? {
        var preserved: URL?
        if !liveFileIsCurrent, FileManager.default.fileExists(atPath: fileURL.path) {
            if case .failure = Self.classify(try Data(contentsOf: fileURL)) {
                preserved = try StoreFiles.preserve(fileURL, as: "settings.preserved-\(StoreFiles.timestamp()).json")
            }
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try StoreFiles.write(try encoder.encode(settings.sanitized()), to: fileURL)
        liveFileIsCurrent = true
        return preserved
    }

    private static func classify(_ data: Data) -> Result<AppSettings, FailureReason> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(FailureReason("not a JSON object"))
        }
        guard let version = object["version"] as? Int, version == AppSettings.currentVersion else {
            return .failure(FailureReason("unsupported settings version \(object["version"].map { "\($0)" } ?? "(missing)")"))
        }
        do { return .success(try JSONDecoder().decode(AppSettings.self, from: data)) }
        catch { return .failure(FailureReason(error.localizedDescription)) }
    }
}

/// A human-readable reason a stored file could not be used.
struct FailureReason: LocalizedError, Equatable, CustomStringConvertible {
    let description: String
    var errorDescription: String? { description }
    init(_ description: String) { self.description = description }
}
