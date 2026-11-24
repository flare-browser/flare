import Foundation

/// Links that point at highlighted text ("Shared Quotes"), and copied links without tracking parameters.
enum SharedQuote {
    /// Query parameters that only identify a campaign or a click; copied links leave them out.
    static let trackerNames: Set<String> = ["fbclid", "gclid", "dclid", "gbraid", "wbraid", "msclkid", "mc_cid", "mc_eid",
                                            "igshid", "yclid", "twclid", "ttclid", "_hsenc", "_hsmi", "mkt_tok", "oly_anon_id", "oly_enc_id", "vero_id"]

    static func isTracker(_ name: String) -> Bool {
        let lower = name.lowercased()
        return lower.hasPrefix("utm_") || trackerNames.contains(lower)
    }

    /// The address without tracking parameters (other parameters keep their order and spelling).
    static func removingTrackers(_ address: String) -> String {
        guard var components = URLComponents(string: address), let items = components.queryItems, !items.isEmpty else { return address }
        let kept = items.filter { !isTracker($0.name) }
        guard kept.count != items.count else { return address }
        components.queryItems = kept.isEmpty ? nil : kept
        return components.string ?? address
    }

    /// Selections longer than this many words are linked by their first and last words (textStart,textEnd).
    static let wordsAtEachEnd = 4

    /// `address` with a text fragment that scrolls to and highlights `selection` in browsers that support it. Nil when
    /// the selection has no words. Any existing fragment is replaced.
    static func link(to address: String, highlighting selection: String) -> String? {
        let words = selection.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !words.isEmpty, var components = URLComponents(string: removingTrackers(address)) else { return nil }
        let directive: String
        if words.count <= wordsAtEachEnd * 2 + 1 {
            directive = encode(words.joined(separator: " "))
        } else {
            directive = encode(words.prefix(wordsAtEachEnd).joined(separator: " ")) + "," + encode(words.suffix(wordsAtEachEnd).joined(separator: " "))
        }
        components.fragment = nil
        guard let base = components.string else { return nil }
        return base + "#:~:text=" + directive
    }

    /// Percent-encodes everything but unreserved characters, so `-`, `&` and `,` (which separate fragment parts) are safe.
    static func encode(_ text: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "._~")
        return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    }

    /// The quotation Copy as Quote produces: the selected words (when any) and the page's link.
    static func quotation(title: String, address: String, selection: String?) -> String {
        let clean = removingTrackers(address)
        guard let selection = selection?.trimmingCharacters(in: .whitespacesAndNewlines), !selection.isEmpty,
              let link = link(to: clean, highlighting: selection) else { return PageLinkFormat.quote.string(title: title, url: clean) }
        let quoted = selection.split(separator: "\n", omittingEmptySubsequences: false).map { "> \($0)" }.joined(separator: "\n")
        return "\(quoted)\n> — \(title.replacingOccurrences(of: "\n", with: " ")) \(link)"
    }
}
