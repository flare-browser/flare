import Combine
import Foundation

/// One search's answer from the page. `position` is set when the engine itself counts matches and names the highlighted
/// one (Chromium); without it the find bar counts the visible text and follows the moves (WebKit).
struct FindOutcome: Equatable {
    var found: Bool
    var position: FindPosition? = nil
}

/// The page a search runs in. Each engine supplies its own: `BrowserTab` over WebKit, the Chromium shell's page over CEF.
@MainActor
protocol FindPage: AnyObject {
    /// Highlights the next (or previous) match, wrapping at the ends. `fromSelectionStart` starts a new search at the
    /// start of the page's selection, so typing more keeps the current match while it still fits.
    func find(_ text: String, backwards: Bool, fromSelectionStart: Bool) async -> FindOutcome
    /// Matches in the page's visible text, for an engine that does not report a position.
    func countMatches(_ text: String) async -> Int?
    /// The page's selected text, trimmed and at most `limit` characters; nil when nothing is selected.
    func selectedText(limit: Int) async -> String?
    func clearFindHighlight()
}

/// The window around the find bar: which page is showing, and where the keyboard goes when the bar closes.
@MainActor
protocol FindHost: AnyObject {
    /// The page to search; nil when the selected page has nothing to search.
    var findPage: FindPage? { get }
    var canAskPage: Bool { get }
    /// Opens Ask on Page with `draft` as the question; nothing is sent.
    func askPage(draft: String)
    func pageFocusRequested()
}

/// Find-in-page state for the window. The matching itself is the engine's (`FindPage.find`); this holds the query, the
/// outcome of the last search and which search is current, so a slow answer can't overwrite a newer one.
@MainActor
final class FindModel: ObservableObject {
    enum Status: Equatable { case idle, found, notFound }

    @Published private(set) var isVisible = false
    @Published private(set) var query = ""
    @Published private(set) var status = Status.idle
    @Published private(set) var focusToken = 0
    @Published private(set) var position = FindPosition()

    weak var host: FindHost?
    private var generation = 0
    private weak var searchedPage: FindPage?

    func show() {
        isVisible = true
        focusToken += 1
        if !query.isEmpty { run(backwards: false, fromSelectionStart: true) }
    }

    func setQuery(_ text: String) {
        guard text != query else { return }
        query = text
        if text.isEmpty { reset() } else { run(backwards: false, fromSelectionStart: true) }
    }

    /// ⌘E: the page's selected text becomes the search, and the bar opens on it.
    func useSelection() {
        guard let page = host?.findPage else { return }
        Task { @MainActor [weak self] in
            guard let self, let text = await page.selectedText(limit: 500) else { return }
            self.query = ""
            self.isVisible = true
            self.focusToken += 1
            self.setQuery(text)
        }
    }

    var canAskPage: Bool { host?.canAskPage == true }

    /// Carry the Find query into the assistant as a draft; opening it sends nothing.
    func askPage() {
        guard let host, canAskPage else { return }
        let draft = query
        close()
        host.askPage(draft: draft)
    }

    func next() { run(backwards: false, fromSelectionStart: false) }
    func previous() { run(backwards: true, fromSelectionStart: false) }

    func close() {
        guard isVisible else { return }
        isVisible = false
        reset()
        host?.pageFocusRequested()
    }

    /// The selected tab changed: the old outcome means nothing for the new page.
    func tabChanged() {
        searchedPage?.clearFindHighlight()
        generation += 1
        status = .idle
        position = FindPosition()
    }

    /// A further answer from the engine about the search already shown (Chromium answers every move, sometimes after the
    /// bar stopped waiting): the position follows it. Ignored once the search was reset or the bar closed.
    func adopt(_ outcome: FindOutcome) {
        guard isVisible, status != .idle, let reported = outcome.position else { return }
        status = outcome.found ? .found : .notFound
        position = reported
    }

    private func reset() {
        generation += 1
        status = .idle
        position = FindPosition()
        searchedPage?.clearFindHighlight()
    }

    private func run(backwards: Bool, fromSelectionStart: Bool) {
        guard !query.isEmpty, let page = host?.findPage else { status = .idle; return }
        searchedPage = page
        generation += 1
        let mine = generation
        let text = query
        Task { @MainActor in
            let outcome = await page.find(text, backwards: backwards, fromSelectionStart: fromSelectionStart)
            guard mine == generation else { return }
            let found = outcome.found
            status = found ? .found : .notFound
            if let reported = outcome.position {
                position = reported
            } else if fromSelectionStart {
                let count = found ? await page.countMatches(text) : 0
                guard mine == generation else { return }
                position.restart(count: count, found: found)
            } else {
                position.move(backwards: backwards, found: found)
            }
        }
    }
}
