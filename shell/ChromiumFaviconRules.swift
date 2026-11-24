import AppKit
import CoreGraphics
import Foundation

/// The pure parts of Chromium site icons: turning the bare addresses `OnFaviconURLChange` reports into ranked links,
/// the bounded in-memory table, the rules for when a new declaration supersedes an older one, the plate an icon needs to
/// stay legible, the 2x downsample, and the `data:` form the Flare start page embeds.
///
/// Chromium reports only addresses: the `rel`, `sizes` and `type` the page declared are lost at that boundary, so the
/// shared rules (`FaviconRules.candidates`) used to see every address as an unsized plain icon and ranked by page order
/// alone. `links(from:page:)` recovers what the address itself says (apple-touch-icon, a size in the file name, SVG).
enum ChromiumFaviconRules {
    /// The largest icon the sidebar draws, in points; icons are kept at 2x of it (`FaviconRules.renderPixels` still bounds
    /// what the loader keeps on disk).
    static let displayPoints: CGFloat = 20
    static let displayScale = 2
    /// Icons held in memory per table (regular and private each).
    static let memoryCapacity = 256
    /// A start page tile embeds at most this many PNG bytes per icon.
    static let maxStartPageIconBytes = 12 * 1024
    /// Declared edges above this are dropped when any smaller icon exists: they cost bytes and add no sharpness at 2x.
    static let largestUsefulEdge = 256

    // MARK: Row selection and cache keys

    /// The address a sidebar row looks its icon up by: the live page's address when a page is open (it is what the icon was
    /// declared for), else the saved one. A blank live address does not hide the saved address of an unloaded row.
    static func rowAddress(live: String?, saved: String?) -> String? {
        if let live, !live.isEmpty { return live }
        return saved
    }

    /// A blank New Tab: no address, `about:blank`, Flare's start page or a Chromium landing page. These show the Flare mark.
    static func isBlankTab(_ address: String?) -> Bool {
        guard let address = address?.trimmingCharacters(in: .whitespacesAndNewlines), !address.isEmpty else { return true }
        return address.lowercased() == "about:blank" || FlareStartPage.isStartPageAddress(address) || FlareStartPage.isChromiumNewTabAddress(address)
    }

    /// The host without a leading `www.`: `www.example.com` and `example.com` share one icon.
    static func bareHost(_ host: String) -> String { host.hasPrefix("www.") ? String(host.dropFirst(4)) : host }

    /// Memory-table keys of an icon, exact origin first. The second is the per-host fallback shared by every scheme, port and
    /// `www.` variant of the site, so a row whose address differs from the declared page's still finds the cached icon.
    static func cacheKeys(for origin: WebOrigin) -> [String] { sharesSiteIcon(origin.host) ? [origin.description, "host:" + bareHost(origin.host)] : [origin.description] }

    /// Only a public named site shares one icon across ports and schemes; localhost and IP addresses host unrelated sites per port.
    static func sharesSiteIcon(_ host: String) -> Bool {
        host != "localhost" && !host.contains(":") && !host.allSatisfy { $0.isNumber || $0 == "." } && !host.hasSuffix(".local")
    }

    /// Other origins of the same site whose disk icon stands in when the exact origin has none (https first).
    static func siblingOrigins(of origin: WebOrigin) -> [WebOrigin] {
        let bare = bareHost(origin.host)
        guard sharesSiteIcon(origin.host) else { return [] }
        var found: [WebOrigin] = []
        for scheme in ["https", "http"] {
            for host in [bare, "www." + bare] {
                guard case .success(let candidate) = WebOrigin.parse("\(scheme)://\(host)"), candidate != origin, !found.contains(candidate) else { continue }
                found.append(candidate)
            }
        }
        return found
    }

    // MARK: Declarations

    /// Links for the addresses a page reported, in the order reported. An `http` address on an `https` page to a public host
    /// is upgraded to `https` (the page could not use it as it is, and the rules refuse a downgrade); an address that is not
    /// http(s) or `data:` is dropped. Sizes over `largestUsefulEdge` are dropped while a smaller or unsized icon exists.
    static func links(from addresses: [String], page: URL) -> [FaviconLink] {
        let pageScheme = page.scheme?.lowercased()
        var links: [(link: FaviconLink, edge: Int?)] = []
        for raw in addresses.prefix(FaviconRules.maxLinks) {
            var href = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let lower = href.lowercased()
            if lower.hasPrefix("data:") { links.append((FaviconLink(href: href, rel: "icon", sizes: nil, type: dataType(lower)), nil)); continue }
            guard lower.hasPrefix("http://") || lower.hasPrefix("https://"), let url = URL(string: href) else { continue }
            if pageScheme == "https", lower.hasPrefix("http://"), FaviconRules.isPublicHost(url.host ?? "") {
                href = "https://" + href.dropFirst("http://".count)
            }
            let name = url.lastPathComponent.lowercased()
            let touch = name.contains("apple-touch-icon")
            let edge = sizeHint(in: name) ?? (touch ? 180 : nil)
            let type = name.hasSuffix(".svg") ? "image/svg+xml" : nil
            links.append((FaviconLink(href: href, rel: touch ? "apple-touch-icon" : "icon", sizes: edge.map { "\($0)x\($0)" }, type: type), edge))
        }
        if links.contains(where: { ($0.edge ?? 0) <= largestUsefulEdge }) { links.removeAll { ($0.edge ?? 0) > largestUsefulEdge } }
        return links.map(\.link)
    }

    private static func dataType(_ lower: String) -> String? {
        guard let comma = lower.firstIndex(of: ","), lower.count > 5 else { return nil }
        let header = lower[lower.index(lower.startIndex, offsetBy: 5)..<comma]
        return header.split(separator: ";").first.map(String.init)
    }

    /// `32x32` or `180x180` in a file name (`favicon-32x32.png`, `apple-touch-icon-180x180.png`); the larger side.
    static func sizeHint(in name: String) -> Int? {
        let characters = Array(name)
        var best: Int?
        var index = 0
        while index < characters.count {
            guard characters[index].isNumber else { index += 1; continue }
            var end = index
            while end < characters.count, characters[end].isNumber { end += 1 }
            if end < characters.count, characters[end] == "x" {
                var tail = end + 1
                while tail < characters.count, characters[tail].isNumber { tail += 1 }
                if tail > end + 1, end - index <= 4, tail - end - 1 <= 4,
                   let width = Int(String(characters[index..<end])), let height = Int(String(characters[(end + 1)..<tail])), width > 0, height > 0 {
                    best = max(best ?? 0, width, height)
                }
                index = tail
            } else { index = end }
        }
        return best
    }

    // MARK: Ledger

    enum Decision: Equatable { case load, ignore }

    /// What each browser last declared, so a repeated or weaker declaration does not restart or cancel a better one.
    /// The same origin and list is ignored while loading or after it loaded (a failed load may be retried). An empty list
    /// never replaces a non-empty one for the same origin: `/favicon.ico` is already the last candidate of any list.
    struct Ledger {
        private enum State { case loading, loaded, failed }
        private var entries: [Int: (origin: String, icons: [String], state: State)] = [:]

        mutating func decide(browser: Int, origin: String, icons: [String]) -> Decision {
            if let known = entries[browser], known.origin == origin {
                if known.icons == icons, known.state != .failed { return .ignore }
                if icons.isEmpty, !known.icons.isEmpty, known.state != .failed { return .ignore }
            }
            entries[browser] = (origin, icons, .loading)
            return .load
        }

        mutating func finished(browser: Int, loaded: Bool) {
            guard var entry = entries[browser] else { return }
            entry.state = loaded ? .loaded : .failed
            entries[browser] = entry
        }

        mutating func closed(browser: Int) { entries[browser] = nil }
    }

    // MARK: Memory table

    /// Least-recently-used table with a fixed capacity.
    struct Table<Value> {
        let capacity: Int
        private var values: [String: Value] = [:]
        private var order: [String] = []
        init(capacity: Int = ChromiumFaviconRules.memoryCapacity) { self.capacity = max(1, capacity) }
        var count: Int { values.count }
        mutating func value(_ key: String) -> Value? {
            guard let value = values[key] else { return nil }
            order.removeAll { $0 == key }
            order.append(key)
            return value
        }
        mutating func set(_ value: Value, for key: String) {
            values[key] = value
            order.removeAll { $0 == key }
            order.append(key)
            while order.count > capacity { values[order.removeFirst()] = nil }
        }
    }

    // MARK: Pixels

    static func pixels(forPoints points: CGFloat, scale: Int = displayScale) -> Int { Int((points * CGFloat(scale)).rounded(.up)) }

    /// `image` scaled down (never up) so its longer edge is at most `maxPixels`.
    static func downsampled(_ image: CGImage, maxPixels: Int) -> CGImage {
        let longest = max(image.width, image.height)
        guard maxPixels > 0, longest > maxPixels else { return image }
        let scale = Double(maxPixels) / Double(longest)
        let width = max(1, Int((Double(image.width) * scale).rounded())), height = max(1, Int((Double(image.height) * scale).rounded()))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return image }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage() ?? image
    }

    /// Which plate keeps an icon legible: a light one behind a dark icon with transparent parts (black logos vanish on a dark
    /// sidebar), a dark one behind a near-white one. Opaque icons carry their own background and need none.
    static func plate(for image: CGImage) -> SiteIconPlate {
        let edge = 16
        var pixels = [UInt8](repeating: 0, count: edge * edge * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: edge * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(image, in: CGRect(x: 0, y: 0, width: edge, height: edge))
            return true
        }
        guard drawn else { return .none }
        var visible = 0, translucent = 0, luma = 0.0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            let alpha = Double(pixels[offset + 3]) / 255
            if alpha < 0.98 { translucent += 1 }
            if alpha < 0.2 { continue }
            visible += 1
            let red = min(1, Double(pixels[offset]) / 255 / alpha), green = min(1, Double(pixels[offset + 1]) / 255 / alpha), blue = min(1, Double(pixels[offset + 2]) / 255 / alpha)
            luma += 0.2126 * red + 0.7152 * green + 0.0722 * blue
        }
        guard visible >= edge * edge / 20, Double(translucent) / Double(edge * edge) > 0.08 else { return .none }
        let mean = luma / Double(visible)
        return mean < 0.28 ? .light : (mean > 0.85 ? .dark : .none)
    }

    /// The image the views draw: bounded to 2x of the displayed size and carrying its plate.
    static func sidebarImage(_ image: CGImage) -> SiteIconImage {
        let bounded = downsampled(image, maxPixels: pixels(forPoints: displayPoints))
        let result = SiteIconImage(cgImage: bounded, size: NSSize(width: bounded.width / displayScale, height: bounded.height / displayScale))
        result.plate = plate(for: bounded)
        return result
    }

    // MARK: Start page

    /// A `data:image/png;base64,...` address for PNG bytes within `maxStartPageIconBytes`; nil for anything else.
    static func startPageDataURI(png: Data) -> String? {
        guard png.count <= maxStartPageIconBytes, png.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return "data:image/png;base64," + png.base64EncodedString()
    }

    /// Whether `uri` is the form `startPageDataURI` makes (only that form is ever put in the page).
    static func isStartPageDataURI(_ uri: String) -> Bool {
        let prefix = "data:image/png;base64,"
        guard uri.hasPrefix(prefix), uri.utf8.count <= prefix.utf8.count + (maxStartPageIconBytes + 2) / 3 * 4 else { return false }
        return uri.dropFirst(prefix.count).allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "+" || $0 == "/" || $0 == "=") }
    }
}
