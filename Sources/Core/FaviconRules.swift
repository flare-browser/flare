import CoreGraphics
import Foundation
import ImageIO

/// What a tab's icon slot shows. The monogram letter and the "no page yet" case live here so the view only switches.
enum FaviconStyle: Equatable {
    /// The site's own icon, loaded after a real page visit.
    case image
    /// No icon (restored and not yet loaded, no icon declared, or it failed a bound): the site name's first letter.
    case monogram(String)
    /// No icon, and the address is this Mac, a numeric address or a local-network name: a network symbol, since
    /// "1" from 127.0.0.1 says nothing.
    case local
    /// A tab with no address.
    case blank
    /// A blank New Tab (Flare start page or a Chromium landing page): the Flare mark, never a letter or a globe.
    case startPage

    static func resolve(hasImage: Bool, host: String?, blankTab: Bool = false) -> FaviconStyle {
        if hasImage { return .image }
        if blankTab { return .startPage }
        guard let host, !host.isEmpty else { return .blank }
        if !FaviconRules.isPublicHost(host) { return .local }
        guard let first = siteName(host).first else { return .blank }
        return .monogram(String(first).uppercased())
    }

    /// The label that names the site: "docs.github.com" gives "github", "bbc.co.uk" gives "bbc".
    static func siteName(_ host: String) -> String {
        var labels = host.lowercased().split(separator: ".").map(String.init)
        if labels.first == "www" { labels.removeFirst() }
        guard labels.count >= 2 else { return labels.first ?? "" }
        let secondLevel = ["co", "com", "org", "net", "ac", "gov", "edu", "ne", "or"]
        if labels.count >= 3, labels[labels.count - 1].count == 2, secondLevel.contains(labels[labels.count - 2]) {
            return labels[labels.count - 3]
        }
        return labels[labels.count - 2]
    }

    /// A stable hue in 0..<1 for a site, so monograms of different sites are told apart at a glance.
    static func hue(for host: String) -> Double {
        var hash: UInt32 = 5381
        for byte in siteName(host).utf8 { hash = (hash &* 33) &+ UInt32(byte) }
        return Double(hash % 360) / 360
    }
}

/// One `<link rel~=icon>` element as the page declared it. Every field is untrusted page text.
struct FaviconLink: Decodable, Equatable {
    var href: String?
    var rel: String?
    var sizes: String?
    var type: String?

    init(href: String?, rel: String? = "icon", sizes: String? = nil, type: String? = nil) {
        self.href = href; self.rel = rel; self.sizes = sizes; self.type = type
    }
}

struct FaviconCandidate: Equatable {
    let url: URL
    /// False for the same-origin `/favicon.ico` fallback.
    let declared: Bool
    /// The bytes of a `data:` icon the page embedded; nothing is requested for it.
    var inline: Data? = nil
}

enum FaviconFailure: Error, Equatable {
    case refusedRedirect
    case status(Int)
    case tooLarge
    case undecodable
    /// Transport error or timeout. Never cached: the next visit may succeed.
    case network
    case cancelled
    /// Answered from the negative cache without a request.
    case cachedMissing

    /// True when the server definitively has no usable icon at that address, so asking again soon is wasted work.
    var isDefinitive: Bool {
        switch self {
        case .status(let code): return (400..<500).contains(code) && code != 408 && code != 429
        case .tooLarge, .undecodable: return true
        case .refusedRedirect, .network, .cancelled, .cachedMissing: return false
        }
    }
}

enum FaviconRules {
    /// Bytes read from the wire per icon, counted after content decoding.
    static let maxTransferBytes = 256 * 1024
    /// Largest accepted source edge. Dimensions are read from the header before any pixels are decoded.
    static let maxSourcePixels = 512
    /// Longest edge of the stored bitmap (32 pt at 2x).
    static let renderPixels = 64
    static let preferredPixels = 32
    static let maxFrames = 16
    static let maxLinks = 16
    /// Requests per page visit: up to three declared icons plus the `/favicon.ico` fallback.
    static let maxAttempts = 4
    static let maxRedirects = 3
    static let maxURLBytes = 2048
    static let maxLinksJSONBytes = 512 * 1024
    /// A `data:` icon is read only up to this many characters of its address.
    static let maxInlineURLBytes = 96 * 1024

    private static let imageTypes: Set<String> = [
        "public.png", "public.jpeg", "com.compuserve.gif", "com.microsoft.ico", "com.microsoft.bmp", "org.webmproject.webp",
    ]

    // MARK: Declarations

    /// Parses the JSON the page script returned. Page text never reaches an address without passing `candidates`.
    static func parseLinks(_ json: String) -> Result<[FaviconLink], FailureReason> {
        guard json.utf8.count <= maxLinksJSONBytes else { return .failure(FailureReason("The icon list is too large.")) }
        do { return .success(Array(try JSONDecoder().decode([FaviconLink].self, from: Data(json.utf8)).prefix(maxLinks))) }
        catch { return .failure(FailureReason("The icon list is not valid.")) }
    }

    /// Icons to try, best first, each already allowed for `pageURL`. Declared raster icons come first, then vector
    /// (SVG) icons, which only some systems can draw, then the same-origin `/favicon.ico`. An icon embedded as a
    /// `data:` address is decoded from the page's own text without a request.
    static func candidates(pageURL: URL, links: [FaviconLink]) -> [FaviconCandidate] {
        guard let page = WebOrigin(url: pageURL) else { return [] }
        var seen = Set<String>()
        var ranked: [(score: Double, order: Int, candidate: FaviconCandidate)] = []
        for (order, link) in links.prefix(maxLinks).enumerated() {
            guard isIconRelation(link.rel), let href = link.href?.trimmingCharacters(in: .whitespacesAndNewlines), !href.isEmpty else { continue }
            if href.lowercased().hasPrefix("data:") {
                guard let bytes = inlineImage(href), let url = URL(string: "data:icon;\(order)"), seen.insert(href).inserted else { continue }
                let vector = href.lowercased().hasPrefix("data:image/svg")
                ranked.append((score(sizes: link.sizes) + (vector ? 10 : 0), order, FaviconCandidate(url: url, declared: true, inline: bytes)))
                continue
            }
            guard href.utf8.count <= maxURLBytes,
                  let resolved = URL(string: href, relativeTo: pageURL)?.absoluteURL,
                  var parts = URLComponents(url: resolved, resolvingAgainstBaseURL: false)
            else { continue }
            parts.fragment = nil
            guard let url = parts.url, allows(url, from: page), seen.insert(url.absoluteString).inserted else { continue }
            ranked.append((score(sizes: link.sizes) + (isVector(link, url) ? 10 : 0), order, FaviconCandidate(url: url, declared: true)))
        }
        ranked.sort { ($0.score, $0.order) < ($1.score, $1.order) }
        var result = ranked.prefix(maxAttempts - 1).map(\.candidate)
        if let ico = URL(string: "\(page)/favicon.ico"), seen.insert(ico.absoluteString).inserted { result.append(FaviconCandidate(url: ico, declared: false)) }
        return result
    }

    private static func isIconRelation(_ rel: String?) -> Bool {
        let tokens = (rel ?? "").lowercased().split(whereSeparator: \.isWhitespace)
        return tokens.contains { $0 == "icon" || $0 == "apple-touch-icon" || $0 == "apple-touch-icon-precomposed" }
    }

    private static func isVector(_ link: FaviconLink, _ url: URL) -> Bool {
        (link.type ?? "").lowercased().contains("svg") || url.path.lowercased().hasSuffix(".svg")
    }

    /// The bytes of a `data:image/…` address (base64 or percent-encoded), within the transfer bound.
    static func inlineImage(_ href: String) -> Data? {
        guard href.utf8.count <= maxInlineURLBytes, let comma = href.firstIndex(of: ",") else { return nil }
        let header = href[href.index(href.startIndex, offsetBy: 5)..<comma].lowercased()
        guard header.hasPrefix("image/") else { return nil }
        let payload = String(href[href.index(after: comma)...])
        let data: Data?
        if header.hasSuffix(";base64") {
            data = Data(base64Encoded: payload.filter { !$0.isWhitespace })
        } else {
            data = payload.removingPercentEncoding.map { Data($0.utf8) }
        }
        guard let data, !data.isEmpty, data.count <= maxTransferBytes else { return nil }
        return data
    }

    /// Whether undecodable bytes look like an SVG document (decoded by the engine where the system can draw it).
    static func looksLikeSVG(_ data: Data) -> Bool {
        guard data.count <= maxTransferBytes else { return false }
        let head = String(decoding: data.prefix(1024), as: UTF8.self).lowercased()
        return head.contains("<svg")
    }

    /// Lower is better: distance (in octaves) of the best declared size from the preferred one, undersized icons
    /// penalised. An icon that declares no size ranks between a near match and a poor one.
    private static func score(sizes: String?) -> Double {
        let edges = (sizes ?? "").lowercased().split(whereSeparator: \.isWhitespace).compactMap { token -> Int? in
            let sides = token.split(whereSeparator: { $0 == "x" || $0 == "×" }).compactMap { Int($0) }
            return sides.count == 2 ? sides.max() : nil
        }.filter { $0 > 0 }
        guard !edges.isEmpty else { return 0.8 }
        return edges.map { edge -> Double in
            let octaves = log2(Double(edge) / Double(preferredPixels))
            return octaves < 0 ? -octaves * 1.5 : octaves
        }.min() ?? 0.8
    }

    // MARK: Network policy

    /// Whether an icon address may be requested for a page. Same-origin always; cross-origin only to a public host;
    /// never a downgrade from an https page, never credentials in the address, never a non-http(s) scheme.
    static func allows(_ url: URL, from page: WebOrigin) -> Bool {
        guard url.absoluteString.utf8.count <= maxURLBytes, let target = WebOrigin(url: url) else { return false }
        if page.scheme == "https", target.scheme != "https" { return false }
        return target == page || isPublicHost(target.host)
    }

    /// A redirect hop obeys the same rules as the first request, never leaves https, and is counted.
    static func allowsRedirect(from: URL, to: URL, page: WebOrigin, hop: Int) -> Bool {
        guard hop <= maxRedirects, allows(to, from: page) else { return false }
        return from.scheme?.lowercased() != "https" || to.scheme?.lowercased() == "https"
    }

    /// Host-name classification only: an IPv4 literal outside the reserved ranges, or a qualified name that is not in
    /// a local-only suffix. It cannot see what a name resolves to (see FaviconLoader's stated limitations).
    static func isPublicHost(_ host: String) -> Bool {
        if host.contains(":") { return isPublicIPv6(host) }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        let labels = name.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard labels.count >= 2, let last = labels.last else { return false }
        if last.allSatisfy(\.isNumber) {
            let octets = labels.compactMap { Int($0) }
            return labels.count == 4 && octets.count == 4 && !isReservedIPv4(octets)
        }
        return !localSuffixes.contains(last)
    }

    /// An IPv6 literal (bracketed or not) outside the unspecified, loopback, link-local, unique-local, multicast,
    /// documentation and IPv4-mapped/compatible ranges (a mapped address is judged as the IPv4 address it carries).
    static func isPublicIPv6(_ host: String) -> Bool {
        var text = host
        if text.hasPrefix("["), text.hasSuffix("]") { text = String(text.dropFirst().dropLast()) }
        if let zone = text.firstIndex(of: "%") { text = String(text[..<zone]) }
        guard let bytes = ipv6Bytes(text) else { return false }
        if bytes[0..<10].allSatisfy({ $0 == 0 }) {
            if bytes[10] == 0xff, bytes[11] == 0xff { return !isReservedIPv4(bytes[12..<16].map(Int.init)) }
            return false
        }
        if bytes[0] == 0xff { return false }
        if bytes[0] & 0xfe == 0xfc { return false }
        if bytes[0] == 0xfe, bytes[1] & 0xc0 == 0x80 { return false }
        if bytes[0] == 0x20, bytes[1] == 0x01, bytes[2] == 0x0d, bytes[3] == 0xb8 { return false }
        return true
    }

    /// The 16 bytes of an IPv6 address in text form, or nil.
    static func ipv6Bytes(_ text: String) -> [UInt8]? {
        let halves = text.components(separatedBy: "::")
        guard halves.count <= 2, !text.isEmpty else { return nil }
        func groups(_ part: String) -> [UInt16]? {
            if part.isEmpty { return [] }
            var out: [UInt16] = []
            let pieces = part.split(separator: ":", omittingEmptySubsequences: false)
            for (index, piece) in pieces.enumerated() {
                if index == pieces.count - 1, piece.contains(".") {
                    let octets = piece.split(separator: ".", omittingEmptySubsequences: false).compactMap { UInt8($0) }
                    guard octets.count == 4 else { return nil }
                    out.append(UInt16(octets[0]) << 8 | UInt16(octets[1]))
                    out.append(UInt16(octets[2]) << 8 | UInt16(octets[3]))
                } else {
                    guard (1...4).contains(piece.count), let value = UInt16(piece, radix: 16) else { return nil }
                    out.append(value)
                }
            }
            return out
        }
        guard let head = groups(halves[0]) else { return nil }
        var all = head
        if halves.count == 2 {
            guard let tail = groups(halves[1]), head.count + tail.count < 8 else { return nil }
            all += Array(repeating: 0, count: 8 - head.count - tail.count) + tail
        }
        guard all.count == 8 else { return nil }
        return all.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xff)] }
    }

    private static let localSuffixes: Set<String> = ["localhost", "local", "internal", "lan", "home", "corp", "intranet", "private", "arpa"]

    private static func isReservedIPv4(_ o: [Int]) -> Bool {
        switch (o[0], o[1], o[2]) {
        case (0, _, _), (10, _, _), (127, _, _), (169, 254, _), (192, 168, _), (192, 0, 0): return true
        case (100, 64...127, _), (172, 16...31, _), (198, 18...19, _): return true
        default: return o[0] >= 224
        }
    }

    // MARK: Decoding

    /// Decodes untrusted bytes into a bounded bitmap: a known raster type, every examined frame within
    /// `maxSourcePixels`, the frame closest to the preferred size, scaled to at most `renderPixels`.
    static func decode(_ data: Data) -> Result<CGImage, FaviconFailure> {
        guard data.count <= maxTransferBytes else { return .failure(.tooLarge) }
        let options = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, options),
              let type = CGImageSourceGetType(source) as String?, imageTypes.contains(type),
              CGImageSourceGetStatus(source) == .statusComplete
        else { return .failure(.undecodable) }
        var best: (index: Int, edge: Int)?
        var oversized = false
        for index in 0..<min(CGImageSourceGetCount(source), maxFrames) {
            guard let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
                  width > 0, height > 0 else { continue }
            let edge = max(width, height)
            guard edge <= maxSourcePixels else { oversized = true; continue }
            let distance = edge >= preferredPixels ? edge - preferredPixels : (preferredPixels - edge) * 2
            if let current = best {
                let held = current.edge >= preferredPixels ? current.edge - preferredPixels : (preferredPixels - current.edge) * 2
                if distance >= held { continue }
            }
            best = (index, edge)
        }
        guard let frame = best else { return .failure(oversized ? .tooLarge : .undecodable) }
        let thumbnail: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(frame.edge, renderPixels),
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, frame.index, thumbnail as CFDictionary) else { return .failure(.undecodable) }
        return .success(image)
    }
}

/// A bounded in-memory icon cache shared by every tab, keyed by the icon's address. The request carries no user state
/// (no cookies, credentials or referrer), so the address alone determines the result. Entries expire; a definite miss
/// is remembered for a shorter time so a site without an icon is not asked on every navigation.
final class FaviconCache {
    enum Entry { case image(CGImage), missing }

    private struct Stored { let entry: Entry; let expires: Date }

    let capacity: Int
    private let imageLifetime: TimeInterval
    private let missingLifetime: TimeInterval
    private let now: () -> Date
    private var entries: [String: Stored] = [:]
    /// Least recently used first.
    private var order: [String] = []

    init(capacity: Int = 128, imageLifetime: TimeInterval = 3600, missingLifetime: TimeInterval = 300, now: @escaping () -> Date = Date.init) {
        self.capacity = max(1, capacity)
        self.imageLifetime = imageLifetime
        self.missingLifetime = missingLifetime
        self.now = now
    }

    var count: Int { entries.count }

    func lookup(_ url: URL) -> Entry? {
        let key = url.absoluteString
        guard let stored = entries[key] else { return nil }
        guard stored.expires > now() else { remove(key); return nil }
        touch(key)
        return stored.entry
    }

    func store(_ entry: Entry, for url: URL) {
        let key = url.absoluteString
        let lifetime: TimeInterval
        switch entry { case .image: lifetime = imageLifetime; case .missing: lifetime = missingLifetime }
        entries[key] = Stored(entry: entry, expires: now().addingTimeInterval(lifetime))
        touch(key)
        while order.count > capacity { remove(order[0]) }
    }

    private func touch(_ key: String) {
        order.removeAll { $0 == key }
        order.append(key)
    }

    private func remove(_ key: String) {
        entries[key] = nil
        order.removeAll { $0 == key }
    }
}


/// Bounds script-driven icon refreshes independently of the global fetch concurrency limit.
/// A new document gets a new budget; duplicate declaration messages still consume a read slot.
struct FaviconUpdateBudget {
    static let limit = 32
    private var started: Date?
    private var count = 0
    mutating func take(at now: Date) -> Bool {
        if started == nil || now.timeIntervalSince(started!) >= 60 {
            started = now; count = 0
        }
        guard count < Self.limit else { return false }
        count += 1
        return true
    }
}
