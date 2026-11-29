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
    /// Origins whose disk lookup is running on the background queue; a key is never loaded twice at once.
    private var diskPending = Set<String>()
    private static let diskQueue = DispatchQueue(label: "flare.favicon.disk", qos: .utility)
    /// Bumped whenever a memory table changes; `memo` answers are valid only for the revision they were made in.
    private var revision = 0
    private var memoRevision = 0
    private var memo: [String: NSImage] = [:]
    private var ledger = ChromiumFaviconRules.Ledger()
    private var tasks: [Int: Task<Void, Never>] = [:]
    /// Posted after an icon was published; sidebars redraw their rows.
    static let didChange = Notification.Name("FlareFaviconDidChange")

    init(loader: FaviconLoader? = nil, disk: FaviconDiskStore? = nil) {
        self.loader = loader ?? FaviconLoader()
        self.disk = disk
    }

    /// The shared instance keeps its icons beside the layout, in `directory/Favicons`.
    func configure(directory: URL) {
        guard disk == nil else { return }
        disk = FaviconDiskStore(directory: directory.appendingPathComponent("Favicons", isDirectory: true))
        diskMisses.removeAll()
        revision += 1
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
            self.revision += 1
            if isPrivate { for key in ChromiumFaviconRules.cacheKeys(for: origin) { self.priv.set(image, for: key) } }
            else {
                for key in ChromiumFaviconRules.cacheKeys(for: origin) { self.regular.set(image, for: key) }
                // PNG encoding, the file write and the periodic prune run on the disk queue, never on the main thread.
                if let disk = self.disk {
                    nonisolated(unsafe) let store = disk
                    nonisolated(unsafe) let picture = icon.image
                    Self.diskQueue.async { store.store(picture, for: origin) }
                }
            }
            NotificationCenter.default.post(name: Self.didChange, object: self)
        }
    }

    /// Returns once every icon write queued so far is on disk (the queue is serial, so an empty block runs after them).
    /// Until then the directory can hold a write's temporary `*.png.sb-*` file, or nothing yet for that icon.
    func waitForDiskWrites() { Self.diskQueue.sync {} }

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
        // Per origin it stays small, but a long session visiting many sites would keep growing it.
        if memoRevision != revision || memo.count >= 2048 { memo.removeAll(); memoRevision = revision }
        // Keyed by origin, not by address: every page of a site shares one entry, so the table stays small and a sidebar
        // of many pages from one site does one lookup.
        let memoKey = (isPrivate ? "p|" : "r|") + origin.description
        if let hit = memo[memoKey] { return hit }
        let keys = ChromiumFaviconRules.cacheKeys(for: origin)
        if isPrivate {
            let found = keys.lazy.compactMap { self.priv.value($0) }.first
            if let found { memo[memoKey] = found }
            return found
        }
        if let image = keys.lazy.compactMap({ self.regular.value($0) }).first { memo[memoKey] = image; return image }
        let key = origin.description
        guard let disk, !diskMisses.contains(key), !diskPending.contains(key) else { return nil }
        // Disk reads never run during view evaluation: load off the main thread, publish when done.
        diskPending.insert(key)
        let candidates = [origin] + ChromiumFaviconRules.siblingOrigins(of: origin)
        nonisolated(unsafe) let store = disk
        Self.diskQueue.async { [weak self] in
            // The exact origin first, then the same site's other schemes and `www.` forms.
            let stored = candidates.lazy.compactMap { store.image(for: $0) }.first
            let image = stored.map { ChromiumFaviconRules.sidebarImage($0) }
            nonisolated(unsafe) let result = image
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.diskPending.remove(key)
                    guard let result else { self.diskMisses.insert(key); return }
                    self.revision += 1
                    for key in keys { self.regular.set(result, for: key) }
                    NotificationCenter.default.post(name: Self.didChange, object: self)
                }
            }
        }
        return nil
    }

    /// The kept icon of a page's site as a `data:` address for the start page: cached files only, never a request.
    /// Nil when nothing is kept, it is expired, or it is larger than a tile may embed.
    func startPageDataURI(for address: String) -> String? {
        guard let origin = WebOrigin(url: URL(string: address)), let png = disk?.pngData(for: origin) else { return nil }
        return ChromiumFaviconRules.startPageDataURI(png: png)
    }
}
