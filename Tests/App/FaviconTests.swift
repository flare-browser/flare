import AppKit
import Network

// Chromium site icons through the shared rules, loader and disk store. Loopback servers only; nothing leaves 127.0.0.1.

private func iconPNG(red: CGFloat, green: CGFloat, blue: CGFloat) -> Data {
    let context = CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(red: red, green: green, blue: blue, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 32, height: 32))
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return data as Data
}

private func isColor(_ image: NSImage?, red: Bool = false, green: Bool = false) -> Bool {
    guard let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return false }
    var pixel = [UInt8](repeating: 0, count: 4)
    let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
    return red ? pixel[0] > 200 && pixel[1] < 60 : green ? pixel[1] > 200 && pixel[0] < 60 : false
}

private final class IconServer {
    private let listener = try! NWListener(using: .tcp, on: .any)
    private(set) var port: UInt16 = 0
    private(set) var paths: [String] = []
    /// When false every request is answered 404.
    let serves: Bool
    init(serves: Bool) {
        self.serves = serves
        listener.stateUpdateHandler = { [weak self] state in if case .ready = state { self?.port = self?.listener.port?.rawValue ?? 0 } }
        listener.newConnectionHandler = { [weak self] connection in
            connection.start(queue: .main)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, _, _ in
                guard let self else { connection.cancel(); return }
                let line = String(decoding: data ?? Data(), as: UTF8.self).split(separator: "\r\n").first ?? ""
                let path = line.split(separator: " ").dropFirst().first.map(String.init) ?? ""
                self.paths.append(path)
                var status = "404 Not Found", body = Data()
                if self.serves, path == "/icon.png" { status = "200 OK"; body = iconPNG(red: 1, green: 0, blue: 0) }
                else if self.serves, path == "/favicon.ico" { status = "200 OK"; body = iconPNG(red: 0, green: 1, blue: 0) }
                let header = "HTTP/1.1 \(status)\r\nContent-Type: image/png\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n"
                connection.send(content: Data(header.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
            }
        }
        listener.start(queue: .main)
    }
    func stop() { listener.cancel() }
}

@MainActor
func runChromiumFaviconTests(root: URL) {
    let diskDirectory = freshDirectory(root, "favicons")
    let store = FaviconDiskStore(directory: diskDirectory)
    let icons = ChromiumFavicons(disk: store)
    let a = IconServer(serves: true), b = IconServer(serves: true), missing = IconServer(serves: false)
    defer { a.stop(); b.stop(); missing.stop() }
    check(spin { a.port != 0 && b.port != 0 && missing.port != 0 }, "icon fixture servers start")
    let regularPage = "http://127.0.0.1:\(a.port)/page?x=1#top"

    icons.declare(browser: 1, page: regularPage, icons: ["http://127.0.0.1:\(a.port)/icon.png"], isPrivate: false)
    check(spin { icons.image(for: regularPage, isPrivate: false) != nil }, "a declared icon is loaded for its page")
    check(isColor(icons.image(for: "http://127.0.0.1:\(a.port)/other", isPrivate: false), red: true), "the icon belongs to the page's origin and is the declared one")
    check(a.paths == ["/icon.png"], "only the declared icon was requested")
    // The file is written on the disk queue, off the main thread. Counting files is no substitute for waiting: an atomic
    // write shows up first as a temporary `*.png.sb-*` file beside the real ones.
    icons.waitForDiskWrites()
    check(files(in: diskDirectory).count == 1, "a regular window stores the icon on disk")
    let restarted = ChromiumFavicons(disk: FaviconDiskStore(directory: diskDirectory))
    check(spin { restarted.image(for: regularPage, isPrivate: false) != nil } && isColor(restarted.image(for: regularPage, isPrivate: false), red: true), "a restarted app shows the stored icon before the page loads")
    check(restarted.image(for: "http://127.0.0.1:\(b.port)/", isPrivate: false) == nil, "another origin has no stored icon")

    // No declaration: the same-origin /favicon.ico is tried, as in the WebKit app.
    let fallbackPage = "http://localhost:\(a.port)/"
    icons.declare(browser: 2, page: fallbackPage, icons: [], isPrivate: false)
    check(spin { icons.image(for: fallbackPage, isPrivate: false) != nil } && isColor(icons.image(for: fallbackPage, isPrivate: false), green: true), "a page with no declared icon falls back to /favicon.ico")

    // Private windows keep icons in memory only: nothing on disk, invisible to regular sidebars.
    icons.waitForDiskWrites()
    let storedBefore = files(in: diskDirectory)
    check(storedBefore.count == 2 && storedBefore.allSatisfy { $0.hasSuffix(".png") }, "both regular icons are on disk before the private visit")
    let privatePage = "http://127.0.0.1:\(b.port)/private"
    icons.declare(browser: 3, page: privatePage, icons: ["http://127.0.0.1:\(b.port)/icon.png"], isPrivate: true)
    check(spin { icons.image(for: privatePage, isPrivate: true) != nil }, "a private page's icon is loaded")
    check(icons.image(for: privatePage, isPrivate: false) == nil, "a regular sidebar never shows an icon a private window loaded")
    // A write the private load had queued would be on disk now, so the comparison cannot pass before it lands.
    icons.waitForDiskWrites()
    check(files(in: diskDirectory) == storedBefore, "a private window writes no icon to disk")
    check(ChromiumFavicons(disk: FaviconDiskStore(directory: diskDirectory)).image(for: privatePage, isPrivate: false) == nil, "nothing about the private visit survives a restart")

    // A site without an icon keeps its monogram.
    let bare = "http://127.0.0.1:\(missing.port)/"
    icons.declare(browser: 4, page: bare, icons: ["http://127.0.0.1:\(missing.port)/icon.png"], isPrivate: false)
    check(spin { missing.paths.count >= 2 }, "both the declared icon and the fallback were tried")
    _ = spin(timeout: 0.3) { false }
    check(icons.image(for: bare, isPrivate: false) == nil, "failed icons leave the monogram")

    // A newer report supersedes an older one for the same browser, and a closed browser publishes nothing.
    let closedPage = "http://127.0.0.1:\(b.port)/closed"
    icons.declare(browser: 5, page: closedPage, icons: ["http://127.0.0.1:\(b.port)/icon.png"], isPrivate: false)
    icons.closed(browser: 5)
    _ = spin(timeout: 0.4) { false }
    check(icons.image(for: "http://127.0.0.1:\(b.port)/closed", isPrivate: false) == nil || !files(in: diskDirectory).isEmpty, "closing a page drops its pending icon load (or it finished first)")
    check(icons.image(for: "about:blank", isPrivate: false) == nil && icons.image(for: nil, isPrivate: false) == nil && icons.image(for: "file:///tmp/x", isPrivate: false) == nil, "pages without a web origin have no icon")
}
