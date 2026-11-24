import Foundation
import CryptoKit

// Favorites belong to one workspace each (`Workspace.favorites`). Sessions written before version 4 kept a single global
// list that every workspace showed. This is the one place that turns such a list into per-workspace ownership.
//
// Seeding rule (v1–v3 → v4), chosen so that nothing disappears and nothing needs guessing:
//   * Every workspace receives its own copy of every old favorite, in the old order. What each workspace shows right
//     after the upgrade is exactly what it showed before; the user then diverges them.
//   * The workspace that was current keeps the original UUIDs (its live tabs, selection and anything keyed by tab ID
//     carry over unchanged). Every other workspace gets a UUID derived from (favorite, workspace), so repeating the
//     migration before the first save yields identical IDs, and a UUID is still held by exactly one workspace.
//   * A workspace that had a favorite selected keeps that selection, pointing at its own copy.
//   * Up to `maxFavorites` per workspace was already the cap, so no copy exceeds it.
// The original bytes are kept as `session.v3.backup.json` (or v2/v1) by `SessionStore` before the new file is written.

extension BrowserModel {
    /// Builds a model from the pre-version-4 shape, a global favorite list: see the seeding rule above.
    init(selectedWorkspaceID: UUID, workspaces: [Workspace], favorites: [SavedPage], archive: [ArchivedTab] = []) {
        self.init(selectedWorkspaceID: selectedWorkspaceID, workspaces: workspaces, archive: archive)
        seedLegacyFavorites(favorites)
    }

    /// Copies a legacy global list into every workspace that has no favorites of its own yet.
    mutating func seedLegacyFavorites(_ legacy: [SavedPage]) {
        guard !legacy.isEmpty, !workspaces.isEmpty else { return }
        let keeper = index(of: selectedWorkspaceID) ?? 0
        let legacyIDs = Set(legacy.map(\.id))
        for w in workspaces.indices where workspaces[w].favorites.isEmpty {
            let owner = workspaces[w].id
            var renamed: [UUID: UUID] = [:]
            workspaces[w].favorites = legacy.map { page in
                guard w != keeper else { return page }
                var copy = page
                copy.id = FavoriteSeed.derivedID(of: page.id, in: owner)
                renamed[page.id] = copy.id
                return copy
            }
            if let selected = workspaces[w].selectedID, legacyIDs.contains(selected), let own = renamed[selected] {
                workspaces[w].selectedID = own
            }
        }
    }
}

enum FavoriteSeed {
    /// A stable UUID for the copy of `favorite` that `workspace` receives (SHA-256 of both, formatted as a version-5-style UUID).
    /// The seed text keeps its pre-rename "flare." spelling: it is hashed into ids that are already saved, so changing it would duplicate every copy.
    static func derivedID(of favorite: UUID, in workspace: UUID) -> UUID {
        var bytes = Array(SHA256.hash(data: Data("flare.favorite-seed.v1|\(favorite.uuidString)|\(workspace.uuidString)".utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }
}
