import Foundation

/// scheme + host + port of an http(s) page, normalised the way `location.origin` reports it:
/// lowercase scheme, lowercase punycode host, default port omitted.
struct WebOrigin: Hashable, CustomStringConvertible {
    let scheme: String
    let host: String
    /// nil for the scheme's default port (80 for http, 443 for https).
    let port: Int?

    var description: String { "\(scheme)://\(host)\(port.map { ":\($0)" } ?? "")" }

    /// Accepts an origin or any http(s) address; path, query and fragment are ignored.
    static func parse(_ text: String) -> Result<WebOrigin, FailureReason> {
        func fail(_ reason: String) -> Result<WebOrigin, FailureReason> { .failure(FailureReason(reason)) }
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return fail("Enter a site address such as https://example.com.") }
        guard let components = URLComponents(string: trimmed), let scheme = components.scheme?.lowercased() else {
            return fail("“\(trimmed)” is not a web address. Start it with http:// or https://.")
        }
        guard scheme == "http" || scheme == "https" else { return fail("Use an http:// or https:// site address.") }
        guard components.user == nil, components.password == nil else { return fail("Remove the user name and password from the address.") }
        guard let encoded = components.encodedHost?.lowercased(), !encoded.isEmpty else { return fail("The address has no host name.") }
        if encoded.hasPrefix("[") { return fail("IPv6 addresses are not supported.") }
        guard let host = validHost(encoded) else { return fail("“\(encoded)” is not a valid host name.") }
        var port: Int?
        if let given = components.port {
            guard (1...65535).contains(given) else { return fail("The port must be between 1 and 65535.") }
            port = given == (scheme == "https" ? 443 : 80) ? nil : given
        }
        return .success(WebOrigin(scheme: scheme, host: host, port: port))
    }

    /// The origin of a page URL; nil for anything that is not an ordinary http(s) page.
    init?(url: URL?) {
        guard let url, case .success(let origin) = Self.parse(url.absoluteString) else { return nil }
        self = origin
    }

    private init(scheme: String, host: String, port: Int?) {
        self.scheme = scheme; self.host = host; self.port = port
    }

    private static func validHost(_ host: String) -> String? {
        guard host.utf8.count <= 253 else { return nil }
        var labels = host.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        if labels.last == "" { labels.removeLast() }          // one trailing dot is kept: location.origin keeps it
        guard !labels.isEmpty, labels.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 63 }) else { return nil }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789-_")
        guard host.unicodeScalars.allSatisfy({ $0 == "." || allowed.contains($0) }) else { return nil }
        // A numeric last label is an IPv4 form the browser would rewrite; accept only the plain dotted quad.
        if let last = labels.last, last.allSatisfy(\.isNumber) || last.hasPrefix("0x") {
            let octets = labels.compactMap { label in Int(label).flatMap { String($0) == label && (0...255).contains($0) ? $0 : nil } }
            guard labels.count == 4, octets.count == 4 else { return nil }
        }
        return host
    }
}

