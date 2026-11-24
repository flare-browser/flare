import Foundation

/// Why a link cannot be previewed in Peek. Peek loads pages into a real web view, so it only accepts ordinary web
/// pages; everything else is refused by name rather than silently ignored.
enum PeekBlock: Error, Equatable, CustomStringConvertible {
    case missingAddress
    case unsupportedScheme(String)
    case noHost
    case embeddedCredentials

    var description: String {
        switch self {
        case .missingAddress: return "This link has no address to preview."
        case .unsupportedScheme(let scheme) where scheme.isEmpty: return "Peek can only preview http and https links."
        case .unsupportedScheme(let scheme): return "Peek can only preview http and https links, not \(scheme): links."
        case .noHost: return "This link has no host name to preview."
        case .embeddedCredentials: return "Peek won't open a link that carries a user name or password."
        }
    }
}

/// What the page's click looked like, reduced to the facts Peek's rule needs. Built by the engine from a navigation
/// action; kept free of WebKit so the rule is plain data.
struct PeekGesture: Equatable {
    var shift = false
    var command = false
    var option = false
    var control = false
    /// A link was activated (as opposed to a form, script, reload or history navigation).
    var isLinkActivation = false
    /// The clicked link lives in the top-level page, not in an iframe.
    var fromMainFrame = true
    /// WebKit's button number: 0 when there is no mouse event, 1 for the primary button, 2 secondary, 4 middle.
    var button = 1
}

enum PeekRules {
    /// Primary-button clicks only; context-menu and middle clicks keep their own meaning.
    static let primaryButtons: Set<Int> = [1]

    /// True when the click is a plain Shift-click on a main-page link. Any other modifier keeps its own meaning, and
    /// an ordinary click never previews.
    static func requestsPeek(_ gesture: PeekGesture) -> Bool {
        gesture.shift && !gesture.command && !gesture.option && !gesture.control
            && gesture.isLinkActivation && gesture.fromMainFrame && primaryButtons.contains(gesture.button)
    }

    /// True when the click is an Option-Command-click on a main-page link: it opens in Quick Window.
    static func requestsLittleWindow(_ gesture: PeekGesture) -> Bool {
        gesture.option && gesture.command && !gesture.shift && !gesture.control
            && gesture.isLinkActivation && gesture.fromMainFrame && primaryButtons.contains(gesture.button)
    }

    /// True when an unmodified primary click on a main-page link leaves the page's site. Pinned tabs and Favorites
    /// preview such links instead of navigating away from the page they keep.
    static func requestsAutomaticPeek(_ gesture: PeekGesture, from page: URL?, to target: URL?) -> Bool {
        guard !gesture.shift, !gesture.command, !gesture.option, !gesture.control,
              gesture.isLinkActivation, gesture.fromMainFrame, primaryButtons.contains(gesture.button),
              let from = siteHost(page), let to = siteHost(target) else { return false }
        return !sameSite(from, to)
    }

    /// The lowercased host of an http(s) address, without a leading "www.".
    static func siteHost(_ url: URL?) -> String? {
        guard let url, let scheme = url.scheme?.lowercased(), AddressResolver.allowedSchemes.contains(scheme),
              var host = url.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasSuffix(".") { host.removeLast() }
        if host.hasPrefix("www.") { host.removeFirst(4) }
        return host
    }

    /// Hosts belong to one site when they are equal or one is a subdomain of the other (mail.example.com and
    /// example.com). Sibling subdomains of a shared suffix are separate sites; no public-suffix list is consulted.
    static func sameSite(_ a: String, _ b: String) -> Bool {
        a == b || a.hasSuffix("." + b) || b.hasSuffix("." + a)
    }

    /// The address Peek may load, or why it won't. Only http(s) pages with a host and no embedded credentials.
    static func evaluate(_ url: URL?) -> Result<URL, PeekBlock> {
        guard let url else { return .failure(.missingAddress) }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return .failure(.missingAddress) }
        let scheme = components.scheme?.lowercased() ?? ""
        guard AddressResolver.allowedSchemes.contains(scheme) else { return .failure(.unsupportedScheme(scheme)) }
        guard let host = components.host, !host.isEmpty else { return .failure(.noHost) }
        guard components.user == nil, components.password == nil else { return .failure(.embeddedCredentials) }
        return .success(url)
    }

    /// The text "Copy Link" puts on the pasteboard: the page's own address without credentials, nil when it is not a
    /// web address worth copying.
    static func copyableAddress(_ url: URL?) -> String? { SessionSanitizer.persistableURL(url) }

    /// The host shown in the preview's header; the full address when there is none.
    static func displayHost(_ url: URL?) -> String {
        guard let url else { return "" }
        return url.host ?? url.absoluteString
    }
}
