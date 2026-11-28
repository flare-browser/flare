import Combine
import Foundation

/// Live, observable settings. Every change is validated and written through immediately; a failed write is
/// reported in `errorMessage` (the change still applies until Flare quits) rather than silently ignored.
@MainActor
final class SettingsModel: ObservableObject {
    @Published private(set) var values: AppSettings
    @Published private(set) var errorMessage: String?
    @Published private(set) var infoMessage: String?

    private let store: SettingsStore?
    var directory: URL? { store?.directory }

    init(store: SettingsStore?) {
        self.store = store
        switch store?.load() ?? .none {
        case .loaded(let settings):
            values = settings
        case .unreadable(let reason):
            values = AppSettings()
            errorMessage = "Settings file couldn't be read (\(reason)). Defaults are in use; the file is kept as a copy before Flare writes new settings."
        case .none:
            values = AppSettings()
        }
    }

    /// Takes what another window saved since this model was made (a window that stays open shows current choices).
    func reloadFromStore() {
        guard case .loaded(let stored)? = store?.load(), stored != values else { return }
        values = stored
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var next = values
        change(&next)
        next = next.sanitized()
        guard next != values else { return }
        values = next
        persist()
    }

    /// Sets the homepage from user text. Returns an error message if the text is not a web address.
    @discardableResult
    func setHomepage(_ text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            update { $0.homepage = nil }
            return nil
        }
        guard let url = AddressResolver.address(trimmed), let stored = SessionSanitizer.persistableURL(url) else {
            return "Enter a web address such as example.com or https://example.com."
        }
        update { $0.homepage = stored }
        return nil
    }

    private func persist() {
        guard let store else { return }
        do {
            let preserved = try store.save(values)
            errorMessage = nil
            infoMessage = preserved.map { "The unreadable settings file was kept at \($0.path)." }
        } catch {
            infoMessage = nil
            errorMessage = "Couldn't save settings: \(error.localizedDescription). Your change applies until you quit Flare."
        }
    }
}
