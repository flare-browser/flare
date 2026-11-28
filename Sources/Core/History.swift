import Foundation

// Browsing history and the downloads list. Both are plain logs kept apart from the session so that high-frequency
// writes don't rewrite the tab layout, and neither owns a tab.

/// Case- and diacritic-insensitive matching shared by the Library filters and the command bar.
enum SearchText {
    static func tokens(_ query: String) -> [String] {
        query.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split(whereSeparator: \.isWhitespace).map(String.init)
    }

    /// The characters a match right after counts as the start of a word (the command bar ranks those higher).
    static let wordBreaks = Set(" /.-:_".utf8)

    static func fold(_ text: String) -> String { text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil) }

    /// `fold`, remembered: the command bar folds the same titles and addresses (every tab, command and Archive entry) on each
    /// keystroke. Bounded; the table is emptied when it fills.
    static func foldCached(_ text: String) -> String {
        foldLock.lock(); defer { foldLock.unlock() }
        if let folded = foldTable[text] { return folded }
        if foldTable.count >= 60_000 { foldTable.removeAll(keepingCapacity: true) }
        let folded = fold(text)
        foldTable[text] = folded
        return folded
    }
    private static let foldLock = NSLock()
    nonisolated(unsafe) private static var foldTable: [String: String] = [:]

    /// `matches` for tokens already taken from the query (`tokens`), on fields already folded.
    static func matches(tokens wanted: [String], folded fields: [String]) -> Bool {
        wanted.allSatisfy { token in fields.contains { offset(of: token, in: $0) != nil } }
    }

    /// Where `token` first appears in `field`, as a UTF-8 offset; both are already folded (`fold`, `tokens`). A byte search:
    /// Foundation's `contains` and `range(of:)` compare Character by Character, which was most of the command bar's cost per
    /// keystroke with a long Archive.
    static func offset(of token: String, in field: String) -> Int? {
        if token.isEmpty { return 0 }
        var field = field, token = token
        field.makeContiguousUTF8(); token.makeContiguousUTF8()
        return field.utf8.withContiguousStorageIfAvailable { haystack -> Int? in
            token.utf8.withContiguousStorageIfAvailable { needle -> Int? in
                guard let base = haystack.baseAddress, let wanted = needle.baseAddress, needle.count <= haystack.count,
                      let found = memmem(base, haystack.count, wanted, needle.count) else { return nil }
                return base.distance(to: found.assumingMemoryBound(to: UInt8.self))
            } ?? nil
        } ?? nil
    }

    /// True when every token of `query` appears in at least one of the fields. An empty query matches everything.
    static func matches(_ query: String, in fields: [String]) -> Bool {
        let wanted = tokens(query)
        guard !wanted.isEmpty else { return true }
        let folded = fields.map(fold)
        return wanted.allSatisfy { token in folded.contains { $0.contains(token) } }
    }
}

/// History ownership is independent of a Space or window. Legacy visits retain unknown ownership explicitly.
enum HistoryScope: Hashable, Codable {
    case defaultProfile, profile(UUID), legacy
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        let raw = try c.decode(String.self)
        if raw == "default" { self = .defaultProfile }
        else if raw == "legacy" { self = .legacy }
        else if raw.hasPrefix("profile:"), let id = UUID(uuidString: String(raw.dropFirst(8))) { self = .profile(id) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unknown history owner") }
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .defaultProfile: try c.encode("default")
        case .legacy: try c.encode("legacy")
        case .profile(let id): try c.encode("profile:" + id.uuidString)
        }
    }
}

struct HistoryEntry: Codable, Equatable, Identifiable {
    var id: UUID
    var url: String
    var title: String
    var firstVisit: Date
    var lastVisit: Date
    var visitCount: Int
    var scope = HistoryScope.defaultProfile

    var displayTitle: String { title.isEmpty ? (URL(string: url)?.host ?? url) : title }
}

extension HistoryEntry {
    private enum CodingKeys: String, CodingKey { case id, url, title, firstVisit, lastVisit, visitCount, scope }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        url = try c.decode(String.self, forKey: .url)
        title = try c.decode(String.self, forKey: .title)
        firstVisit = try c.decode(Date.self, forKey: .firstVisit)
        lastVisit = try c.decode(Date.self, forKey: .lastVisit)
        visitCount = try c.decode(Int.self, forKey: .visitCount)
        scope = try c.decodeIfPresent(HistoryScope.self, forKey: .scope) ?? .legacy
    }
}

/// One entry per (profile, address), least recently visited first. Each scope retains its own latest addresses.
struct HistoryLog: VersionedDocument {
    static let fileName = "history.json"
    static let currentVersion = 2
    static let maxEntries = 20_000
    var version = currentVersion
    var entries: [HistoryEntry] = []

    static func addingVisits(_ a: Int, _ b: Int) -> Int {
        let (sum, overflow) = max(1, a).addingReportingOverflow(max(1, b))
        return overflow ? Int.max : sum
    }

    @discardableResult
    mutating func visit(url: String, title: String, at now: Date, scope: HistoryScope = .defaultProfile) -> Bool {
        guard let clean = SessionSanitizer.persistableURL(URL(string: url)) else { return false }
        let title = SessionSanitizer.cleanTitle(title)
        if let i = entries.lastIndex(where: { $0.url == clean && $0.scope == scope }) {
            var entry = entries.remove(at: i)
            entry.lastVisit = now
            entry.visitCount = Self.addingVisits(entry.visitCount, 1)
            if !title.isEmpty { entry.title = title }
            entries.append(entry)
        } else {
            entries.append(HistoryEntry(id: UUID(), url: clean, title: title, firstVisit: now, lastVisit: now, visitCount: 1, scope: scope))
            trim(scope)
        }
        return true
    }

    mutating func trim(_ scope: HistoryScope) {
        var excess = entries.lazy.filter { $0.scope == scope }.count - Self.maxEntries
        guard excess > 0 else { return }
        entries.removeAll { entry in
            guard entry.scope == scope, excess > 0 else { return false }
            excess -= 1
            return true
        }
    }

    @discardableResult
    mutating func setTitle(url: String, title: String, scope: HistoryScope = .defaultProfile) -> Bool {
        let title = SessionSanitizer.cleanTitle(title)
        guard !title.isEmpty, let clean = SessionSanitizer.persistableURL(URL(string: url)),
              let i = entries.lastIndex(where: { $0.url == clean && $0.scope == scope }), entries[i].title != title else { return false }
        entries[i].title = title
        return true
    }

    @discardableResult
    mutating func remove(_ ids: Set<UUID>, scope: HistoryScope? = nil) -> Int {
        let before = entries.count
        entries.removeAll { ids.contains($0.id) && (scope == nil || $0.scope == scope) }
        return before - entries.count
    }

    func search(_ query: String, scope: HistoryScope? = nil) -> [HistoryEntry] {
        entries.reversed().filter { (scope == nil || $0.scope == scope) && SearchText.matches(query, in: [$0.title, $0.url]) }
    }

    func sanitized() -> HistoryLog {
        var seen = Set<UUID>()
        let valid: [HistoryEntry] = entries.compactMap { entry in
            guard let url = SessionSanitizer.persistableURL(URL(string: entry.url)) else { return nil }
            var id = entry.id
            while !seen.insert(id).inserted { id = UUID() }
            return HistoryEntry(id: id, url: url, title: SessionSanitizer.cleanTitle(entry.title), firstVisit: entry.firstVisit,
                                lastVisit: entry.lastVisit, visitCount: max(1, entry.visitCount), scope: entry.scope)
        }
        return HistoryLog(entries: valid)
    }
}

enum DownloadState: String, Codable, Equatable {
    case inProgress, completed, failed, cancelled
    /// Stopped by the user (or by quitting) with enough saved to continue where it left off.
    case paused

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = DownloadState(rawValue: raw) ?? .failed
    }

    var displayName: String {
        switch self {
        case .inProgress: return "Downloading"
        case .completed: return "Completed"
        case .failed: return "Failed"
        case .cancelled: return "Cancelled"
        case .paused: return "Paused"
        }
    }
}

struct DownloadRecord: Codable, Equatable, Identifiable {
    var id: UUID
    var filename: String
    /// The address it came from, when that was an http(s) URL.
    var sourceURL: String?
    /// Absolute path the file is written to.
    var path: String
    var startedAt: Date
    var finishedAt: Date?
    var state: DownloadState
    /// Why it failed, in the system's words.
    var detail: String?
    /// The name the file arrived with, when Smart Download Names renamed it; Restore puts it back.
    var originalName: String? = nil
}

struct DownloadLog: VersionedDocument {
    static let fileName = "downloads.json"
    static let currentVersion = 1
    static let maxRecords = 1_000

    var version = DownloadLog.currentVersion
    /// Oldest first.
    var records: [DownloadRecord] = []

    static let interruptedDetail = "Flare quit before this download finished."
    static let pausedAtQuitDetail = "Paused when Flare quit. Resume to continue."

    /// Anything still marked in progress when the file is read can't be: the process that owned it is gone.
    func afterRelaunch(now: Date) -> DownloadLog {
        var log = self
        for i in log.records.indices where log.records[i].state == .inProgress {
            log.records[i].state = .failed
            log.records[i].finishedAt = now
            log.records[i].detail = Self.interruptedDetail
        }
        return log
    }

    /// Drops the oldest stopped entries beyond `maxRecords`, never one in `active`. Returns how many it dropped.
    @discardableResult
    static func trim(_ records: inout [DownloadRecord], keeping active: Set<UUID>) -> Int {
        var excess = records.count - maxRecords
        let before = records.count
        records.removeAll { record in
            guard excess > 0, !active.contains(record.id) else { return false }
            excess -= 1
            return true
        }
        return before - records.count
    }

    static func trimmedMessage(_ dropped: Int) -> String {
        "Downloads retains \(maxRecords) recent entries; \(dropped) old entries were removed. Files remain on disk."
    }

    func sanitized() -> DownloadLog {
        var seen = Set<UUID>()
        let valid: [DownloadRecord] = records.compactMap { record in
            guard record.path.hasPrefix("/") else { return nil }
            var id = record.id
            while !seen.insert(id).inserted { id = UUID() }
            var out = record
            out.id = id
            out.filename = SessionSanitizer.cleanTitle(record.filename)
            out.sourceURL = record.sourceURL.flatMap { URL(string: $0) }.flatMap(SessionSanitizer.persistableURL)
            return out
        }
        return DownloadLog(records: valid)
    }
}
