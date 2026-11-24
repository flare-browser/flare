import Foundation

// The archive: ordinary tabs that were closed, went inactive, or lost their workspace. Pinned tabs and favorites are
// never archived by closing; they unload and stay where they are.

enum ArchiveReason: String, Codable, Equatable {
    /// Closed by the user (⌘W, ×). ⇧⌘T reopens the most recent of these.
    case closed
    /// Archived automatically after the inactivity interval.
    case inactive
    /// Its workspace was deleted with "close tabs".
    case spaceDeleted
    /// Not reopened at launch because "reopen previous session" is off.
    case notReopened
    /// The page of a Quick Window that was closed or went unused.
    case quickWindow

    init(from decoder: Decoder) throws {
        let raw = try decoder.singleValueContainer().decode(String.self)
        self = ArchiveReason(rawValue: raw) ?? .closed
    }

    var displayName: String {
        switch self {
        case .closed: return "Closed"
        case .inactive: return "Inactive"
        case .spaceDeleted: return "Workspace deleted"
        case .notReopened: return "Not reopened at launch"
        case .quickWindow: return "Quick Window"
        }
    }

    /// ⇧⌘T brings back what the user closed, not what Flare tidied away.
    var isReopenable: Bool { self == .closed || self == .spaceDeleted }
}

/// An archived tab. Its ID is the tab's own identity: restoring it brings back the same UUID.
struct ArchivedTab: Codable, Equatable, Identifiable {
    var id: UUID
    var url: String
    var title: String
    var archivedAt: Date
    var lastActiveAt: Date
    /// The workspace it came from. The name is kept in case that workspace is later renamed or deleted.
    var workspaceID: UUID
    var workspaceName: String
    var reason: ArchiveReason
    /// The name the person gave the open tab (Rename); it returns with the tab on restore. Absent in older archives.
    var customTitle: String? = nil

    var displayTitle: String {
        if let customTitle, !customTitle.isEmpty { return customTitle }
        return title.isEmpty ? (URL(string: url)?.host ?? url) : title
    }
}

struct RestoreOutcome: Equatable {
    var workspaceID: UUID
    /// True when the original workspace no longer exists and the tab went somewhere else.
    var usedFallback: Bool
}

/// How long an ordinary tab can sit unused before it is archived. Global for now: Flare has no profiles yet.
enum AutoArchiveInterval: String, Codable, CaseIterable, Equatable {
    case off, hours12, hours24, days7, days30

    var seconds: TimeInterval? {
        switch self {
        case .off: return nil
        case .hours12: return 12 * 3600
        case .hours24: return 24 * 3600
        case .days7: return 7 * 86400
        case .days30: return 30 * 86400
        }
    }

    var displayName: String {
        switch self {
        case .off: return "Never"
        case .hours12: return "After 12 hours"
        case .hours24: return "After 24 hours"
        case .days7: return "After 7 days"
        case .days30: return "After 30 days"
        }
    }
}

extension BrowserModel {
    /// Archives an ordinary tab and removes it from its workspace. `url`/`title` are what the live page shows now;
    /// without them the saved record is used. Throws if the tab isn't an ordinary tab with an http(s) page.
    @discardableResult
    mutating func archive(_ id: UUID, reason: ArchiveReason, now: Date = Date(), url: String? = nil, title: String? = nil) throws -> ArchivedTab {
        guard case .regular(let wsID)? = location(of: id), let w = index(of: wsID),
              let record = workspaces[w].tabs.first(where: { $0.id == id }) else { throw ModelError.wrongLocation }
        guard let clean = SessionSanitizer.persistableURL((url ?? record.url).flatMap { URL(string: $0) }) else { throw ModelError.unusableURL }
        let entry = ArchivedTab(id: id, url: clean, title: SessionSanitizer.cleanTitle(title ?? record.title), archivedAt: now,
                                lastActiveAt: record.lastActiveAt, workspaceID: wsID, workspaceName: workspaces[w].name, reason: reason,
                                customTitle: record.customTitle)
        removeTab(id)
        archive.append(entry)
        return entry
    }

    /// Keeps a page that never belonged to a Space (a Quick Window's) in the Archive, attributed to the current
    /// Space so restoring it has a destination. Throws for pages that are not ordinary web addresses.
    @discardableResult
    mutating func archiveDetached(_ id: UUID, url: URL?, title: String, reason: ArchiveReason, lastActiveAt: Date, now: Date = Date()) throws -> ArchivedTab {
        guard location(of: id) == nil else { throw ModelError.wrongLocation }
        guard let clean = SessionSanitizer.persistableURL(url) else { throw ModelError.unusableURL }
        let space = workspaces[currentIndex]
        let entry = ArchivedTab(id: id, url: clean, title: SessionSanitizer.cleanTitle(title), archivedAt: now,
                                lastActiveAt: lastActiveAt, workspaceID: space.id, workspaceName: space.name, reason: reason)
        archive.append(entry)
        trimArchive()
        return entry
    }

    /// Drops the oldest entries beyond `maxArchived`. Returns how many went, so the caller can say so.
    @discardableResult
    mutating func trimArchive() -> Int {
        let excess = archive.count - Self.maxArchived
        guard excess > 0 else { return 0 }
        archive.removeFirst(excess)
        return excess
    }

    func archived(_ id: UUID) -> ArchivedTab? { archive.first { $0.id == id } }

    /// The tab ⇧⌘T would bring back: the most recently archived entry the user closed.
    var reopenable: ArchivedTab? { archive.last { $0.reason.isReopenable } }

    /// Brings an archived tab back as an ordinary tab and selects it in its workspace. `target` nil means the original
    /// workspace, falling back to `fallback` if that no longer exists; an explicit target must exist.
    @discardableResult
    mutating func restore(_ id: UUID, into target: UUID? = nil, fallback: UUID? = nil, now: Date = Date()) throws -> RestoreOutcome {
        guard let a = archive.firstIndex(where: { $0.id == id }) else { throw ModelError.unknownArchive }
        let entry = archive[a]
        let destination: UUID
        var usedFallback = false
        if let target {
            guard index(of: target) != nil else { throw ModelError.unknownWorkspace }
            destination = target
        } else if index(of: entry.workspaceID) != nil {
            destination = entry.workspaceID
        } else {
            destination = fallback.flatMap { index(of: $0) != nil ? $0 : nil } ?? selectedWorkspaceID
            usedFallback = true
        }
        let w = index(of: destination)!
        guard workspaces[w].tabs.count < Self.maxTabsPerWorkspace else {
            throw ModelError.limitReached("\(Self.maxTabsPerWorkspace) tabs per workspace")
        }
        archive.remove(at: a)
        workspaces[w].tabs.append(TabRecord(id: id, url: entry.url, title: entry.title, customTitle: entry.customTitle, lastActiveAt: now))
        workspaces[w].selectedID = id
        return RestoreOutcome(workspaceID: destination, usedFallback: usedFallback)
    }

    @discardableResult
    mutating func removeArchived(_ ids: Set<UUID>) -> Int {
        let before = archive.count
        archive.removeAll { ids.contains($0.id) }
        return before - archive.count
    }

    /// Ordinary tabs with a page that have sat unused for at least `interval`. Never the tab being viewed in the current
    /// workspace, pinned tabs, favorites or blank tabs; `excluding` lets the engine protect tabs it knows are busy.
    func inactiveTabs(now: Date, interval: AutoArchiveInterval, excluding: Set<UUID> = []) -> [UUID] {
        inactiveTabs(now: now, interval: { _ in interval }, excluding: excluding)
    }

    /// As above, with each Space's own interval (Spaces of a profile can archive on their own schedule).
    func inactiveTabs(now: Date, interval: (UUID) -> AutoArchiveInterval, excluding: Set<UUID> = []) -> [UUID] {
        let viewing = selectedID
        return workspaces.flatMap { workspace -> [UUID] in
            guard let seconds = interval(workspace.id).seconds else { return [] }
            return workspace.tabs.filter {
                $0.url != nil && $0.id != viewing && !excluding.contains($0.id) && now.timeIntervalSince($0.lastActiveAt) >= seconds
            }.map(\.id)
        }
    }

    /// Launch policy "don't reopen previous tabs": ordinary tabs are archived instead of reopened, so nothing is lost.
    mutating func archiveRegularTabsAtLaunch(now: Date = Date()) {
        for w in workspaces.indices {
            let ws = workspaces[w]
            archive += ws.tabs.compactMap { record in
                record.url.map {
                    ArchivedTab(id: record.id, url: $0, title: record.title, archivedAt: now, lastActiveAt: record.lastActiveAt,
                                workspaceID: ws.id, workspaceName: ws.name, reason: .notReopened, customTitle: record.customTitle)
                }
            }
            workspaces[w].tabs = []
        }
        repairSelections()
    }
}
