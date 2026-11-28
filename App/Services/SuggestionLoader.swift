import Foundation

/// Command bar search suggestions for the Chromium shell: one cancellable request at a time, delayed by a short pause
/// in typing, fetched off the main thread, and delivered only while its text is still what is typed. Whether a request
/// may be made at all (setting, private window, what was typed) is decided by the layout before `begin` is called.
@MainActor
final class ChromiumSuggestionLoader {
    var fetch: (URL) async -> Data? = { await SuggestionFetch.download($0) }
    var delay: UInt64 = 150_000_000
    private var task: Task<Void, Never>?

    var isRunning: Bool { task != nil }

    func cancel() {
        task?.cancel()
        task = nil
    }

    /// `isCurrent` is asked again when the answer arrives; `deliver` receives the parsed suggestions for `query`.
    func begin(query: String, url: URL, isCurrent: @escaping @MainActor () -> Bool, deliver: @escaping @MainActor ([String]) -> Void) {
        cancel()
        let delay = delay, fetch = fetch
        task = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            let data = await fetch(url)
            guard !Task.isCancelled, isCurrent() else { return }
            self?.task = nil
            guard let data else { return }
            let suggestions = SearchSuggestions.parse(data, excluding: query)
            if !suggestions.isEmpty { deliver(suggestions) }
        }
    }
}
