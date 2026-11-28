import AppKit
import Network

// Chromium site icons, address hints, ranking through the shared rules, declaration ledger, bounded tables,
// plates, 2x downsample, command-bar and start page icons. Loopback only; nothing leaves 127.0.0.1.

private func iconBitmap(edge: Int = 32, draw: (CGContext) -> Void) -> CGImage {
    let context = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.clear(CGRect(x: 0, y: 0, width: edge, height: edge))
    draw(context)
    return context.makeImage()!
}

/// A shape on a transparent background: the middle half of the bitmap in one colour.
private func iconGlyph(red: CGFloat, green: CGFloat, blue: CGFloat, edge: Int = 32) -> CGImage {
    iconBitmap(edge: edge) { context in
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: edge / 4, y: edge / 4, width: edge / 2, height: edge / 2))
    }
}

private func iconOpaque(red: CGFloat, green: CGFloat, blue: CGFloat) -> CGImage {
    iconBitmap { context in
        context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    }
}

private func iconPNG(_ image: CGImage) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, image, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private final class IconServer {
    private let listener = try! NWListener(using: .tcp, on: .any)
    private(set) var port: UInt16 = 0
    private(set) var paths: [String] = []
    init() {
        listener.stateUpdateHandler = { [weak self] state in if case .ready = state { self?.port = self?.listener.port?.rawValue ?? 0 } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
                guard let self else { connection.cancel(); return }
                let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                self.paths.append(path)
                // Slow on purpose, so a second declaration arrives while the first load is still in flight.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    let found = path == "/logo.png"
                    let body = found ? iconPNG(iconOpaque(red: 1, green: 0, blue: 0)) : Data()
                    let header = "HTTP/1.1 \(found ? "200 OK" : "404 Not Found")\r\nContent-Type: image/png\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                    connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
                }
            }
        }
        listener.start(queue: .main)
    }
    func stop() { listener.cancel() }
}

@MainActor
func runChromiumFaviconRulesTests(root: URL) {
    // MARK: Addresses to links
    let https = URL(string: "https://www.example.com/page")!
    let http = URL(string: "http://www.example.com/page")!
    let reported = [
        "https://www.example.com/apple-touch-icon.png",
        "https://www.example.com/favicon-32x32.png",
        "https://www.example.com/icon.svg",
        "chrome-extension://abc/icon.png",
        "javascript:alert(1)",
    ]
    let links = ChromiumFaviconRules.links(from: reported, page: https)
    check(links.count == 3, "addresses that are not http(s) or data: are dropped")
    check(links[0].rel == "apple-touch-icon" && links[0].sizes == "180x180", "an apple-touch-icon without a size is taken as 180 px")
    check(links[1].rel == "icon" && links[1].sizes == "32x32", "a size in the file name is read as the declared size")
    check(links[2].type == "image/svg+xml", "an .svg address is a vector icon")
    check(ChromiumFaviconRules.sizeHint(in: "icon2x.png") == nil && ChromiumFaviconRules.sizeHint(in: "logo-16x16-48x48.png") == 48, "size hints ignore a bare 2x and take the largest pair")

    let ranked = FaviconRules.candidates(pageURL: https, links: links).map(\.url.absoluteString)
    check(ranked.first == "https://www.example.com/favicon-32x32.png", "the 32 px icon beats the 180 px touch icon and the vector one")
    check(ranked.last == "https://www.example.com/favicon.ico", "the same-origin /favicon.ico is the last candidate")
    check(ranked.firstIndex(of: "https://www.example.com/icon.svg")! > ranked.firstIndex(of: "https://www.example.com/apple-touch-icon.png")!, "vector icons rank after raster ones")

    let onlyTouch = FaviconRules.candidates(pageURL: https, links: ChromiumFaviconRules.links(from: ["https://cdn.example.net/apple-touch-icon-152x152.png"], page: https)).map(\.url.absoluteString)
    check(onlyTouch.first == "https://cdn.example.net/apple-touch-icon-152x152.png", "an apple-touch-icon is the fallback when it is all the page declares")

    let none = FaviconRules.candidates(pageURL: https, links: ChromiumFaviconRules.links(from: [], page: https)).map(\.url.absoluteString)
    check(none == ["https://www.example.com/favicon.ico"], "a page that declares nothing gets /favicon.ico")

    let relative = FaviconRules.candidates(pageURL: URL(string: "https://www.example.com/a/b/page.html")!, links: [FaviconLink(href: "../img/i.png"), FaviconLink(href: "//cdn.example.org/x.png"), FaviconLink(href: "/root.png#frag")]).map(\.url.absoluteString)
    check(Set(relative).isSuperset(of: ["https://www.example.com/a/img/i.png", "https://cdn.example.org/x.png", "https://www.example.com/root.png"]), "relative, protocol-relative and rooted addresses resolve against the page, fragments dropped")

    let upgraded = ChromiumFaviconRules.links(from: ["http://cdn.example.net/i.png", "http://127.0.0.1/i.png"], page: https)
    check(upgraded.first?.href == "https://cdn.example.net/i.png", "an http icon on an https page to a public host is upgraded to https")
    check(upgraded.last?.href == "http://127.0.0.1/i.png" && FaviconRules.candidates(pageURL: https, links: [upgraded[1]]).count == 1, "a local http icon is not upgraded and is refused for an https page")
    check(ChromiumFaviconRules.links(from: ["http://cdn.example.net/i.png"], page: http).first?.href == "http://cdn.example.net/i.png", "an http page keeps its http icon address")

    let png = iconPNG(iconOpaque(red: 0, green: 0, blue: 1))
    let inline = "data:image/png;base64," + png.base64EncodedString()
    let dataLinks = ChromiumFaviconRules.links(from: [inline], page: https)
    let dataCandidates = FaviconRules.candidates(pageURL: https, links: dataLinks)
    check(dataCandidates.first?.inline == png && dataCandidates.count == 2, "a data: icon is decoded in place, with /favicon.ico after it")
    check(ChromiumFaviconRules.links(from: ["https://a.example.com/i-512x512.png", "https://a.example.com/i-64x64.png"], page: https).count == 1, "a declared size over 256 is dropped while a smaller icon exists")
    check(ChromiumFaviconRules.links(from: ["https://a.example.com/i-512x512.png"], page: https).count == 1, "a lone oversized icon is kept (the loader's own bounds decide)")

    // MARK: Ledger
    var ledger = ChromiumFaviconRules.Ledger()
    check(ledger.decide(browser: 1, origin: "https://a.com", icons: ["https://a.com/i.png"]) == .load, "a first declaration loads")
    check(ledger.decide(browser: 1, origin: "https://a.com", icons: ["https://a.com/i.png"]) == .ignore, "the same declaration while loading is ignored")
    check(ledger.decide(browser: 1, origin: "https://a.com", icons: []) == .ignore, "an empty declaration never supersedes a reported list for the same origin")
    ledger.finished(browser: 1, loaded: true)
    check(ledger.decide(browser: 1, origin: "https://a.com", icons: ["https://a.com/i.png"]) == .ignore, "an icon that loaded is not fetched again for the same list")
    check(ledger.decide(browser: 1, origin: "https://a.com", icons: ["https://a.com/new.png"]) == .load, "a changed icon list refreshes the icon")
    ledger.finished(browser: 1, loaded: false)
    check(ledger.decide(browser: 1, origin: "https://a.com", icons: ["https://a.com/new.png"]) == .load, "a failed load may be retried")
    check(ledger.decide(browser: 1, origin: "https://b.com", icons: []) == .load, "another origin always loads")
    ledger.closed(browser: 1)
    check(ledger.decide(browser: 1, origin: "https://b.com", icons: []) == .load, "a closed browser starts fresh")

    // MARK: Memory table
    var table = ChromiumFaviconRules.Table<Int>(capacity: 3)
    for index in 0..<5 { table.set(index, for: "k\(index)") }
    check(table.count == 3 && table.value("k0") == nil && table.value("k1") == nil && table.value("k4") == 4, "the table keeps only its capacity, oldest first out")
    _ = table.value("k2")
    table.set(9, for: "k9")
    check(table.value("k2") == 2 && table.value("k3") == nil, "a lookup refreshes an entry's place")

    // MARK: Pixels and plates
    check(ChromiumFaviconRules.pixels(forPoints: 16) == 32 && ChromiumFaviconRules.pixels(forPoints: 18, scale: 3) == 54, "target pixels are the displayed points times the scale")
    let big = iconOpaque(red: 1, green: 1, blue: 0)
    let wide = iconBitmap(edge: 128) { $0.setFillColor(red: 0, green: 1, blue: 0, alpha: 1); $0.fill(CGRect(x: 0, y: 0, width: 128, height: 128)) }
    check(ChromiumFaviconRules.downsampled(wide, maxPixels: 40).width == 40 && ChromiumFaviconRules.downsampled(big, maxPixels: 40).width == 32, "icons are scaled down to 2x of the displayed size and never up")
    check(ChromiumFaviconRules.plate(for: iconGlyph(red: 0, green: 0, blue: 0)) == .light, "a black icon with transparent parts gets a light plate")
    check(ChromiumFaviconRules.plate(for: iconGlyph(red: 1, green: 1, blue: 1)) == .dark, "a white icon with transparent parts gets a dark plate")
    check(ChromiumFaviconRules.plate(for: iconGlyph(red: 0.9, green: 0.2, blue: 0.2)) == .none, "a coloured icon needs no plate")
    check(ChromiumFaviconRules.plate(for: iconOpaque(red: 0, green: 0, blue: 0)) == .none, "an opaque icon carries its own background")
    check(ChromiumFaviconRules.plate(for: iconBitmap { _ in }) == .none, "an empty icon needs no plate")
    let shown = ChromiumFaviconRules.sidebarImage(wide)
    check(shown.size.width == 20 && shown.plate == .none, "the sidebar image is 40 px drawn at 20 pt")
    check(ChromiumFaviconRules.sidebarImage(iconGlyph(red: 0, green: 0, blue: 0)).plate == .light, "the sidebar image carries its plate")

    // MARK: Start page
    check(ChromiumFaviconRules.startPageDataURI(png: Data(repeating: 1, count: 20)) == nil && ChromiumFaviconRules.startPageDataURI(png: Data([0x89, 0x50, 0x4E, 0x47] + Array(repeating: 0, count: ChromiumFaviconRules.maxStartPageIconBytes))) == nil, "only a small PNG becomes a start page icon")
    let uri = ChromiumFaviconRules.startPageDataURI(png: png)!
    check(ChromiumFaviconRules.isStartPageDataURI(uri) && !ChromiumFaviconRules.isStartPageDataURI("https://example.com/i.png") && !ChromiumFaviconRules.isStartPageDataURI(uri + "\"><script>"), "only the exact data: form is embedded")
    let page = FlareStartPage.html(engine: .duckDuckGo, favorites: [
        FlareStartPage.Favorite(title: "Docs", address: "https://docs.example.com/", icon: uri),
        FlareStartPage.Favorite(title: "Bad", address: "https://bad.example.com/", icon: "https://evil.example.com/i.png\" onerror=\"x"),
        FlareStartPage.Favorite(title: "Plain", address: "https://plain.example.com/"),
    ], theme: nil, scheme: nil)
    check(page.contains("<img src=\"\(uri)\""), "a favourite with a kept icon shows it as an inline data: image")
    check(page.components(separatedBy: "<img ").count == 2 && !page.contains("evil.example.com"), "a favourite with any other icon text keeps its letter")
    check(page.contains("img-src data:;") && !page.contains("img-src data: http"), "the start page keeps its strict image policy")
    check(page.contains(">P</span>") && page.contains(">B</span>"), "favourites without an icon show their monogram")

    let directory = freshDirectory(root, "favicons")
    let store = FaviconDiskStore(directory: directory)
    let icons = ChromiumFavicons(disk: store)
    let origin = WebOrigin(url: URL(string: "https://docs.example.com/")!)!
    check(icons.startPageDataURI(for: "https://docs.example.com/x") == nil, "no kept icon, no start page icon")
    store.store(iconGlyph(red: 0.2, green: 0.4, blue: 0.9), for: origin)
    let embedded = icons.startPageDataURI(for: "https://docs.example.com/other?q=1")
    check(embedded.map(ChromiumFaviconRules.isStartPageDataURI) == true, "a kept icon is embedded from the cache, found by origin")
    check(icons.startPageDataURI(for: "https://other.example.com/") == nil && icons.startPageDataURI(for: "about:blank") == nil, "other origins and non-web addresses have none")
    let later = FaviconDiskStore(directory: directory, now: { Date().addingTimeInterval(FaviconDiskStore.lifetime + 60) })
    check(ChromiumFavicons(disk: later).startPageDataURI(for: "https://docs.example.com/") == nil, "an expired icon is not embedded")

    // MARK: Command bar rows
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    ChromiumFavicons.shared.configure(directory: freshDirectory(root, "favicons-shared"))
    let kept = WebOrigin(url: URL(string: "https://kept.example.com/")!)!
    ChromiumFavicons.shared.disk?.store(iconOpaque(red: 0, green: 0.6, blue: 0.2), for: kept)
    func item(_ kind: String, _ step: ChromiumPaletteItem.Step) -> ChromiumPaletteItem {
        ChromiumPaletteItem(id: kind, kind: kind, label: kind, title: "t", subtitle: "", shortcut: nil, symbol: "globe", intent: "Go", step: step)
    }
    check(spin { model.paletteIcon(item("history", .init(operation: "navigate", name: "https://kept.example.com/a"))) != nil }, "a history result for a site with a kept icon shows it")
    check(model.paletteIcon(item("history", .init(operation: "navigate", name: "https://none.example.com/"))) == nil, "a site without a kept icon keeps its symbol")
    check(model.paletteIcon(item("search", .init(operation: "navigate", name: "https://kept.example.com/a"))) == nil && model.paletteIcon(item("command", .init(operation: "command", command: "IDC_FIND"))) == nil, "searches and commands keep their symbols")

    // MARK: A weaker declaration does not cancel a load in flight
    let server = IconServer()
    defer { server.stop() }
    check(spin { server.port != 0 }, "icon fixture server starts")
    let liveDirectory = freshDirectory(root, "favicons-live")
    let live = ChromiumFavicons(disk: FaviconDiskStore(directory: liveDirectory))
    let address = "http://127.0.0.1:\(server.port)/page"
    live.declare(browser: 7, page: address, icons: ["http://127.0.0.1:\(server.port)/logo.png"], isPrivate: false)
    live.declare(browser: 7, page: address, icons: [], isPrivate: false)
    check(spin { live.image(for: address, isPrivate: false) != nil }, "the reported icon still loads after the shell's empty declaration")
    check(!server.paths.contains("/favicon.ico") || server.paths.first == "/logo.png", "the reported icon was requested first")
    check(live.image(for: address, isPrivate: false) is SiteIconImage, "loaded icons are sidebar images")
}

/// Icon selection and cache keying: the rows pass the live address, a blank tab shows the Flare mark, and the per-host key
/// serves variants of one site.
@MainActor func runFaviconRowSelectionTests() {
    check(ChromiumFaviconRules.rowAddress(live: "https://duckduckgo.com/x", saved: "https://old.test/") == "https://duckduckgo.com/x", "icons: a row looks up the live address first")
    check(ChromiumFaviconRules.rowAddress(live: nil, saved: "https://a.test/") == "https://a.test/" && ChromiumFaviconRules.rowAddress(live: "", saved: "https://a.test/") == "https://a.test/", "icons: an unloaded row uses its saved address")
    check(ChromiumFaviconRules.rowAddress(live: nil, saved: nil) == nil, "icons: no address, no lookup")
    check(ChromiumFaviconRules.isBlankTab(nil) && ChromiumFaviconRules.isBlankTab("") && ChromiumFaviconRules.isBlankTab("about:blank") && ChromiumFaviconRules.isBlankTab("chrome://new-tab-page/") && ChromiumFaviconRules.isBlankTab("chrome://newtab/"),
          "icons: blank and landing pages are blank tabs")
    check(!ChromiumFaviconRules.isBlankTab("https://duckduckgo.com/") && !ChromiumFaviconRules.isBlankTab("chrome://settings/"), "icons: real pages are not blank tabs")
    check(FaviconStyle.resolve(hasImage: false, host: "new-tab-page", blankTab: true) == .startPage && FaviconStyle.resolve(hasImage: false, host: "", blankTab: true) == .startPage, "icons: a blank tab shows the Flare mark, not a globe")
    check(FaviconStyle.resolve(hasImage: true, host: "duckduckgo.com", blankTab: false) == .image, "icons: a known icon always wins")
    check(FaviconStyle.resolve(hasImage: false, host: "duckduckgo.com") == .monogram("D"), "icons: letter tile only when no icon is known")
    let origin = WebOrigin(url: URL(string: "https://www.duckduckgo.com/?q=x"))!
    let other = WebOrigin(url: URL(string: "http://duckduckgo.com:8080/"))!
    check(ChromiumFaviconRules.cacheKeys(for: origin) == ["https://www.duckduckgo.com", "host:duckduckgo.com"], "icons: cache keys are the origin and the bare host")
    check(ChromiumFaviconRules.cacheKeys(for: other)[1] == ChromiumFaviconRules.cacheKeys(for: origin)[1], "icons: scheme, port and www variants share the host key")
    check(ChromiumFaviconRules.siblingOrigins(of: origin).map(\.description) == ["https://duckduckgo.com", "http://duckduckgo.com", "http://www.duckduckgo.com"], "icons: disk fallback tries the site's other origins")
    var table = ChromiumFaviconRules.Table<Int>()
    for key in ChromiumFaviconRules.cacheKeys(for: origin) { table.set(1, for: key) }
    check(ChromiumFaviconRules.cacheKeys(for: other).lazy.compactMap { table.value($0) }.first == 1, "icons: a cached icon serves another address of the host")
}

/// Source checks for performance contracts that need a window or a main-thread probe to observe.
@MainActor
func runChromiumPerformanceSourceTests() {
    let favicons = (try? String(contentsOfFile: "App/Services/Favicons.swift", encoding: .utf8)) ?? ""
    check(favicons.contains("diskQueue.async") && favicons.contains("diskPending"), "favicon disk reads run on a background queue, once per key")
    check(favicons.contains("memoRevision"), "favicon lookups are memoized per cache revision")
    let sidebar = (try? String(contentsOfFile: "App/Sidebar/SidebarView.swift", encoding: .utf8)) ?? ""
    check(sidebar.contains("bumpFaviconRevision") && sidebar.contains("0.1 -"), "favicon revision bumps are coalesced to one per 100 ms")
    let native = (try? String(contentsOfFile: "App/Host/NativeShell.mm", encoding: .utf8)) ?? ""
    check(native.contains("staleWorkspaceWindows") && native.contains("WorkspaceWindowVisible(shell)") && native.contains("NSWindowDidDeminiaturizeNotification"),
          "hidden windows skip the layout refresh and catch up when key or deminiaturized")
}
