import Foundation

/// Flare's additional browser windows. Each has its own Spaces and tabs, saved in `windows/<id>/` next to the main
/// session. A closed window is kept (not deleted) so it can be reopened; Forget removes it for good.
struct WindowRecord: Codable, Equatable, Identifiable {
    var id: UUID
    /// Open at quit, so it reopens at launch.
    var isOpen: Bool
    /// The window's last title, to name it in the Reopen menu.
    var title: String
    var closedAt: Date?
}

struct WindowDocument: VersionedDocument {
    static let fileName = "windows.json"
    static let currentVersion = 1
    static let maxWindows = 12
    static let directoryName = "windows"

    var version = currentVersion
    var windows: [WindowRecord] = []

    func sanitized() -> WindowDocument {
        var seen = Set<UUID>()
        let clean = windows.filter { seen.insert($0.id).inserted }.suffix(Self.maxWindows).map { record -> WindowRecord in
            var next = record
            next.title = SessionSanitizer.cleanTitle(record.title)
            return next
        }
        return WindowDocument(windows: Array(clean))
    }

    var closed: [WindowRecord] { windows.filter { !$0.isOpen }.sorted { ($0.closedAt ?? .distantPast) > ($1.closedAt ?? .distantPast) } }

    static func directory(for id: UUID, in root: URL) -> URL {
        root.appendingPathComponent(directoryName, isDirectory: true).appendingPathComponent(id.uuidString, isDirectory: true)
    }
}
