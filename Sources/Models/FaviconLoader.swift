import AppKit
import CoreGraphics
import Foundation

struct LoadedFavicon {
    let image: CGImage
    /// The address the bitmap came from.
    let source: URL
}

struct FaviconAttempt {
    let url: URL
    /// nil when this icon was the one that loaded.
    let failure: FaviconFailure?
}

struct FaviconLoad {
    let icon: LoadedFavicon?
    let attempts: [FaviconAttempt]
}

/// Fetches a visited page's own icon. Candidates are the `<link rel=icon>` addresses the page declared (read by the
/// engine adapter: `FaviconLoader+WebKit.swift` for WebKit, `OnFaviconURLChange` for Chromium) and, last, the
/// same-origin `/favicon.ico`; no icon service or other third party is ever asked.
///
/// Requests bypass WebKit (an ephemeral URLSession), so they get none of its protections. What stands in for them:
///  - credential-free: no cookies, cache, authentication or referrer; challenges are refused, server trust is the system's;
///  - the page's origin decides the address (`FaviconRules.allows`): same-origin, or a public host; never https→http;
///  - every redirect hop is re-checked against the same rules and capped at `maxRedirects`;
///  - transfer (`maxTransferBytes`, counted after decompression), pixel size (`maxSourcePixels`), time (8 s per request),
///    attempts per visit (`maxAttempts`), concurrent requests (`concurrency`) and cache size are all finite.
///
/// Stated limits: a public host name that resolves to a private address is not detected (host names are classified,
/// not resolved); IPv6 hosts and SVG icons are not supported; `data:` icons are not read; the app's transport security
/// applies to these requests but not to page content, so plain-http icons on non-IP hosts fail; the system proxy is
/// used but content blockers and tracking prevention are not applied; HTTPS behaviour is not covered by the loopback tests.
@MainActor
final class FaviconLoader {
    static let shared = FaviconLoader()

    private let session: URLSession
    private let cache: FaviconCache
    private let gate: FetchGate

    init(session: URLSession = FaviconLoader.makeSession(), cache: FaviconCache = FaviconCache(), concurrency: Int = 3) {
        self.session = session
        self.cache = cache
        self.gate = FetchGate(slots: concurrency)
    }

    nonisolated static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.httpCookieAcceptPolicy = .never
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 12
        configuration.httpMaximumConnectionsPerHost = 2
        configuration.httpAdditionalHeaders = ["Accept": "image/png,image/*;q=0.8"]
        return URLSession(configuration: configuration)
    }

    // MARK: Loading

    /// Tries the page's candidates in order and stops at the first that loads. Check `Task.isCancelled` afterwards:
    /// a cancelled load reports what it reached and the caller must not publish it.
    func load(page: URL, links: [FaviconLink]) async -> FaviconLoad {
        guard let origin = WebOrigin(url: page) else { return FaviconLoad(icon: nil, attempts: []) }
        var attempts: [FaviconAttempt] = []
        for candidate in FaviconRules.candidates(pageURL: page, links: links) {
            if Task.isCancelled { attempts.append(FaviconAttempt(url: candidate.url, failure: .cancelled)); break }
            if let inline = candidate.inline {
                switch await Self.decoded(.success(inline)) {
                case .success(let image):
                    attempts.append(FaviconAttempt(url: candidate.url, failure: nil))
                    return FaviconLoad(icon: LoadedFavicon(image: image, source: candidate.url), attempts: attempts)
                case .failure(let failure):
                    attempts.append(FaviconAttempt(url: candidate.url, failure: failure))
                    continue
                }
            }
            switch cache.lookup(candidate.url) {
            case .image(let image)?:
                attempts.append(FaviconAttempt(url: candidate.url, failure: nil))
                return FaviconLoad(icon: LoadedFavicon(image: image, source: candidate.url), attempts: attempts)
            case .missing?:
                attempts.append(FaviconAttempt(url: candidate.url, failure: .cachedMissing))
                continue
            case nil:
                break
            }
            switch await fetch(candidate.url, page: origin) {
            case .success(let image):
                cache.store(.image(image), for: candidate.url)
                attempts.append(FaviconAttempt(url: candidate.url, failure: nil))
                return FaviconLoad(icon: LoadedFavicon(image: image, source: candidate.url), attempts: attempts)
            case .failure(let failure):
                if failure.isDefinitive { cache.store(.missing, for: candidate.url) }
                attempts.append(FaviconAttempt(url: candidate.url, failure: failure))
                if failure == .cancelled { return FaviconLoad(icon: nil, attempts: attempts) }
            }
        }
        return FaviconLoad(icon: nil, attempts: attempts)
    }

    private func fetch(_ url: URL, page: WebOrigin) async -> Result<CGImage, FaviconFailure> {
        guard await gate.acquire() else { return .failure(.cancelled) }
        defer { gate.release() }
        let session = session
        let downloaded = await Self.download(url, page: page, session: session)
        if Task.isCancelled { return .failure(.cancelled) }
        return await Self.decoded(downloaded)
    }

    private nonisolated static func decoded(_ downloaded: Result<Data, FaviconFailure>) async -> Result<CGImage, FaviconFailure> {
        switch downloaded {
        case .success(let data):
            let raster = FaviconRules.decode(data)
            if case .failure(.undecodable) = raster, FaviconRules.looksLikeSVG(data) {
                return rasterizeVector(data).map { .success($0) } ?? raster
            }
            return raster
        case .failure(let failure): return .failure(failure)
        }
    }

    /// Draws an SVG icon into a `renderPixels` square bitmap, aspect kept. Nil where the system cannot read SVG
    /// (before macOS 14) or the drawing has no size.
    nonisolated static func rasterizeVector(_ data: Data) -> CGImage? {
        guard let image = NSImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let edge = FaviconRules.renderPixels
        guard let context = CGContext(data: nil, width: edge, height: edge, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        let scale = min(CGFloat(edge) / image.size.width, CGFloat(edge) / image.size.height)
        let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
        let rect = CGRect(x: (CGFloat(edge) - size.width) / 2, y: (CGFloat(edge) - size.height) / 2, width: size.width, height: size.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: rect)
        NSGraphicsContext.restoreGraphicsState()
        return context.makeImage()
    }

    private nonisolated static func download(_ url: URL, page: WebOrigin, session: URLSession) async -> Result<Data, FaviconFailure> {
        let policy = RedirectPolicy(page: page)
        do {
            let (bytes, response) = try await session.bytes(for: policy.request(for: url), delegate: policy)
            if policy.refused { return .failure(.refusedRedirect) }
            guard let http = response as? HTTPURLResponse else { return .failure(.network) }
            guard http.statusCode == 200 else { return .failure(.status(http.statusCode)) }
            if http.expectedContentLength > Int64(FaviconRules.maxTransferBytes) { return .failure(.tooLarge) }
            var data = Data()
            for try await byte in bytes {
                data.append(byte)
                if data.count > FaviconRules.maxTransferBytes { return .failure(.tooLarge) }
            }
            return .success(data)
        } catch {
            if policy.refused { return .failure(.refusedRedirect) }
            return .failure(Task.isCancelled || (error as? URLError)?.code == .cancelled ? .cancelled : .network)
        }
    }
}

/// Re-applies the origin policy to every redirect hop and refuses authentication challenges. A refused redirect leaves
/// the 3xx response as the final answer, which is then rejected by its status.
private final class RedirectPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    private let page: WebOrigin
    private let lock = NSLock()
    private var hops = 0
    private var wasRefused = false

    init(page: WebOrigin) { self.page = page }

    var refused: Bool { lock.lock(); defer { lock.unlock() }; return wasRefused }

    func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 8)
        request.httpShouldHandleCookies = false
        return request
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        followed(from: response.url, to: request.url)
    }

    private func followed(from: URL?, to: URL?) -> URLRequest? {
        lock.lock(); defer { lock.unlock() }
        hops += 1
        guard let from, let to, FaviconRules.allowsRedirect(from: from, to: to, page: page, hop: hops) else {
            wasRefused = true
            return nil
        }
        return request(for: to)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }
}

/// Counting gate for concurrent icon requests. Waiters are served in order; a cancelled waiter leaves the queue and
/// never takes a slot.
@MainActor
private final class FetchGate {
    private var free: Int
    private var nextID = 0
    private var waiters: [(id: Int, continuation: CheckedContinuation<Bool, Never>)] = []

    init(slots: Int) { free = max(1, slots) }

    /// False when the caller was cancelled before a slot became available.
    func acquire() async -> Bool {
        if Task.isCancelled { return false }
        if free > 0, waiters.isEmpty { free -= 1; return true }
        let id = nextID
        nextID += 1
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false); return }
                waiters.append((id, continuation))
            }
        } onCancel: {
            Task { @MainActor in self.cancel(id) }
        }
    }

    func release() {
        if waiters.isEmpty { free += 1 } else { waiters.removeFirst().continuation.resume(returning: true) }
    }

    private func cancel(_ id: Int) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else { return }
        waiters.remove(at: index).continuation.resume(returning: false)
    }
}
