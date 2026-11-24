import Foundation

enum ConnectionStatus: Equatable {
    case blank, loading, failed, unknown, encrypted, mixedContent, unencrypted, local
    /// Missing TLS metadata is not evidence that navigation failed or that content is insecure.
    static func resolve(url: URL?, loading: Bool, failed: Bool, hasTrust: Bool, secureContent: Bool) -> ConnectionStatus {
        guard let url else { return .blank }
        if failed { return .failed }
        if loading { return .loading }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return .local }
        if url.scheme?.lowercased() == "http" { return .unencrypted }
        guard hasTrust else { return .unknown }
        return secureContent ? .encrypted : .mixedContent
    }
    var title: String {
        switch self {
        case .blank: return "No page loaded"
        case .loading: return "Loading connection…"
        case .failed: return "Page did not load"
        case .unknown: return "Connection details unavailable"
        case .encrypted: return "Encrypted HTTPS connection"
        case .mixedContent: return "HTTPS page includes insecure content"
        case .unencrypted: return "Connection is not encrypted"
        case .local: return "Local browser page"
        }
    }
    var symbol: String {
        switch self {
        case .encrypted: return "lock.fill"
        case .mixedContent, .unencrypted, .failed: return "exclamationmark.triangle"
        case .loading: return "ellipsis"
        default: return "link"
        }
    }
}
enum PageAddress {
    static func label(_ url: URL?, full: Bool) -> String {
        guard let url else { return "Search or enter address" }
        // Credentials never belong in browser chrome, even for a transient navigation.
        var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        components?.user = nil; components?.password = nil
        guard !full, let host = components?.host else { return components?.url?.absoluteString ?? "Page" }
        return host + (components?.port.map { ":\($0)" } ?? "")
    }
}
