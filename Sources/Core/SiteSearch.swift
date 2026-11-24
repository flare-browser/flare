import Foundation

/// A keyword search: typing the keyword, a space (or Tab) and a query searches one site. The template is an
/// http(s) address with `%s` where the query goes.
struct SiteSearch: Codable, Equatable, Identifiable {
    static let placeholder = "%s"
    static let maxCount = 40

    var id = UUID()
    var name: String
    var keyword: String
    var template: String

    static let defaults: [SiteSearch] = [
        SiteSearch(name: "YouTube", keyword: "yt", template: "https://www.youtube.com/results?search_query=%s"),
        SiteSearch(name: "Wikipedia", keyword: "wiki", template: "https://en.wikipedia.org/w/index.php?search=%s"),
        SiteSearch(name: "GitHub", keyword: "gh", template: "https://github.com/search?q=%s"),
        SiteSearch(name: "Maps", keyword: "maps", template: "https://maps.apple.com/?q=%s"),
    ]

    /// The search address for `query`, nil when the template does not produce an http(s) address.
    func url(for query: String) -> URL? {
        guard let encoded = SearchEngine.encode(query),
              let url = URL(string: template.replacingOccurrences(of: Self.placeholder, with: encoded)),
              AddressResolver.allowedSchemes.contains(url.scheme?.lowercased() ?? ""), url.host?.isEmpty == false else { return nil }
        return url
    }

    /// The site's front page, offered when only the keyword was typed.
    var homeURL: URL? {
        guard let probe = url(for: ""), var components = URLComponents(url: probe, resolvingAgainstBaseURL: false) else { return nil }
        components.path = "/"; components.query = nil; components.fragment = nil
        return components.url
    }

    /// Checks a new or edited entry against the others (keywords are unique, case-insensitively).
    static func validate(name: String, keyword: String, template: String, id: UUID = UUID(), among others: [SiteSearch]) -> Result<SiteSearch, FailureReason> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let template = template.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return .failure(FailureReason("Enter a name.")) }
        guard !keyword.isEmpty, keyword.count <= 24, !keyword.contains(where: \.isWhitespace) else {
            return .failure(FailureReason("Enter a keyword of up to 24 characters with no spaces."))
        }
        guard template.contains(placeholder) else { return .failure(FailureReason("Put %s in the address where the search goes.")) }
        let entry = SiteSearch(id: id, name: String(name.prefix(60)), keyword: keyword, template: String(template.prefix(2048)))
        guard entry.url(for: "test") != nil else { return .failure(FailureReason("The address must start with http:// or https://.")) }
        if others.contains(where: { $0.id != id && $0.keyword == keyword }) {
            return .failure(FailureReason("“\(keyword)” is already the keyword of another search."))
        }
        return .success(entry)
    }

    /// Drops invalid or duplicate entries from a stored list.
    static func sanitized(_ list: [SiteSearch]) -> [SiteSearch] {
        var out: [SiteSearch] = []
        for entry in list.prefix(maxCount) {
            if case .success(let clean) = validate(name: entry.name, keyword: entry.keyword, template: entry.template, id: entry.id, among: out) {
                out.append(clean)
            }
        }
        return out
    }

    /// The entry whose keyword starts `text`, and the query after it ("yt cats" → YouTube, "cats"). The query is
    /// empty when only the keyword (optionally followed by spaces) was typed.
    static func match(_ text: String, in list: [SiteSearch]) -> (search: SiteSearch, query: String)? {
        let trimmedLeading = text.drop(while: \.isWhitespace)
        let keyword = trimmedLeading.prefix(while: { !$0.isWhitespace }).lowercased()
        guard !keyword.isEmpty, let entry = list.first(where: { $0.keyword == keyword }) else { return nil }
        let rest = trimmedLeading.dropFirst(keyword.count)
        if rest.isEmpty { return (entry, "") }
        guard rest.first?.isWhitespace == true else { return nil }
        return (entry, rest.trimmingCharacters(in: .whitespacesAndNewlines))
    }
}

/// Search suggestions from an OpenSearch-style answer: `["query", ["suggestion", …], …]`.
enum SearchSuggestions {
    static let maxShown = 5

    static func parse(_ data: Data, excluding query: String) -> [String] {
        guard let array = (try? JSONSerialization.jsonObject(with: data)) as? [Any], array.count >= 2,
              let list = array[1] as? [Any] else { return [] }
        let typed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var seen = Set<String>()
        var out: [String] = []
        for case let text as String in list {
            let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(200))
            let key = clean.lowercased()
            guard !clean.isEmpty, key != typed, seen.insert(key).inserted else { continue }
            out.append(clean)
            if out.count == maxShown { break }
        }
        return out
    }

    /// Whether typed text is worth asking about: not empty, not an address, not a keyword search, not too long.
    static func shouldRequest(_ text: String, siteSearches: [SiteSearch]) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !trimmed.isEmpty && trimmed.count <= 200 && AddressResolver.address(trimmed) == nil
            && SiteSearch.match(trimmed, in: siteSearches) == nil
    }
}

/// Instant Links: Shift-Return in the command bar opens the top web result for what was typed instead of a results
/// page. DuckDuckGo answers a query that starts with "\\" with a redirect to its first result, so Flare needs no
/// scraping and no key; the query goes to DuckDuckGo whatever the default engine is (Settings says so).
enum InstantLink {
    static func url(for query: String) -> URL? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, AddressResolver.address(text) == nil else { return nil }
        var components = URLComponents(string: "https://duckduckgo.com/")!
        components.queryItems = [URLQueryItem(name: "q", value: "\\" + text)]
        return components.url
    }
}


extension InstantLink {
    /// Semicolons and newlines separate explicit queries. No heuristic splits commas or "and".
    /// Each entry uses the same documented DuckDuckGo top-result redirect as a single query.
    static let maxQueries = 8
    static func queries(in text: String) -> [String] {
        text.components(separatedBy: CharacterSet(charactersIn: ";\n"))
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    static func batch(_ text: String) -> Result<[(query: String, url: URL)], FailureReason> {
        guard text.count <= AddressResolver.maxInputLength else { return .failure(FailureReason("That search is too long.")) }
        let queries = queries(in: text)
        guard !queries.isEmpty else { return .failure(FailureReason("Enter a search.")) }
        guard queries.count <= maxQueries else { return .failure(FailureReason("Use at most \(maxQueries) searches at once.")) }
        var result: [(String, URL)] = []
        for query in queries {
            guard let url = url(for: query) else { return .failure(FailureReason("Instant Links needs searches, not website addresses.")) }
            result.append((query, url))
        }
        return .success(result)
    }
}

extension BrowserModel {
    /// One transaction: either the entire result folder fits or the model is unchanged.
    mutating func addInstantLinkFolder(_ items: [(query: String, url: URL)], in workspace: UUID) throws -> UUID {
        guard let w = index(of: workspace) else { throw ModelError.unknownWorkspace }
        guard (2...InstantLink.maxQueries).contains(items.count) else { throw ModelError.wrongLocation }
        guard workspaces[w].pinnedPages.count + items.count <= Self.maxPinnedPerWorkspace else {
            throw ModelError.limitReached("\(Self.maxPinnedPerWorkspace) pinned pages per workspace")
        }
        guard items.allSatisfy({ SessionSanitizer.persistableURL($0.url) != nil }) else { throw ModelError.unusableURL }
        var draft = self
        let folder = try draft.createFolder(name: "Instant Links", in: workspace)
        let pages = items.map { PinNode.page(SavedPage(id: UUID(), url: $0.url.absoluteString, title: $0.query)) }
        draft.workspaces[w].pinTree.withFolder(folder) { $0.children = pages }
        self = draft
        return folder
    }
}
