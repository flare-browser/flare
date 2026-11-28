import Foundation

// Top-strip address pill: a breadcrumb (host / path segments) and the bookmark star. Pure rules only; the views are in
// TopStripView.swift. The URL is parsed once here (URLComponents), never re-split by the view.

struct ChromiumAddressCrumbs: Equatable {
    var host: String
    var segments: [String]

    /// Host and path segments of a web address (http, https, ftp). nil for a new page, an internal page or an address with no
    /// host, so the caller keeps the plain text. A leading "www." is dropped from the display host; query and fragment never show.
    static func parse(url: String?) -> ChromiumAddressCrumbs? {
        guard !ChromiumAddressDisplay.isNewPage(url), let raw = url?.trimmingCharacters(in: .whitespacesAndNewlines),
              let parts = URLComponents(string: raw), let scheme = parts.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme),
              var host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        if host.hasPrefix("www."), host.count > 4 { host.removeFirst(4) }
        let segments = parts.path.split(separator: "/", omittingEmptySubsequences: true).map { String($0).removingPercentEncoding ?? String($0) }
        return ChromiumAddressCrumbs(host: host, segments: segments)
    }

    enum Part: Equatable { case host(String), segment(String), ellipsis }

    /// Characters a part costs, with its separator.
    private static func cost(_ part: Part) -> Int {
        switch part { case .host(let s): return s.count; case .segment(let s): return s.count + 3; case .ellipsis: return 4 }
    }

    /// The parts to draw in about `budget` characters. A narrow pane (`fade`) keeps every part and its leading text; the view fades
    /// the end. Otherwise the host stays, the last segment stays, and the most trailing segments that fit follow an ellipsis that
    /// stands for the middle ones. If even host and last segment do not fit, they are still returned and the view truncates.
    func parts(budget: Int, fade: Bool) -> [Part] {
        let all: [Part] = [.host(host)] + segments.map { .segment($0) }
        if fade || all.map(Self.cost).reduce(0, +) <= budget || segments.count < 2 { return all }
        for keep in stride(from: segments.count - 1, through: 1, by: -1) {
            let tail = Array(all.suffix(keep))
            let candidate: [Part] = [.host(host), .ellipsis] + tail
            if candidate.map(Self.cost).reduce(0, +) <= budget { return candidate }
        }
        return [.host(host), .ellipsis, all[all.count - 1]]
    }

    /// The whole address as the accessibility label and tooltip: "host / a / b".
    var spoken: String { ([host] + segments).joined(separator: " / ") }
}

/// The bookmark star at the pill's trailing end: Add to Favorites / Remove from Favorites (the sidebar row menu's own actions).
enum ChromiumAddressStar: Equatable {
    case hidden, disabled, add, remove
    static let size: CGFloat = 24
    /// A pill narrower than this has no room for the star beside the address.
    static let minPill: CGFloat = 160

    static func state(record: UUID?, canSave: Bool, isFavorite: Bool, isPrivate: Bool, newPage: Bool, width: CGFloat) -> ChromiumAddressStar {
        guard !newPage, width.isFinite, width >= minPill else { return .hidden }
        if isFavorite { return record == nil || isPrivate ? .disabled : .remove }
        return record != nil && canSave && !isPrivate ? .add : .disabled
    }
    var symbol: String { self == .remove ? "star.fill" : "star" }
    var label: String { self == .remove ? "Remove from Favorites" : "Add to Favorites" }
    var enabled: Bool { self == .add || self == .remove }
    /// Characters of address text the pill can hold: the width less its padding, mark and star, at about 7 pt a character.
    static func budget(width: CGFloat, star: Bool) -> Int {
        guard width.isFinite else { return 0 }
        return max(0, Int((width - 20 - 6 - 11 - (star ? size + 4 : 0)) / 7))
    }
}
