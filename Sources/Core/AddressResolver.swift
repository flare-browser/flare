import Foundation

/// Turns whatever the user typed in the address bar into a loadable URL.
/// Only http(s) and about:blank are ever produced; anything else becomes a search.
enum AddressResolver {
    static let allowedSchemes: Set<String> = ["http", "https"]
    static let maxInputLength = 4096

    /// Navigable address, a keyword search ("yt cats"), or a search on `engine` when the text is neither.
    static func resolve(_ raw: String, engine: SearchEngine = .google, siteSearches: [SiteSearch] = []) -> URL? {
        if let direct = address(raw) { return direct }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // A keyword alone ("maps") stays an ordinary search; it needs a query after it.
        if text.count <= maxInputLength, let (site, query) = SiteSearch.match(text, in: siteSearches), !query.isEmpty,
           let url = site.url(for: query) { return url }
        return searchURL(for: text, engine: engine)
    }

    /// The URL the text addresses directly (a URL, host or `about:blank`), or nil if it would be a search.
    static func address(_ raw: String) -> URL? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= maxInputLength else { return nil }
        if text == "about:blank" { return URL(string: text) }

        if let scheme = explicitScheme(of: text) {
            guard allowedSchemes.contains(scheme), let url = URL(string: text), url.host?.isEmpty == false else { return nil }
            return url
        }
        return hostURL(for: text)
    }

    static func searchURL(for query: String, engine: SearchEngine = .google) -> URL? {
        guard !query.isEmpty, query.count <= maxInputLength else { return nil }
        return engine.searchURL(for: query)
    }

    private static func explicitScheme(of text: String) -> String? {
        guard let range = text.range(of: "^[A-Za-z][A-Za-z0-9+.\\-]*://", options: .regularExpression) else { return nil }
        return String(text[range].dropLast(3)).lowercased()
    }

    private static func hostURL(for text: String) -> URL? {
        guard text.unicodeScalars.allSatisfy({ !CharacterSet.whitespacesAndNewlines.contains($0) && !CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        guard var components = URLComponents(string: "https://" + text),
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil
        else { return nil }

        let local = host == "localhost" || host.hasSuffix(".local") || isIPv4(host) || host.contains(":")
        guard local || looksLikeDomain(host) else { return nil }
        components.scheme = local ? "http" : "https"
        return components.url
    }

    private static func isIPv4(_ host: String) -> Bool {
        let parts = host.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count == 4 && parts.allSatisfy { Int($0).map { (0...255).contains($0) } ?? false }
    }

    private static func looksLikeDomain(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, let tld = labels.last else { return false }
        guard tld.count >= 2, tld.allSatisfy({ $0.isLetter || $0 == "-" || $0.isNumber }), tld.contains(where: \.isLetter)
        else { return false }
        return labels.allSatisfy { !$0.isEmpty && !$0.hasPrefix("-") && !$0.hasSuffix("-") }
    }
}
