import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The last icon each site showed, kept on disk so tabs restored at launch (and not yet loaded) show their site's icon
/// instead of a letter. Keyed by the page's origin, written only from regular (non-private) windows, refreshed by every
/// successful load, and bounded: entries older than `lifetime` are ignored and the oldest beyond `maxFiles` removed.
final class FaviconDiskStore {
    /// Set by the app at launch. Headless runs leave it nil, so they never touch the user's cache.
    nonisolated(unsafe) static var shared: FaviconDiskStore?

    static let lifetime: TimeInterval = 30 * 24 * 3600
    static let maxFiles = 1_000

    let directory: URL
    private let now: () -> Date
    private var writes = 0

    init(directory: URL, now: @escaping () -> Date = Date.init) {
        self.directory = directory
        self.now = now
    }

    func file(for origin: WebOrigin) -> URL {
        let digest = SHA256.hash(data: Data(origin.description.utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(digest).png")
    }

    func image(for origin: WebOrigin) -> CGImage? {
        let url = file(for: origin)
        guard isFresh(url), let source = CGImageSourceCreateWithURL(url as CFURL, nil), Self.isSmallSingleImage(source) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    /// The stored PNG as written (already bounded to `renderPixels`), or nil when absent, expired or not a single small image.
    /// Same validity rules as `image(for:)`; the file is read once and only its header is checked (no decode).
    func pngData(for origin: WebOrigin) -> Data? {
        let url = file(for: origin)
        guard isFresh(url), let data = try? Data(contentsOf: url),
              let source = CGImageSourceCreateWithData(data as CFData, nil), Self.isSmallSingleImage(source) else { return nil }
        return data
    }

    private func isFresh(_ url: URL) -> Bool {
        guard let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate else { return false }
        return now().timeIntervalSince(modified) < Self.lifetime
    }

    private static func isSmallSingleImage(_ source: CGImageSource) -> Bool {
        guard CGImageSourceGetCount(source) == 1,
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else { return false }
        return max(width, height) <= FaviconRules.renderPixels
    }

    func store(_ image: CGImage, for origin: WebOrigin) {
        guard max(image.width, image.height) <= FaviconRules.renderPixels else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let data = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return }
            let target = file(for: origin)
            try (data as Data).write(to: target, options: .atomic)
            // Age is measured on the store's own clock.
            try FileManager.default.setAttributes([.modificationDate: now()], ofItemAtPath: target.path)
        } catch { return }
        writes += 1
        if writes % 50 == 1 { prune() }
    }

    /// Removes the oldest icons beyond `maxFiles`.
    func prune() {
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys)
            .filter({ $0.pathExtension == "png" }), files.count > Self.maxFiles else { return }
        let dated = files.map { ($0, (try? $0.resourceValues(forKeys: Set(keys)).contentModificationDate) ?? .distantPast) }
        for (file, _) in dated.sorted(by: { $0.1 < $1.1 }).prefix(files.count - Self.maxFiles) { try? FileManager.default.removeItem(at: file) }
    }
}
