import Foundation

/// An optional symbol a workspace shows in the sidebar, library and menus. It is metadata beside `Workspace.icon`:
/// choosing a glyph never rewrites the saved letter, so clearing it returns to the letter (or the name's initial).
///
/// The set is closed. Each case persists as its own name and maps to a fixed system symbol, so no stored string is ever
/// handed to the symbol loader. A name this build does not know (a hand-edited or newer file) decodes as absent.
enum WorkspaceGlyph: String, Codable, CaseIterable, Equatable, Hashable {
    case home, work, build, code, terminal, study, read, school, shop, game, music, camera, design, nature, heart, star
    case bolt, globe, flame, cloud, moon, sun, travel, news, mail, notes, chart, idea

    var symbol: String {
        switch self {
        case .home: return "house"
        case .work: return "briefcase"
        case .build: return "hammer"
        case .code: return "laptopcomputer"
        case .terminal: return "terminal"
        case .study: return "graduationcap"
        case .read: return "book"
        case .school: return "pencil.and.ruler"
        case .shop: return "cart"
        case .game: return "gamecontroller"
        case .music: return "music.note"
        case .camera: return "camera"
        case .design: return "paintbrush"
        case .nature: return "leaf"
        case .heart: return "heart"
        case .star: return "star"
        case .bolt: return "bolt"
        case .globe: return "globe"
        case .flame: return "flame"
        case .cloud: return "cloud"
        case .moon: return "moon"
        case .sun: return "sun.max"
        case .travel: return "airplane"
        case .news: return "newspaper"
        case .mail: return "envelope"
        case .notes: return "doc.text"
        case .chart: return "chart.bar"
        case .idea: return "lightbulb"
        }
    }

    /// The accessible name and menu title.
    var title: String {
        switch self {
        case .home: return "Home"
        case .work: return "Work"
        case .build: return "Build"
        case .code: return "Code"
        case .terminal: return "Terminal"
        case .study: return "Study"
        case .read: return "Reading"
        case .school: return "School"
        case .shop: return "Shopping"
        case .game: return "Games"
        case .music: return "Music"
        case .camera: return "Photos"
        case .design: return "Design"
        case .nature: return "Nature"
        case .heart: return "Favorites"
        case .star: return "Starred"
        case .bolt: return "Energy"
        case .globe: return "Web"
        case .flame: return "Trending"
        case .cloud: return "Cloud"
        case .moon: return "Night"
        case .sun: return "Day"
        case .travel: return "Travel"
        case .news: return "News"
        case .mail: return "Mail"
        case .notes: return "Notes"
        case .chart: return "Data"
        case .idea: return "Ideas"
        }
    }

    /// Reads a stored value; anything unrecognised is nil (no glyph) rather than a decoding failure, so one bad
    /// field cannot make the whole session unreadable.
    init?(stored raw: String?) {
        guard let raw, let glyph = WorkspaceGlyph(rawValue: raw) else { return nil }
        self = glyph
    }
}

extension BrowserModel {
    /// Sets or clears one workspace's glyph. The letter icon, name, color and theme are untouched.
    mutating func setWorkspaceGlyph(_ id: UUID, to glyph: WorkspaceGlyph?) throws {
        guard let i = index(of: id) else { throw ModelError.unknownWorkspace }
        workspaces[i].glyph = glyph
    }
}

/// The icons offered in a pinned tab's or Favorite's icon menu. Each is one emoji that `SessionSanitizer.cleanIcon`
/// accepts; "Other…" in the menu still takes any one emoji, and "Use Site Icon" clears the choice.
enum TabIconChoice {
    static let common: [String] = ["⭐️", "🔖", "📌", "💼", "📚", "🛒", "🎵", "🎬", "💬", "📧", "🧪", "🛠️", "🏠", "💡", "🔥", "❤️"]
    /// The choices that would be stored as given (anything `cleanIcon` rejects is left out).
    static var valid: [String] { common.filter { SessionSanitizer.cleanIcon($0) == $0 } }
}
