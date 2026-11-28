import Combine
import Foundation

@MainActor
final class SitePreferencesModel: ObservableObject {
    @Published private(set) var document: SitePreferencesDocument
    @Published private(set) var error: String?
    var onChange: (() -> Void)?
    /// Every window showing pages with these settings; each is told after a change.
    private var observers: [() -> Void] = []
    func addObserver(_ observer: @escaping () -> Void) { observers.append(observer) }
    var onProblem: ((String) -> Void)?
    private let store: DocumentStore<SitePreferencesDocument>?
    private var profileOwners: [UUID: SitePreferencesModel] = [:]

    /// The Default Profile keeps the original file. Named Profiles have independent documents;
    /// an old global Allow decision must never become a grant in every new Profile.
    func forProfile(_ id: UUID?) -> SitePreferencesModel {
        guard let id else { return self }
        if let owner = profileOwners[id] { return owner }
        let directory = store?.directory.appendingPathComponent("profile-settings", isDirectory: true)
            .appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
        let owner = SitePreferencesModel(store: directory.map { DocumentStore(directory: $0) })
        owner.onProblem = { [weak self] in self?.onProblem?($0) }
        profileOwners[id] = owner
        return owner
    }

    /// Clears the removed Profile without changing another Profile's permissions. A failed
    /// write keeps the owner and its error available for a later retry.
    @discardableResult
    func clearProfile(_ id: UUID) -> Bool {
        var pending = document
        pending.pendingProfileClears = Array(Set((pending.pendingProfileClears ?? []) + [id]))
        guard adopt(pending.sanitized()), forProfile(id).adopt(SitePreferencesDocument()) else { return false }
        var acknowledged = document
        acknowledged.pendingProfileClears?.removeAll { $0 == id }
        return adopt(acknowledged.sanitized())
    }

    var hasPendingProfileClears: Bool { !(document.pendingProfileClears ?? []).isEmpty }
    func retryPendingProfileClears() {
        for id in document.pendingProfileClears ?? [] { _ = clearProfile(id) }
    }
    init(store: DocumentStore<SitePreferencesDocument>?) {
        self.store = store
        switch store?.load() ?? .none {
        case .none: document = SitePreferencesDocument()
        case .loaded(let doc): document = doc
        case .unreadable(let reason): document = SitePreferencesDocument(); error = "Site preferences could not be read: \(reason). The original is preserved before saving."
        }
    }
    func values(for url: URL?) -> SitePreference { WebOrigin(url: url).flatMap { document.sites[$0.description] } ?? SitePreference() }
    @discardableResult func update(for url: URL?, _ change: (inout SitePreference) -> Void) -> Bool {
        guard let origin = WebOrigin(url: url) else { return false }
        var next = document; var value = next.sites[origin.description] ?? SitePreference()
        change(&value); next.sites[origin.description] = value
        next = next.sanitized()
        guard next != document else { return true }
        return adopt(next)
    }
    /// Forgets one origin's choices; false when the origin is unusable or the save failed (`error` then says why).
    @discardableResult func reset(for url: URL?) -> Bool {
        guard let origin = WebOrigin(url: url) else { return false }
        var next = document; next.sites.removeValue(forKey: origin.description)
        return adopt(next)
    }
    private func adopt(_ next: SitePreferencesDocument) -> Bool {
        do {
            if let copy = try store?.save(next) { onProblem?("Previous site preferences kept at \(copy.path).") }
            document = next; error = nil; onChange?(); observers.forEach { $0() }; return true
        } catch { let message = "Could not save site preferences: \(error.localizedDescription)"; self.error = message; onProblem?(message); return false }
    }
}
