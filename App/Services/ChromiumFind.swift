import Foundation

/// What the find bar asks of the native shell. The shell runs each against the window's selected page with CEF's
/// `CefBrowserHost::Find` and `StopFinding`; nothing runs in the page except reading its selection for ⌘E.
enum ChromiumFindRequest: Equatable {
    /// `restart` begins a new search from the page's selection; otherwise the same search moves to its next match.
    case find(text: String, backwards: Bool, restart: Bool)
    /// Ends the search and removes its highlight from the page that was searched.
    case stop
    /// Asks for the selected text; the shell answers through `ChromiumFindPage.selection`.
    case selection
    case focusPage
    case askPage(draft: String)
}

/// The Chromium window's page as the shared `FindModel` sees it. Chromium counts matches and names the highlighted one
/// itself (`CefFindHandler::OnFindResult`), so the bar's "3 of 12" is the engine's and frames and form fields are included;
/// the WebKit app counts the visible text instead. One search is outstanding at a time: a newer one, or no answer within
/// `patience`, ends the older as not found, and `FindModel` discards answers to searches it has moved on from.
@MainActor
final class ChromiumFindPage: FindPage, FindHost {
    /// Chromium answers a search in a few frames; a page that cannot be searched (none selected, or one closing) never does.
    var patience: Duration = .seconds(3)
    var send: (ChromiumFindRequest) -> Void = { _ in }
    /// Whether the window has a page to search, and whether Ask on Page is on.
    var hasPage: () -> Bool = { false }
    var askPageEnabled: () -> Bool = { false }
    /// An answer that arrived with no search waiting: Chromium answers each move, and two quick moves can finish out of
    /// step with the waits. The bar adopts its position (`FindModel.adopt`).
    var late: (FindOutcome) -> Void = { _ in }

    private var pending: CheckedContinuation<FindOutcome, Never>?
    private var waiting: Task<Void, Never>?
    private var selectionPending: CheckedContinuation<String?, Never>?
    private var selectionWaiting: Task<Void, Never>?

    // MARK: FindHost

    var findPage: FindPage? { hasPage() ? self : nil }
    var canAskPage: Bool { askPageEnabled() }
    func askPage(draft: String) { send(.askPage(draft: draft)) }
    func pageFocusRequested() { send(.focusPage) }

    // MARK: FindPage

    func find(_ text: String, backwards: Bool, fromSelectionStart: Bool) async -> FindOutcome {
        guard !text.isEmpty else { return FindOutcome(found: false) }
        finish(FindOutcome(found: false))
        return await withCheckedContinuation { continuation in
            pending = continuation
            waiting = Task { @MainActor [weak self, patience] in
                try? await Task.sleep(for: patience)
                guard !Task.isCancelled else { return }
                self?.finish(FindOutcome(found: false))
            }
            send(.find(text: text, backwards: backwards, restart: fromSelectionStart))
        }
    }

    /// Chromium reports the position with each answer, so nothing is counted separately.
    func countMatches(_ text: String) async -> Int? { nil }

    func selectedText(limit: Int) async -> String? {
        endSelection(nil)
        return await withCheckedContinuation { continuation in
            selectionPending = continuation
            selectionWaiting = Task { @MainActor [weak self, patience] in
                try? await Task.sleep(for: patience)
                guard !Task.isCancelled else { return }
                self?.endSelection(nil)
            }
            send(.selection)
        }.map { String($0.prefix(limit)) }
    }

    func clearFindHighlight() {
        finish(FindOutcome(found: false))
        send(.stop)
    }

    // MARK: Answers from the shell

    /// `OnFindResult` for the page being searched. Updates before the last one of a search are not shown: the count is
    /// still growing and the bar would flicker through it.
    func result(count: Int, ordinal: Int, final: Bool) {
        guard final else { return }
        let outcome = Self.outcome(count: count, ordinal: ordinal)
        if pending == nil { late(outcome) } else { finish(outcome) }
    }

    /// The engine's count and highlighted match as the bar's position. A search with matches but none highlighted keeps
    /// the count and shows no "n of m".
    static func outcome(count: Int, ordinal: Int) -> FindOutcome {
        let total = max(0, count)
        return FindOutcome(found: total > 0, position: FindPosition(count: total, index: total > 0 ? min(max(0, ordinal), total) : 0))
    }

    /// The selected text the shell read, trimmed; empty means nothing is selected.
    func selection(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        endSelection(trimmed.isEmpty ? nil : trimmed)
    }

    private func finish(_ outcome: FindOutcome) {
        waiting?.cancel(); waiting = nil
        guard let continuation = pending else { return }
        pending = nil
        continuation.resume(returning: outcome)
    }

    private func endSelection(_ text: String?) {
        selectionWaiting?.cancel(); selectionWaiting = nil
        guard let continuation = selectionPending else { return }
        selectionPending = nil
        continuation.resume(returning: text)
    }
}
