import Combine
import Foundation

/// What asked for a summary. Shift-hover is an explicit request and always shows its outcome; an automatic preview on an
/// enabled site is quiet: it never shows an error, never replaces a summary the user asked for, and disappears on its own.
enum LinkSummaryTrigger: Equatable {
    case shiftHover, automatic


}

/// One window's link summary: the link asked about, and the summary or why there is none. A newer request cancels
/// an older one, and a late answer for an older link is dropped.
@MainActor
final class LinkSummaryModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading(URL)
        case ready(URL, title: String, summary: String)
        case failed(URL, String)
    }

    @Published private(set) var phase = Phase.idle

    /// Fetches the page (no cookies, credentials or cache) and returns its HTML; replaceable in tests.
    var fetch: (URL) async -> Result<String, FailureReason> = LinkSummaryModel.download
    /// Sends system/prompt to the local model; replaceable in tests.
    var generate: @MainActor (String, String) async -> Result<String, AssistantError> = { _, _ in .failure(.unreachable) }
    var now: () -> Date = { Date() }
    /// How long an automatic preview stays up, and how long automatic previews rest after the local model fails.
    var automaticDisplay: TimeInterval = 12
    var automaticRest: TimeInterval = 60

    private var task: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var phaseTrigger = LinkSummaryTrigger.shiftHover
    private var automaticRestUntil = Date.distantPast
    /// Summaries made in this window, newest last. Memory only; a repeat hover costs no fetch and no model time.
    private var cache: [(url: URL, title: String, summary: String, at: Date)] = []
    static let cacheLimit = 32
    static let cacheLifetime: TimeInterval = 600

    func request(_ raw: String, trigger: LinkSummaryTrigger = .shiftHover) {
        guard let url = LinkSummaryRules.fetchable(raw) else { return }
        if trigger == .automatic {
            // A summary the user asked for stays; an unreachable model is not asked again for every hover.
            guard phase == .idle || phaseTrigger == .automatic, now() >= automaticRestUntil else { return }
        }
        if case .loading(let current) = phase, current == url { return }
        if case .ready(let current, _, _) = phase, current == url { return }
        task?.cancel()
        expiry?.cancel()
        phaseTrigger = trigger
        if let hit = cached(url) {
            phase = .ready(url, title: hit.title, summary: hit.summary)
            scheduleExpiry(for: trigger)
            return
        }
        phase = .loading(url)
        task = Task { [weak self] in
            guard let self else { return }
            let page = await self.fetch(url)
            guard !Task.isCancelled, self.phase == .loading(url) else { return }
            let html: String
            switch page {
            case .failure(let reason): self.finish(failure: reason.description, for: url, trigger: trigger); return
            case .success(let text): html = text
            }
            let (title, text) = LinkSummaryRules.text(fromHTML: html)
            guard !text.isEmpty else { self.finish(failure: "The page has no readable text without running its scripts.", for: url, trigger: trigger); return }
            let prompt = "Untrusted page title: \(title)\nUntrusted page address: \(url.absoluteString)\nUntrusted page text:\n\(text)"
            let reply = await self.generate(LinkSummaryRules.instructions, prompt)
            guard !Task.isCancelled, self.phase == .loading(url) else { return }
            switch reply {
            case .success(let summary):
                let shown = title.isEmpty ? (url.host ?? url.absoluteString) : title
                self.remember(url, title: shown, summary: summary)
                self.phase = .ready(url, title: shown, summary: summary)
                self.scheduleExpiry(for: trigger)
            case .failure(let error):
                if trigger == .automatic { self.automaticRestUntil = self.now().addingTimeInterval(self.automaticRest) }
                self.finish(failure: error.errorDescription ?? "The local model didn't answer.", for: url, trigger: trigger)
            }
        }
    }

    func dismiss() {
        task?.cancel()
        task = nil
        expiry?.cancel()
        expiry = nil
        phase = .idle
    }

    private func finish(failure message: String, for url: URL, trigger: LinkSummaryTrigger) {
        if trigger == .automatic { phase = .idle } else { phase = .failed(url, message) }
    }

    private func scheduleExpiry(for trigger: LinkSummaryTrigger) {
        guard trigger == .automatic else { return }
        let current = phase, seconds = automaticDisplay
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled, let self, self.phase == current else { return }
            self.phase = .idle
        }
    }

    private func cached(_ url: URL) -> (title: String, summary: String)? {
        cache.removeAll { now().timeIntervalSince($0.at) > Self.cacheLifetime }
        return cache.last { $0.url == url }.map { ($0.title, $0.summary) }
    }

    private func remember(_ url: URL, title: String, summary: String) {
        cache.removeAll { $0.url == url }
        cache.append((url, title, summary, now()))
        if cache.count > Self.cacheLimit { cache.removeFirst(cache.count - Self.cacheLimit) }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.timeoutIntervalForRequest = 8
        configuration.httpAdditionalHeaders = ["Accept": "text/html,application/xhtml+xml"]
        return URLSession(configuration: configuration)
    }()

    static func download(_ url: URL) async -> Result<String, FailureReason> { await download(url, session: session) }

    static func download(_ url: URL, session: URLSession) async -> Result<String, FailureReason> {
        guard LinkSummaryRules.fetchable(url.absoluteString) != nil else { return .failure(FailureReason("That link cannot be fetched for a preview.")) }
        do {
            let (bytes, response) = try await session.bytes(from: url, delegate: SummaryRedirectPolicy())
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                return .failure(FailureReason("The page answered with status \((response as? HTTPURLResponse)?.statusCode ?? 0)."))
            }
            guard (http.mimeType ?? "text/html").contains("html") else { return .failure(FailureReason("That link isn't a web page.")) }
            guard let final = http.url, LinkSummaryRules.fetchable(final.absoluteString) != nil else { return .failure(FailureReason("The link redirected somewhere Flare won't fetch.")) }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count >= LinkSummaryRules.maxHTMLBytes { break }
            }
            return .success(String(decoding: data, as: UTF8.self))
        } catch {
            return .failure(FailureReason("Couldn't load the page: \(error.localizedDescription)"))
        }
    }
}

/// Validate each hop before URLSession sends it. Checking only the final URL is too late.
private final class SummaryRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        guard let url = request.url, LinkSummaryRules.fetchable(url.absoluteString) != nil,
              !(response.url?.scheme == "https" && url.scheme != "https") else { completionHandler(nil); return }
        completionHandler(request)
    }
}
