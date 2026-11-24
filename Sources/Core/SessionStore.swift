import Foundation

enum SessionSanitizer {
    static let maxURLBytes = 8192
    static let maxTitleLength = 256
    static let maxNameLength = 40
    static let maxIconBytes = 32

    /// Returns a URL string that is safe to write to disk, or nil if the URL must not be persisted.
    /// Non-http(s) schemes (javascript:, data:, file:, ...) are dropped and credentials are stripped;
    /// path, query and fragment are kept exactly as given.
    static func persistableURL(_ url: URL?) -> String? {
        guard let url,
              var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = components.scheme?.lowercased(),
              AddressResolver.allowedSchemes.contains(scheme),
              let host = components.host, !host.isEmpty
        else { return nil }
        components.user = nil
        components.password = nil
        guard let string = components.url?.absoluteString, string.utf8.count <= maxURLBytes else { return nil }
        return string
    }

    static func cleanTitle(_ title: String) -> String {
        let scalars = title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
        return String(String.UnicodeScalarView(scalars)).prefix(maxTitleLength).description
    }

    /// A user-visible label: control characters removed, trimmed, capped. nil if nothing is left.
    static func cleanName(_ name: String) -> String? {
        let cleaned = cleanTitle(name).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return nil }
        return String(cleaned.prefix(maxNameLength))
    }

    /// A workspace icon is exactly one grapheme (normally an emoji). Anything else is dropped.
    static func cleanIcon(_ icon: String?) -> String? {
        guard let icon else { return nil }
        let trimmed = icon.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count == 1, trimmed.utf8.count <= maxIconBytes,
              trimmed.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return trimmed
    }
}

/// The pre-workspace session format (version 1): one flat tab list. Read only, to migrate it; never written.
struct LegacySessionV1: Decodable {
    struct Tab: Decodable {
        var id: UUID
        var url: String?
        var title: String
    }
    var version: Int
    var selectedTabID: UUID?
    var tabs: [Tab]

    /// Everything becomes the default workspace. A tab whose ID repeats keeps its page under a fresh ID; the selection
    /// stays on the first holder of its ID. URLs that are not persistable http(s) pages are dropped from the tab (the
    /// untouched original is kept as a backup).
    func migrated(now: Date = Date()) -> BrowserModel {
        var seen = Set<UUID>()
        var tabs: [TabRecord] = []
        for tab in self.tabs {
            var id = tab.id
            while !seen.insert(id).inserted { id = UUID() }
            tabs.append(TabRecord(id: id, url: tab.url.flatMap { URL(string: $0) }.flatMap(SessionSanitizer.persistableURL),
                                  title: SessionSanitizer.cleanTitle(tab.title), lastActiveAt: now))
        }
        var model = BrowserModel.fresh()
        model.workspaces[0].tabs = tabs
        model.workspaces[0].selectedID = selectedTabID.flatMap { id in tabs.contains { $0.id == id } ? id : nil } ?? tabs.first?.id
        return model.sanitized()
    }
}

/// The workspace session format (version 2): a flat pinned list per workspace and no archive. Read only, to migrate it.
struct LegacySessionV2: Decodable {
    struct Space: Decodable {
        var id: UUID
        var name: String
        var icon: String?
        var color: WorkspaceColor
        var selectedID: UUID?
        var pinned: [SavedPage]
        var tabs: [LegacySessionV1.Tab]
    }
    var version: Int
    var selectedWorkspaceID: UUID
    var workspaces: [Space]
    var favorites: [SavedPage]

    /// Pins become top-level pages in their saved order; tabs keep their order and start their inactivity clock at `now`
    /// (v2 recorded no activity, so nothing is archived the moment the upgrade happens). Nothing else changes.
    func migrated(now: Date = Date()) -> BrowserModel {
        let spaces = workspaces.map { ws in
            Workspace(id: ws.id, name: ws.name, icon: ws.icon, color: ws.color, selectedID: ws.selectedID,
                      pinTree: ws.pinned.map(PinNode.page),
                      tabs: ws.tabs.map { TabRecord(id: $0.id, url: $0.url, title: $0.title, lastActiveAt: now) })
        }
        return BrowserModel(selectedWorkspaceID: selectedWorkspaceID, workspaces: spaces, favorites: favorites).sanitized()
    }
}

/// The version 3 format: workspaces with pinned trees and an archive, but one global favorite list. Read only, to migrate it.
/// `Workspace` decodes without a `favorites` key, so these workspaces arrive with none; the global list is then seeded
/// into every workspace (rule in `BrowserModel+Favorites.swift`). Nothing else changes.
struct LegacySessionV3: Decodable {
    var version: Int
    var selectedWorkspaceID: UUID
    var workspaces: [Workspace]
    var favorites: [SavedPage]
    var archive: [ArchivedTab]

    func migrated() -> BrowserModel {
        var spaces = workspaces
        var selected = selectedWorkspaceID
        if spaces.isEmpty { spaces = BrowserModel.fresh().workspaces; selected = spaces[0].id }
        return BrowserModel(selectedWorkspaceID: selected, workspaces: spaces, favorites: favorites, archive: archive).sanitized()
    }
}

final class SessionStore {
    /// File signature after our last successful write; nil forces the preserve check on the next save.
    private var lastWritten: StoreFiles.Signature?
    enum LoadResult: Equatable {
        case none
        case restored(BrowserModel)
        /// A valid older-format file, converted in memory. Nothing is written until the next `save`, which backs it up first.
        case migrated(BrowserModel, fromVersion: Int)
        /// Malformed or from an unknown version. The file is left untouched until the next save, which preserves it first.
        case unreadable(String)
    }

    struct SaveReport: Equatable {
        /// Where the previous file's bytes were kept, if this save replaced a file that was not already current.
        var preservedOriginal: URL?
    }

    static let v1BackupName = "session.v1.backup.json"
    static let v2BackupName = "session.v2.backup.json"
    static let v3BackupName = "session.v3.backup.json"

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent("session.json") }

    init(directory: URL) { self.directory = directory }

    private enum Format {
        case current(BrowserModel)
        case v1(LegacySessionV1)
        case v2(LegacySessionV2)
        case v3(LegacySessionV3)
        case unreadable(String)
    }

    private static func classify(_ data: Data) -> Format {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .unreadable("not a JSON object")
        }
        switch object["version"] as? Int {
        case BrowserModel.currentVersion:
            do { return .current(try FlareJSON.decoder().decode(BrowserModel.self, from: data).sanitized()) }
            catch { return .unreadable("invalid version \(BrowserModel.currentVersion) data: \(error.localizedDescription)") }
        case 3:
            do { return .v3(try FlareJSON.decoder().decode(LegacySessionV3.self, from: data)) }
            catch { return .unreadable("invalid version 3 data: \(error.localizedDescription)") }
        case 2:
            do { return .v2(try JSONDecoder().decode(LegacySessionV2.self, from: data)) }
            catch { return .unreadable("invalid version 2 data: \(error.localizedDescription)") }
        case 1:
            do { return .v1(try JSONDecoder().decode(LegacySessionV1.self, from: data)) }
            catch { return .unreadable("invalid version 1 data: \(error.localizedDescription)") }
        default:
            return .unreadable("unsupported session version \(object["version"].map { "\($0)" } ?? "(missing)")")
        }
    }

    func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .none }
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch { return .unreadable(error.localizedDescription) }
        switch Self.classify(data) {
        case .current(let model):
            return .restored(model)
        case .v1(let legacy):
            return .migrated(legacy.migrated(), fromVersion: 1)
        case .v2(let legacy):
            return .migrated(legacy.migrated(), fromVersion: 2)
        case .v3(let legacy):
            return .migrated(legacy.migrated(), fromVersion: 3)
        case .unreadable(let reason):
            return .unreadable(reason)
        }
    }

    /// Writes the model. A file that is not already a readable current-format session is copied aside first
    /// (`session.v1.backup.json` / `session.v2.backup.json` / `session.v3.backup.json` for those versions, `session.preserved-<time>.json`
    /// otherwise); if that copy cannot be made, nothing is written and the error is thrown.
    @discardableResult
    func save(_ model: BrowserModel) throws -> SaveReport {
        var report = SaveReport()
        // The preserve check runs once; later saves skip it while the file still matches what we last wrote.
        if FileManager.default.fileExists(atPath: fileURL.path), StoreFiles.signature(of: fileURL) != lastWritten {
            lastWritten = nil
            let existingBytes = try Data(contentsOf: fileURL)
            switch Self.classify(existingBytes) {
            case .current:
                if let raw = try? FlareJSON.decoder().decode(BrowserModel.self, from: existingBytes),
                   !FlareJSON.sameFacts(existingBytes, try FlareJSON.encoder().encode(raw.sanitized())) {
                    report.preservedOriginal = try StoreFiles.preserve(fileURL, as: "session.preserved-\(StoreFiles.timestamp()).json")
                }
            case .v1: report.preservedOriginal = try StoreFiles.preserve(fileURL, as: Self.v1BackupName)
            case .v2: report.preservedOriginal = try StoreFiles.preserve(fileURL, as: Self.v2BackupName)
            case .v3: report.preservedOriginal = try StoreFiles.preserve(fileURL, as: Self.v3BackupName)
            case .unreadable: report.preservedOriginal = try StoreFiles.preserve(fileURL, as: "session.preserved-\(StoreFiles.timestamp()).json")
            }
        }
        lastWritten = nil
        try StoreFiles.write(try FlareJSON.encoder().encode(model.sanitized()), to: fileURL)
        lastWritten = StoreFiles.signature(of: fileURL)
        return report
    }
}
