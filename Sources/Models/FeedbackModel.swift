import AppKit
import Combine

/// A short-lived confirmation of something the user just did ("Copied URL"). It is deliberately separate from
/// `BrowserState.notice`/`info`, which are dismissible and describe saved data: a toast is never persisted, never
/// outlives its duration, and a newer toast replaces an older one outright (its expiry is cancelled, not merged).
@MainActor
final class FeedbackModel: ObservableObject {
    enum Kind: Equatable { case success, failure }

    struct Toast: Equatable, Identifiable {
        /// A button on the toast (e.g. Undo). Tapping it runs `handler` once and dismisses the toast.
        struct Action {
            let title: String
            let handler: @MainActor () -> Void
        }
        /// The generation that produced it, so showing the same words twice is still a new toast.
        let id: Int
        let message: String
        let kind: Kind
        var action: Action? = nil

        static func == (lhs: Toast, rhs: Toast) -> Bool {
            lhs.id == rhs.id && lhs.message == rhs.message && lhs.kind == rhs.kind && (lhs.action?.title == rhs.action?.title)
        }
    }

    /// Every visible toast, oldest first. With the default `stackLimit` of 1 this holds at most one.
    @Published private(set) var toasts: [Toast] = []
    /// The newest toast, which is the only one when stacking is off.
    var toast: Toast? { toasts.last }

    /// How many toasts may be visible together. 1 (the default) keeps "a newer toast replaces an older one outright";
    /// the Chromium sidebar host raises it so toasts stack.
    var stackLimit = 1

    /// How long a confirmation stays; failures stay longer because they ask the user to do something.
    let duration: TimeInterval
    let failureDuration: TimeInterval

    private let announce: @MainActor (String) -> Void
    /// Called for every toast, e.g. to play its sound.
    var onShow: ((Kind) -> Void)?
    private var generation = 0
    private var expiries: [Int: Task<Void, Never>] = [:]
    private var deadlines: [Int: Date] = [:]
    /// Time left of a toast whose expiry is paused (the pointer is over it).
    private var paused: [Int: TimeInterval] = [:]

    init(duration: TimeInterval = 1.6, failureDuration: TimeInterval? = nil, announce: @escaping @MainActor (String) -> Void = FeedbackModel.announceToAccessibility) {
        self.duration = duration
        self.failureDuration = failureDuration ?? duration * 2.5
        self.announce = announce
    }

    func show(_ message: String, kind: Kind = .success, action: Toast.Action? = nil) {
        generation += 1
        let current = generation
        let keep = max(1, stackLimit) - 1
        if toasts.count > keep { for old in toasts.prefix(toasts.count - keep) { cancelExpiry(old.id) } }
        toasts = Array(toasts.suffix(keep)) + [Toast(id: current, message: message, kind: kind, action: action)]
        announce(message)
        onShow?(kind)
        // A toast with a button needs time to be read and used, so it lasts as long as a failure does.
        let lifetime = kind == .success && action == nil ? duration : failureDuration
        schedule(current, after: lifetime)
    }

    func fail(_ message: String) { show(message, kind: .failure) }

    /// Clears every toast at once.
    func dismiss() {
        for toast in toasts { cancelExpiry(toast.id) }
        generation += 1
        toasts = []
    }

    /// Clears one toast (click or swipe).
    func dismiss(_ id: Int) {
        cancelExpiry(id)
        toasts.removeAll { $0.id == id }
    }

    /// Runs a toast's button, then dismisses it.
    func perform(_ id: Int) {
        guard let action = toasts.first(where: { $0.id == id })?.action else { return }
        dismiss(id)
        action.handler()
    }

    /// Holds a toast's expiry while the pointer is over it.
    func pause(_ id: Int) {
        guard toasts.contains(where: { $0.id == id }), paused[id] == nil, let deadline = deadlines[id] else { return }
        paused[id] = max(0.8, deadline.timeIntervalSinceNow)
        expiries[id]?.cancel()
        expiries[id] = nil
    }

    func resume(_ id: Int) {
        guard let left = paused.removeValue(forKey: id), toasts.contains(where: { $0.id == id }) else { return }
        schedule(id, after: left)
    }

    private func schedule(_ id: Int, after lifetime: TimeInterval) {
        deadlines[id] = Date().addingTimeInterval(max(0, lifetime))
        expiries[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, lifetime) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.expire(id)
        }
    }

    private func cancelExpiry(_ id: Int) {
        expiries.removeValue(forKey: id)?.cancel()
        deadlines[id] = nil
        paused[id] = nil
    }

    /// Only the toast that scheduled the expiry may clear itself.
    private func expire(_ id: Int) {
        guard toasts.contains(where: { $0.id == id }) else { return }
        cancelExpiry(id)
        toasts.removeAll { $0.id == id }
    }

    /// Tells VoiceOver (when running) what the toast says; a toast is otherwise silent to it.
    static func announceToAccessibility(_ message: String) {
        guard let app = NSApp else { return }
        NSAccessibility.post(element: app.keyWindow ?? app, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}
