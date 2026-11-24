import Foundation

/// The one network fetch behind command bar search suggestions, shared by both browser shells. It runs off the main
/// thread (URLSession) and ends with its Task being cancelled.
enum SuggestionFetch {
    /// The body of a suggestion address; nil on any failure. No cookies, cache or credentials: a request carries only
    /// the typed text in its address.
    static func download(_ url: URL) async -> Data? {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 3)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count <= 64 * 1024 else { return nil }
        return data
    }
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        return URLSession(configuration: configuration)
    }()
}
