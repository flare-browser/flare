import Foundation

/// Per-profile settings in the Chromium preview. A profile is a request context here, so its own choices apply to every
/// window of that profile: where downloads go and whether to ask, the search engine and its suggestions, the New
/// Document app, and how long its Spaces' tabs sit unused before the idle sweep archives them (`ChromiumTabUnloading`).
enum ChromiumProfileSettingKey: String, CaseIterable {
    case downloadFolder, askWhereToSave, searchEngine, searchSuggestions, documentApp, autoArchive
}

/// What Delete Profile may do and says. The layout owner applies `blocker`; the native sheet shows the outcome text.
enum ChromiumProfileRemoval {
    /// The reason a profile cannot be deleted yet: its folder belongs to a live browsing context while a window uses it.
    static func blocker(name: String, openWindows: Int) -> String? {
        guard openWindows > 0 else { return nil }
        let windows = openWindows == 1 ? "1 window" : "\(openWindows) windows"
        return "“\(name)” is open in \(windows). Close \(openWindows == 1 ? "it" : "them") from the Window menu, then delete the profile again."
    }

    /// How the data folder was handled right after the profile was removed.
    enum DataOutcome: Equatable { case removed, noFolder, deferred, failed(String) }

    /// The banner line after a successful removal; the folder of a context still live this session goes at the next start.
    static func report(name: String, data: DataOutcome) -> String {
        switch data {
        case .removed: return "Deleted “\(name)”. Its cookies, sign-ins and site data were removed."
        case .noFolder: return "Deleted “\(name)”. It had no saved site data."
        case .deferred: return "Deleted “\(name)”. Its cookies, sign-ins and site data are removed the next time Flare starts."
        case .failed(let reason): return "Deleted “\(name)”, but its site data could not be removed yet (\(reason)). Flare tries again at the next start."
        }
    }

    static func failure(name: String, reason: String) -> String { "“\(name)” was not deleted. \(reason)" }
}

extension ProfileSettings {
    /// Sets or, with a nil value, clears one choice, so the profile follows Flare's setting again. Nil means it was applied;
    /// otherwise the reason it was refused.
    mutating func choose(_ key: String, value: String?) -> FailureReason? {
        guard let key = ChromiumProfileSettingKey(rawValue: key) else { return FailureReason("Choose a setting this profile can have.") }
        func flag() -> Bool?? {
            switch value { case nil: return .some(nil); case "true": return .some(true); case "false": return .some(false); default: return nil }
        }
        switch key {
        case .downloadFolder:
            if let value, !value.hasPrefix("/") || value.contains("\0") { return FailureReason("Choose an absolute folder path.") }
            downloadFolder = value
        case .askWhereToSave:
            guard let chosen = flag() else { return FailureReason("Say whether to ask: true or false.") }
            askWhereToSave = chosen
        case .searchSuggestions:
            guard let chosen = flag() else { return FailureReason("Say whether to suggest: true or false.") }
            searchSuggestions = chosen
        case .searchEngine:
            guard let value else { searchEngine = nil; return nil }
            guard let engine = SearchEngine(rawValue: value) else { return FailureReason("Choose a search engine.") }
            searchEngine = engine
        case .documentApp:
            guard let value else { documentApp = nil; return nil }
            guard let app = DocumentApp(rawValue: value) else { return FailureReason("Choose a document app.") }
            documentApp = app
        case .autoArchive:
            guard let value else { autoArchive = nil; return nil }
            guard let interval = AutoArchiveInterval(rawValue: value) else { return FailureReason("Choose an Auto-Archive interval.") }
            autoArchive = interval
        }
        return nil
    }
}

/// The settings a profile can have, as one window of that profile sees them.
struct ChromiumSettingsInfo: Encodable, Equatable {
    struct Values: Encodable, Equatable {
        var downloadFolder: String?
        var askWhereToSave: Bool
        var searchEngine: String
        var searchSuggestions: Bool
        var documentApp: String
        var autoArchive: String
        init(_ settings: AppSettings) {
            downloadFolder = settings.downloadFolder; askWhereToSave = settings.askWhereToSave
            searchEngine = settings.searchEngine.rawValue; searchSuggestions = settings.searchSuggestions
            documentApp = settings.documentApp.rawValue
            autoArchive = settings.autoArchive.rawValue
        }
    }
    /// This profile's own choices, when it has any.
    var own: ProfileSettings?
    var flare: Values
    var effective: Values
}

extension ProfileSettings {
    /// The value of one choice in the form `ChromiumProfileSettingKey` and `choose` use; nil when the profile follows Flare.
    func chosenValue(_ key: ChromiumProfileSettingKey) -> String? {
        switch key {
        case .downloadFolder: return downloadFolder
        case .askWhereToSave: return askWhereToSave.map { $0 ? "true" : "false" }
        case .searchSuggestions: return searchSuggestions.map { $0 ? "true" : "false" }
        case .searchEngine: return searchEngine?.rawValue
        case .documentApp: return documentApp?.rawValue
        case .autoArchive: return autoArchive?.rawValue
        }
    }

    /// What changed on the way to `next`, as the (key, value) pairs `choose` applies; a nil value clears the choice.
    func changes(to next: ProfileSettings) -> [(key: ChromiumProfileSettingKey, value: String?)] {
        ChromiumProfileSettingKey.allCases.compactMap { key in
            let value = next.chosenValue(key)
            return chosenValue(key) == value ? nil : (key: key, value: value)
        }
    }
}
