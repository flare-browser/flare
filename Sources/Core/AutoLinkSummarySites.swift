import Foundation

/// Automatic link previews: the fixed list of sites whose pages may preview a link after a short hover, with no key held.
/// The list is deliberately small and explicit: result and discussion pages made of links to other sites. Nothing outside
/// it ever previews automatically, whatever a page's script asks for; Shift-hover still works everywhere.
enum AutoLinkSummarySites {
    struct Site: Equatable, Identifiable {
        let id: String
        let title: String
        /// Exact host names, or ".example.org" for that domain and every subdomain.
        let hosts: [String]
        /// Only pages whose path starts with this (a search page, not a site's home page); empty for every page.
        let pathPrefix: String
        /// Whether links back to the same site (comment threads, article links) may preview too.
        let previewsSameSiteLinks: Bool
    }

    static let catalog: [Site] = [
        Site(id: "google-search", title: "Google Search results", hosts: ["www.google.com"], pathPrefix: "/search", previewsSameSiteLinks: false),
        Site(id: "duckduckgo", title: "DuckDuckGo results", hosts: ["duckduckgo.com"], pathPrefix: "/", previewsSameSiteLinks: false),
        Site(id: "bing-search", title: "Bing results", hosts: ["www.bing.com"], pathPrefix: "/search", previewsSameSiteLinks: false),
        Site(id: "hacker-news", title: "Hacker News", hosts: ["news.ycombinator.com"], pathPrefix: "", previewsSameSiteLinks: false),
        Site(id: "lobsters", title: "Lobsters", hosts: ["lobste.rs"], pathPrefix: "", previewsSameSiteLinks: false),
        Site(id: "reddit", title: "Reddit", hosts: ["www.reddit.com", "old.reddit.com"], pathPrefix: "", previewsSameSiteLinks: false),
        Site(id: "wikipedia", title: "Wikipedia", hosts: [".wikipedia.org"], pathPrefix: "/wiki/", previewsSameSiteLinks: true),
    ]

    /// Every site, for settings that have not chosen yet.
    static var defaultIDs: [String] { catalog.map(\.id) }

    /// Known sites only, once each, in catalog order. Unknown names (a site removed from a later Flare) are dropped.
    static func sanitized(_ ids: [String]) -> [String] {
        let wanted = Set(ids)
        return catalog.map(\.id).filter(wanted.contains)
    }

    /// The enabled site that may preview links on this page, or nil. Pages must be https.
    static func site(for page: URL?, enabled ids: [String]) -> Site? {
        guard let page, page.scheme?.lowercased() == "https", let host = page.host?.lowercased() else { return nil }
        let wanted = Set(ids)
        return catalog.first { site in
            wanted.contains(site.id) && site.matches(host: host) && (site.pathPrefix.isEmpty || page.path.hasPrefix(site.pathPrefix))
        }
    }

    /// Whether the page may preview this link automatically: an enabled site, and a link it is meant to preview.
    static func permits(page: URL?, link: URL, enabled ids: [String]) -> Bool {
        guard let site = site(for: page, enabled: ids) else { return false }
        if !site.previewsSameSiteLinks, let pageHost = page?.host?.lowercased(), let linkHost = link.host?.lowercased(), pageHost == linkHost { return false }
        return true
    }

    /// Hovering a link this long (milliseconds) with no key held asks for its preview.
    static let dwell = 700
    /// Automatic previews one loaded page may request. Shift-hover is not counted.
    static let maxPerPage = 12

    /// What the page script needs to apply the same rule locally; the engine checks again before fetching.
    static func scriptConfiguration(automatic: Bool, enabled ids: [String]) -> String {
        let wanted = Set(ids)
        let rules: [[String: Any]] = automatic ? catalog.filter { wanted.contains($0.id) }.map {
            ["hosts": $0.hosts, "path": $0.pathPrefix, "same": $0.previewsSameSiteLinks]
        } : []
        let object: [String: Any] = ["auto": automatic && !rules.isEmpty, "rules": rules, "dwell": dwell, "max": maxPerPage]
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }
}

extension AutoLinkSummarySites.Site {
    func matches(host: String) -> Bool {
        hosts.contains { $0.hasPrefix(".") ? (host.hasSuffix($0) && host.count > $0.count) : host == $0 }
    }
}
