import Foundation

/// A browsing profile: its own cookies, logins, cache and site storage. Spaces are assigned to a profile; a Space
/// without an assignment uses the Default profile, which is WebKit's default website data store.
struct BrowserProfile: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    /// One emoji, or nil for the name's first letter.
    var icon: String?
    /// This profile's own choices; nil (or an empty value) follows Flare's settings.
    var settings: ProfileSettings? = nil
}

/// Settings a profile can choose for the Spaces that use it. Each nil field means "same as Flare's setting". Decoding is
/// tolerant per field, so a value a later Flare adds does not make profiles.json unreadable.
struct ProfileSettings: Codable, Equatable {
    var searchEngine: SearchEngine?
    var searchSuggestions: Bool?
    var autoArchive: AutoArchiveInterval?
    /// An absolute folder path.
    var downloadFolder: String?
    var askWhereToSave: Bool?
    var documentApp: DocumentApp?

    static let maxPathLength = 1_024

    init(searchEngine: SearchEngine? = nil, searchSuggestions: Bool? = nil, autoArchive: AutoArchiveInterval? = nil,
         downloadFolder: String? = nil, askWhereToSave: Bool? = nil, documentApp: DocumentApp? = nil) {
        self.searchEngine = searchEngine
        self.searchSuggestions = searchSuggestions
        self.autoArchive = autoArchive
        self.downloadFolder = downloadFolder
        self.askWhereToSave = askWhereToSave
        self.documentApp = documentApp
    }

    private enum CodingKeys: String, CodingKey { case searchEngine, searchSuggestions, autoArchive, downloadFolder, askWhereToSave, documentApp }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        searchEngine = try? c.decodeIfPresent(SearchEngine.self, forKey: .searchEngine)
        searchSuggestions = try? c.decodeIfPresent(Bool.self, forKey: .searchSuggestions)
        autoArchive = try? c.decodeIfPresent(AutoArchiveInterval.self, forKey: .autoArchive)
        downloadFolder = try? c.decodeIfPresent(String.self, forKey: .downloadFolder)
        askWhereToSave = try? c.decodeIfPresent(Bool.self, forKey: .askWhereToSave)
        documentApp = try? c.decodeIfPresent(DocumentApp.self, forKey: .documentApp)
    }

    var isEmpty: Bool { self == ProfileSettings() }

    /// Drops a download folder that is not a plain absolute path; nil when nothing is left to override.
    func sanitized() -> ProfileSettings? {
        var out = self
        if let folder = downloadFolder, !folder.hasPrefix("/") || folder.count > Self.maxPathLength
            || folder.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) { out.downloadFolder = nil }
        return out.isEmpty ? nil : out
    }
}

extension AppSettings {
    /// Flare's settings as they apply under `profile`: its choices replace Flare's, field by field.
    func applying(_ profile: ProfileSettings?) -> AppSettings {
        guard let profile else { return self }
        var out = self
        if let value = profile.searchEngine { out.searchEngine = value }
        if let value = profile.searchSuggestions { out.searchSuggestions = value }
        if let value = profile.autoArchive { out.autoArchive = value }
        if let value = profile.downloadFolder { out.downloadFolder = value }
        if let value = profile.askWhereToSave { out.askWhereToSave = value }
        if let value = profile.documentApp { out.documentApp = value }
        return out
    }
}

struct ProfileDocument: VersionedDocument {
    static let fileName = "profiles.json"
    static let currentVersion = 1
    static let maxProfiles = 8
    static let defaultName = "Default"

    var version = currentVersion
    /// Profiles besides Default, in display order.
    var profiles: [BrowserProfile] = []
    /// Space → profile. Missing Spaces, and assignments to profiles that no longer exist, mean Default.
    var assignments: [UUID: UUID] = [:]
    /// Store identities Flare owns until website-data deletion and the acknowledgement save both succeed.
    var pendingDeletionIDs: [UUID] = []

    func sanitized() -> ProfileDocument {
        var seen = Set<UUID>(), names = Set<String>()
        let clean = profiles.prefix(Self.maxProfiles).compactMap { profile -> BrowserProfile? in
            guard let name = SessionSanitizer.cleanName(profile.name), seen.insert(profile.id).inserted,
                  names.insert(name.lowercased()).inserted, name.lowercased() != Self.defaultName.lowercased() else { return nil }
            return BrowserProfile(id: profile.id, name: name, icon: SessionSanitizer.cleanIcon(profile.icon), settings: profile.settings?.sanitized())
        }
        let ids = Set(clean.map(\.id))
        var pendingSeen = Set<UUID>()
        let pending = pendingDeletionIDs.filter { !ids.contains($0) && pendingSeen.insert($0).inserted }
        return ProfileDocument(profiles: clean, assignments: assignments.filter { ids.contains($0.value) }, pendingDeletionIDs: pending)
    }

    /// The profile a Space uses; nil is Default.
    func profile(for workspace: UUID) -> BrowserProfile? {
        assignments[workspace].flatMap { id in profiles.first { $0.id == id } }
    }

    func adding(name: String, icon: String? = nil, id: UUID = UUID()) -> Result<(ProfileDocument, BrowserProfile), FailureReason> {
        guard profiles.count < Self.maxProfiles else { return .failure(FailureReason("Flare keeps at most \(Self.maxProfiles + 1) profiles.")) }
        guard let clean = SessionSanitizer.cleanName(name) else { return .failure(FailureReason("Enter a profile name.")) }
        let lower = clean.lowercased()
        guard lower != Self.defaultName.lowercased(), !profiles.contains(where: { $0.name.lowercased() == lower }) else {
            return .failure(FailureReason("There is already a profile called “\(clean)”."))
        }
        guard !pendingDeletionIDs.contains(id), !profiles.contains(where: { $0.id == id }) else {
            return .failure(FailureReason("That profile identity is already in use or awaiting cleanup."))
        }
        let profile = BrowserProfile(id: id, name: clean, icon: SessionSanitizer.cleanIcon(icon))
        var next = self
        next.profiles.append(profile)
        return .success((next, profile))
    }

    func renaming(_ id: UUID, to name: String) -> Result<ProfileDocument, FailureReason> {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return .failure(FailureReason("That profile no longer exists.")) }
        guard let clean = SessionSanitizer.cleanName(name) else { return .failure(FailureReason("Enter a profile name.")) }
        let lower = clean.lowercased()
        guard lower != Self.defaultName.lowercased(), !profiles.contains(where: { $0.id != id && $0.name.lowercased() == lower }) else {
            return .failure(FailureReason("There is already a profile called “\(clean)”."))
        }
        var next = self
        next.profiles[index].name = clean
        return .success(next)
    }

    func setting(_ id: UUID, to settings: ProfileSettings) -> Result<ProfileDocument, FailureReason> {
        guard let index = profiles.firstIndex(where: { $0.id == id }) else { return .failure(FailureReason("That profile no longer exists.")) }
        var next = self
        next.profiles[index].settings = settings.sanitized()
        return .success(next)
    }

    /// Removes a profile; its Spaces go back to Default.
    func removing(_ id: UUID) -> ProfileDocument {
        var next = self
        guard profiles.contains(where: { $0.id == id }) else { return self }
        next.profiles.removeAll { $0.id == id }
        if !next.pendingDeletionIDs.contains(id) { next.pendingDeletionIDs.append(id) }
        next.assignments = assignments.filter { $0.value != id }
        return next
    }

    /// nil assigns Default.
    func assigning(_ workspace: UUID, to profile: UUID?) -> ProfileDocument {
        var next = self
        if let profile, profiles.contains(where: { $0.id == profile }) { next.assignments[workspace] = profile }
        else { next.assignments[workspace] = nil }
        return next
    }
}

// Additive v1 field: files written before cleanup journaling still load without a rewrite.
extension ProfileDocument {
    private enum CodingKeys: String, CodingKey { case version, profiles, assignments, pendingDeletionIDs }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decode(Int.self, forKey: .version)
        profiles = try c.decode([BrowserProfile].self, forKey: .profiles)
        assignments = try c.decode([UUID: UUID].self, forKey: .assignments)
        pendingDeletionIDs = try c.decodeIfPresent([UUID].self, forKey: .pendingDeletionIDs) ?? []
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(version, forKey: .version)
        try c.encode(profiles, forKey: .profiles)
        try c.encodeSorted(assignments, forKey: .assignments)
        try c.encode(pendingDeletionIDs, forKey: .pendingDeletionIDs)
    }
}
