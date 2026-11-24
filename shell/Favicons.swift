import AppKit

/// Site icons for the Chromium sidebar. Chromium reports the addresses a page declares (`OnFaviconURLChange`); the
/// shared rules (`FaviconRules`) choose and bound the candidates, the shared loader fetches them without cookies or
/// credentials, and the shared disk store keeps the last icon of each origin so restored tabs show it before they load.
///
/// Private windows never write to disk, as WebKit's private tabs do not: their icons live in a separate memory table
/// that only private sidebars read. Regular lookups fall back to the disk store once per origin. Both memory tables are
/// bounded (`ChromiumFaviconRules.memoryCapacity`).
@MainActor
final class ChromiumFavicons {
    static let shared = ChromiumFavicons()

    private let loader: FaviconLoader
    private(set) var disk: FaviconDiskStore?
    private var regular = ChromiumFaviconRules.Table<NSImage>()
    private var priv = ChromiumFaviconRules.Table<NSImage>()
    private var diskMisses = Set<String>()
    private var ledger = ChromiumFaviconRules.Ledger()
    private var tasks: [Int: Task<Void, Never>] = [:]
    /// Posted after an icon was published; sidebars redraw their rows.
    static let didChange = Notification.Name("FlareChromiumFaviconDidChange")

    init(loader: FaviconLoader? = nil, disk: FaviconDiskStore? = nil) {
        self.loader = loader ?? FaviconLoader()
        self.disk = disk
    }

    /// The shared instance keeps its icons beside the layout, in `directory/Favicons`.
    func configure(directory: URL) {
        guard disk == nil else { return }
        disk = FaviconDiskStore(directory: directory.appendingPathComponent("Favicons", isDirectory: true))
        diskMisses.removeAll()
    }

    /// The page in browser `browser` reported these icon addresses (possibly none, which still tries `/favicon.ico`).
    /// A newer report for the same browser supersedes an older one.
    func declare(browser: Int, page: String, icons: [String], isPrivate: Bool) {
        guard let url = URL(string: page), let origin = WebOrigin(url: url) else { return }
        // A repeated declaration, or the empty one the shell sends when a document ends without reporting icons, must not
        // cancel the load of the icons the page did report (the fallback is the last candidate of every list anyway).
        guard ledger.decide(browser: browser, origin: origin.description, icons: icons) == .load else { return }
        tasks[browser]?.cancel()
        tasks[browser] = nil
        let loader = loader
        let links = ChromiumFaviconRules.links(from: icons, page: url)
        tasks[browser] = Task { [weak self] in
            let load = await loader.load(page: url, links: links)
            guard !Task.isCancelled, let self else { return }
            self.tasks[browser] = nil
            guard let icon = load.icon else {
                self.ledger.finished(browser: browser, loaded: false)
                if !isPrivate { FileHandle.standardError.write(Data("Flare: site icon not loaded (\(load.attempts.count) tried)\n".utf8)) }
                return
            }
            self.ledger.finished(browser: browser, loaded: true)
            let image = ChromiumFaviconRules.sidebarImage(icon.image)
            if isPrivate { for key in ChromiumFaviconRules.cacheKeys(for: origin) { self.priv.set(image, for: key) } }
            else {
                for key in ChromiumFaviconRules.cacheKeys(for: origin) { self.regular.set(image, for: key) }
                self.disk?.store(icon.image, for: origin)
            }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// The page is gone: its pending load is dropped.
    func closed(browser: Int) {
        ledger.closed(browser: browser)
        tasks[browser]?.cancel()
        tasks[browser] = nil
    }

    /// The icon to show for a page address, or nil (the monogram then shows). Private sidebars see only icons loaded in
    /// private windows.
    func image(for address: String?, isPrivate: Bool) -> NSImage? {
        guard let address, let origin = WebOrigin(url: URL(string: address)) else { return nil }
        let keys = ChromiumFaviconRules.cacheKeys(for: origin)
        if isPrivate { return keys.lazy.compactMap { self.priv.value($0) }.first }
        if let image = keys.lazy.compactMap({ self.regular.value($0) }).first { return image }
        let key = origin.description
        guard let disk, !diskMisses.contains(key) else { return nil }
        // The exact origin first, then the same site's other schemes and `www.` forms.
        guard let stored = ([origin] + ChromiumFaviconRules.siblingOrigins(of: origin)).lazy.compactMap({ disk.image(for: $0) }).first else { diskMisses.insert(key); return nil }
        let image = ChromiumFaviconRules.sidebarImage(stored)
        for key in keys { regular.set(image, for: key) }
        return image
    }

    /// The kept icon of a page's site as a `data:` address for the start page: cached files only, never a request.
    /// Nil when nothing is kept, it is expired, or it is larger than a tile may embed.
    func startPageDataURI(for address: String) -> String? {
        guard let origin = WebOrigin(url: URL(string: address)), let png = disk?.pngData(for: origin) else { return nil }
        return ChromiumFaviconRules.startPageDataURI(png: png)
    }
}
