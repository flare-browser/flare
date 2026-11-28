import Foundation
import SQLite3

/// Reads another browser's files on this Mac (read-only; databases are copied first because the browser keeps them
/// locked) and adds what they hold to Flare: Spaces for its bookmarks, and its history. Nothing is ever
/// written back, and passwords, cookies and extensions are not read.
enum BrowserImporter {
    struct Preview: Equatable, Sendable {
        var source: ImportSource
        var spaces: [ImportedSpace]
        var history: [ImportedVisit]
        var problems: [String]
        var label: String? = nil
        var isEmpty: Bool { spaces.allSatisfy { $0.pageCount == 0 } && history.isEmpty }
    }

    static let historyLimit = 5_000

    /// The sources that have readable files on this Mac.
    static func available(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [ImportSource] {
        ImportSource.allCases.filter { !BrowserImportProfiles.discover($0, home: home).isEmpty }
    }

    static func preview(_ source: ImportSource, home: URL = FileManager.default.homeDirectoryForCurrentUser, includeHistory: Bool = true) -> Preview {
        guard let profile = BrowserImportProfiles.discover(source, home: home).first else {
            return Preview(source: source, spaces: [], history: [], problems: ["No readable browser profile was found."])
        }
        return preview(profile, includeHistory: includeHistory)
    }

    static func preview(_ profile: BrowserImportProfile, includeHistory: Bool = true) -> Preview {
        let source = profile.source
        let files = (structure: profile.structure, history: profile.history)
        var problems: [String] = []
        var spaces: [ImportedSpace] = []
        if let structure = files.structure, FileManager.default.fileExists(atPath: structure.path) {
            switch source {
            case .firefox, .zen:
                switch firefoxBookmarks(structure) {
                case .success(let nodes): if !nodes.isEmpty { spaces = [ImportedSpace(name: "\(source.displayName) Bookmarks", pinned: nodes)] }
                case .failure(let reason): problems.append(reason.description)
                }
            default:
                do {
                    let data = try BookmarkFile.read(structure)
                    switch source {
                    case .arc:
                        switch ArcSidebar.parse(data) {
                        case .success(let parsed): spaces = parsed.filter { $0.pageCount > 0 }
                        case .failure(let reason): problems.append(reason.description)
                        }
                    case .safari:
                        switch SafariBookmarks.parse(data) {
                        case .success(let nodes): if !nodes.isEmpty { spaces = [ImportedSpace(name: "Safari Bookmarks", pinned: nodes)] }
                        case .failure(let reason): problems.append(reason.description)
                        }
                    default:
                        switch ChromiumBookmarks.parse(data) {
                        case .success(let nodes): if !nodes.isEmpty { spaces = [ImportedSpace(name: "\(source.displayName) Bookmarks", pinned: nodes)] }
                        case .failure(let reason): problems.append(reason.description)
                        }
                    }
                } catch {
                    problems.append(permissionHint(source, error))
                }
            }
        } else if BrowserImportProfiles.folderUnreadable(profile.directory) {
            // macOS hides these files from apps without Full Disk Access; say so instead of showing an empty browser.
            problems.append("macOS didn’t let Flare see \(source.displayName)’s bookmarks or history. \(accessHint)")
        }
        var history: [ImportedVisit] = []
        if includeHistory, let file = files.history, FileManager.default.fileExists(atPath: file.path) {
            switch readHistory(source, file) {
            case .success(let visits):
                history = visits
                if visits.count == historyLimit { problems.append("History is limited to the most recent \(historyLimit) entries.") }
            case .failure(let reason): problems.append(reason.description)
            }
        }
        return Preview(source: source, spaces: spaces, history: history, problems: problems, label: "\(source.displayName) — \(profile.name)")
    }

    static func previewFile(_ file: URL) -> Preview {
        do {
            let data = try BookmarkFile.read(file)
            switch BookmarkFile.parse(data, name: file.deletingPathExtension().lastPathComponent) {
            case .success(let spaces):
                return Preview(source: .chrome, spaces: spaces, history: [], problems: [], label: file.lastPathComponent)
            case .failure(let reason):
                return Preview(source: .chrome, spaces: [], history: [], problems: [reason.description], label: file.lastPathComponent)
            }
        } catch {
            return Preview(source: .chrome, spaces: [], history: [], problems: [error.localizedDescription], label: file.lastPathComponent)
        }
    }

    /// One row of the "Detected on this Mac" list: what ImportSource has readable, counted without reading history.
    struct Detected: Equatable, Sendable, Identifiable {
        var source: ImportSource
        var profiles: Int
        var bookmarks: Int
        /// A reason the browser is listed but empty (for example Safari without Full Disk Access).
        var note: String?
        var id: String { source.rawValue }
        var detail: String {
            if let note { return note }
            let profileText = profiles == 1 ? "1 profile" : "\(profiles) profiles"
            return "\(profileText) · \(bookmarks) \(bookmarks == 1 ? "bookmark" : "bookmarks")"
        }
    }

    static func detected(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> [Detected] {
        ImportSource.allCases.compactMap { source in
            let profiles = BrowserImportProfiles.discover(source, home: home)
            guard !profiles.isEmpty else { return nil }
            var row = Detected(source: source, profiles: profiles.count, bookmarks: 0)
            for profile in profiles {
                let preview = preview(profile, includeHistory: false)
                row.bookmarks += preview.spaces.reduce(0) { $0 + $1.pageCount }
                if row.note == nil, preview.spaces.isEmpty, let problem = preview.problems.first, problem.contains(accessHint) { row.note = accessNote }
            }
            return row
        }
    }

    static let accessNote = "Needs Full Disk Access"
    static let accessHint = "Allow Flare in System Settings ▸ Privacy & Security ▸ Full Disk Access, then try again."

    static func isPermissionError(_ error: Error) -> Bool {
        let ns = error as NSError
        if ns.domain == NSCocoaErrorDomain {
            if ns.code == NSFileReadNoPermissionError || ns.code == NSFileWriteNoPermissionError { return true }
        }
        var current: NSError? = ns
        while let candidate = current {
            if candidate.domain == NSPOSIXErrorDomain {
                let code = Int32(candidate.code)
                if code == EPERM || code == EACCES { return true }
            }
            current = candidate.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    private static func permissionHint(_ source: ImportSource, _ error: Error) -> String {
        isPermissionError(error) ? "macOS didn’t let Flare read \(source.displayName)’s bookmarks. \(accessHint)"
            : "Couldn’t read \(source.displayName)’s files: \(error.localizedDescription)"
    }

    // MARK: SQLite

    /// SQLite's backup API obtains a consistent read-only snapshot, including committed WAL pages.
    /// Copying a live database and WAL separately can mix different transactions.
    static func rows(_ file: URL, query: String, columns: Int) -> Result<[[String?]], FailureReason> {
        var source: OpaquePointer?
        let opened = sqlite3_open_v2(file.path, &source, SQLITE_OPEN_READONLY, nil)
        defer { if let source { sqlite3_close(source) } }
        guard opened == SQLITE_OK, let source else {
            return .failure(FailureReason("Couldn’t open \(file.lastPathComponent) read-only. Close the source browser and try again. \(accessHint)"))
        }
        sqlite3_busy_timeout(source, 1_000)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("flare-import-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        do { try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
        catch { return .failure(FailureReason("Couldn’t create the import snapshot: \(error.localizedDescription)")) }
        var destination: OpaquePointer?
        let result = sqlite3_open_v2(scratch.appendingPathComponent("snapshot.sqlite").path, &destination, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        defer { if let destination { sqlite3_close(destination) } }
        guard result == SQLITE_OK, let db = destination, let backup = sqlite3_backup_init(db, "main", source, "main") else {
            return .failure(FailureReason("Couldn’t create a consistent snapshot of \(file.lastPathComponent)."))
        }
        var pageSize: OpaquePointer?
        var maximumPages: Int32 = 8_192 // Conservative until the database reports its actual page size.
        if sqlite3_prepare_v2(source, "PRAGMA page_size", -1, &pageSize, nil) == SQLITE_OK,
           sqlite3_step(pageSize) == SQLITE_ROW {
            maximumPages = Int32(512 * 1024 * 1024 / max(512, sqlite3_column_int(pageSize, 0)))
        }
        sqlite3_finalize(pageSize)
        let deadline = Date().addingTimeInterval(10)
        var step: Int32
        repeat {
            step = sqlite3_backup_step(backup, 256)
            if step == SQLITE_BUSY || step == SQLITE_LOCKED { Thread.sleep(forTimeInterval: 0.02) }
            if sqlite3_backup_pagecount(backup) > maximumPages { break }
        } while [SQLITE_OK, SQLITE_BUSY, SQLITE_LOCKED].contains(step) && Date() < deadline
        let finished = sqlite3_backup_finish(backup)
        guard step == SQLITE_DONE && finished == SQLITE_OK else {
            return .failure(FailureReason("Couldn’t finish the browser database snapshot within its size or time limit. Close the source browser and try again."))
        }
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &statement, nil) == SQLITE_OK, let statement else {
            return .failure(FailureReason("\(file.lastPathComponent) isn’t in the expected format (\(String(cString: sqlite3_errmsg(db))))."))
        }
        defer { sqlite3_finalize(statement) }
        guard sqlite3_column_count(statement) == Int32(columns) else { return .failure(FailureReason("Unexpected browser database columns.")) }
        var out: [[String?]] = []
        var status = sqlite3_step(statement)
        while status == SQLITE_ROW {
            guard out.count < BookmarkFile.maxNodes else { return .failure(FailureReason("The browser database has too many entries.")) }
            out.append((0..<Int32(columns)).map { index in sqlite3_column_text(statement, index).map { String(cString: $0) } })
            status = sqlite3_step(statement)
        }
        guard status == SQLITE_DONE else {
            return .failure(FailureReason("Couldn’t finish reading \(file.lastPathComponent): \(String(cString: sqlite3_errmsg(db)))."))
        }
        return .success(out)
    }

    static func readHistory(_ source: ImportSource, _ file: URL) -> Result<[ImportedVisit], FailureReason> {
        let limit = historyLimit
        let query: String
        let date: (Double) -> Date
        switch source {
        case .safari:
            query = "SELECT i.url, v.title, MAX(v.visit_time), i.visit_count FROM history_items i JOIN history_visits v ON v.history_item = i.id GROUP BY i.id ORDER BY MAX(v.visit_time) DESC LIMIT \(limit)"
            date = { Date(timeIntervalSinceReferenceDate: $0) }
        case .firefox, .zen:
            query = "SELECT url, title, last_visit_date, visit_count FROM moz_places WHERE last_visit_date IS NOT NULL ORDER BY last_visit_date DESC LIMIT \(limit)"
            date = { Date(timeIntervalSince1970: $0 / 1_000_000) }
        default:
            // Chromium: microseconds since 1601-01-01.
            query = "SELECT url, title, last_visit_time, visit_count FROM urls WHERE hidden = 0 ORDER BY last_visit_time DESC LIMIT \(limit)"
            date = { Date(timeIntervalSince1970: $0 / 1_000_000 - 11_644_473_600) }
        }
        return rows(file, query: query, columns: 4).map { rows in
            rows.compactMap { row in
                guard let url = row[0], let time = row[2].flatMap(Double.init) else { return nil }
                return ImportedVisit(url: url, title: row[1] ?? "", lastVisit: date(time), visitCount: row[3].flatMap(Int.init) ?? 1)
            }
        }
    }

    /// Firefox keeps bookmarks in places.sqlite: a tree of moz_bookmarks rows (type 1 page, 2 folder).
    static func firefoxBookmarks(_ file: URL) -> Result<[ImportedNode], FailureReason> {
        rows(file, query: "SELECT b.id, b.parent, b.type, b.title, p.url FROM moz_bookmarks b LEFT JOIN moz_places p ON p.id = b.fk ORDER BY b.parent, b.position", columns: 5).map { rows in
            var children: [String: [[String?]]] = [:]
            for row in rows { if let parent = row[1] { children[parent, default: []].append(row) } }
            func build(_ parent: String, depth: Int) -> [ImportedNode] {
                guard depth < 12 else { return [] }
                return (children[parent] ?? []).compactMap { row in
                    switch row[2] {
                    case "1": return row[4].map { .page(title: row[3] ?? "", url: $0) }
                    case "2":
                        let kids = build(row[0] ?? "", depth: depth + 1)
                        return kids.isEmpty ? nil : .folder(name: row[3] ?? "Folder", children: kids)
                    default: return nil
                    }
                }
            }
            // Firefox's roots (menu, toolbar, unfiled, mobile) are the children of row 1.
            return build("1", depth: 0)
        }
    }
}

