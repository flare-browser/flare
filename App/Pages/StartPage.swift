import Foundation
import SwiftUI

/// The blank new tab for regular profiles: the Space colour and nothing else, replacing `chrome://new-tab-page/` when the new-tab setting is "Blank tab".
/// One self-contained `data:` page: no network, no web fonts, nothing loaded. A warm hand-drawn wallpaper (painted gradients,
/// doodle strokes and paper grain, all inline SVG/CSS), a search box that submits to the person's default search engine, their
/// favourites, a clock, and a few handwritten margin notes in macOS's built-in handwriting fonts.
///
/// Everything interpolated is escaped for its context (`escape`); colours come from parsed numbers, never raw theme text. The
/// only script is a constant clock, and the page's Content-Security-Policy forbids everything else.
enum FlareStartPage {
    static let title = "New Tab"
    static let searchPlaceholder = "Search or enter address"
    /// How many engine patches Flare applies to Chromium (Chromium/cef-patches/series.json).
    static let enginePatchCount = 24
    /// Margin notes, in the first person, from facts in this repository only.
    static let notes = [
        "one person,\none browser",
        "a Chromium engine,\nrebuilt from source",
        "\(enginePatchCount) engine patches,\nbuilt by hand, one at a time",
        "nothing on this page\nphones home",
    ]
    static let maxFavorites = 10

    struct Favorite: Equatable {
        var title: String
        var address: String
        /// The kept site icon as a `data:image/png;base64,` address (`ChromiumFaviconRules.startPageDataURI`); nil shows the letter.
        var icon: String?
        init(title: String, address: String, icon: String? = nil) { self.title = title; self.address = address; self.icon = icon }
    }

    // MARK: Escaping

    /// Text and attribute-value escaping; control characters are dropped.
    static func escape(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            case "'": out += "&#39;"
            default:
                if scalar.value < 0x20 && scalar != "\n" && scalar != "\t" || scalar.value == 0x7F { continue }
                out.unicodeScalars.append(scalar)
            }
        }
        return out
    }

    // MARK: Search

    /// The engine's GET form: where it submits, the query field's name and any fixed fields, derived from the engine's own search address.
    struct SearchForm {
        var action: String
        var field: String
        var hidden: [(name: String, value: String)]
        var origin: String
    }

    static func searchForm(for engine: SearchEngine) -> SearchForm {
        let marker = "flare-query-marker"
        guard let url = engine.searchURL(for: marker), var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let scheme = parts.scheme, scheme == "https", let host = parts.host, !host.isEmpty,
              let field = parts.queryItems?.first(where: { $0.value == marker })?.name else {
            return searchForm(for: .google)
        }
        let hidden = (parts.queryItems ?? []).filter { $0.value != marker }.map { (name: $0.name, value: $0.value ?? "") }
        parts.query = nil; parts.fragment = nil
        let origin = "\(scheme)://\(host)" + (parts.port.map { ":\($0)" } ?? "")
        return SearchForm(action: parts.string ?? origin + "/", field: field, hidden: hidden, origin: origin)
    }

    // MARK: Colour

    typealias RGB = ChromiumThemeContrast.RGB
    private static func css(_ c: RGB) -> String {
        func byte(_ v: Double) -> Int { Int((min(1, max(0, v.isFinite ? v : 0)) * 255).rounded()) }
        return "rgb(\(byte(c.r)),\(byte(c.g)),\(byte(c.b)))"
    }
    private static func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB { (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t) }
    private static func rgb(_ r: Int, _ g: Int, _ b: Int) -> RGB { (Double(r) / 255, Double(g) / 255, Double(b) / 255) }

    private struct Tokens {
        var bg: RGB, ink: RGB, sub: RGB, doodle: RGB, a1: RGB, a2: RGB, a3: RGB
        var card: String, line: String
        var grainBlend: String
        func block() -> String {
            "--bg:\(css(bg));--ink:\(css(ink));--sub:\(css(sub));--doodle:\(css(doodle));--a1:\(css(a1));--a2:\(css(a2));--a3:\(css(a3));--card:\(card);--line:\(line);--grain:\(grainBlend)"
        }
    }
    private static let light = Tokens(bg: rgb(247, 236, 219), ink: rgb(58, 40, 29), sub: rgb(107, 84, 66), doodle: rgb(184, 92, 56),
                                      a1: rgb(240, 169, 122), a2: rgb(232, 195, 106), a3: rgb(169, 189, 143),
                                      card: "rgba(255,250,242,.82)", line: "rgba(90,58,36,.2)", grainBlend: "multiply")
    private static let dark = Tokens(bg: rgb(31, 22, 18), ink: rgb(244, 231, 214), sub: rgb(205, 185, 164), doodle: rgb(228, 154, 115),
                                     a1: rgb(192, 103, 63), a2: rgb(181, 138, 52), a3: rgb(111, 138, 98),
                                     card: "rgba(52,38,30,.82)", line: "rgba(255,236,214,.2)", grainBlend: "screen")

    /// The warm palette, tinted by the Space theme's colours (blobs and doodles) while the text stays on the warm paper so it
    /// reads in whichever scheme the theme's contrast rule chose.
    private static func tokens(theme: WorkspaceTheme?, scheme: ColorScheme) -> Tokens {
        var t = scheme == .dark ? dark : light
        guard let theme else { return t }
        let colours = theme.points.compactMap { WorkspaceTheme.rgb($0.hex) }
        guard !colours.isEmpty else { return t }
        let amount = 0.75
        let pick = { (i: Int, fallback: RGB) -> RGB in i < colours.count ? mix(fallback, colours[i], amount) : fallback }
        t.a1 = pick(0, t.a1); t.a2 = pick(1, t.a2); t.a3 = pick(2, t.a3)
        t.doodle = mix(colours[0], t.ink, 0.25)
        t.bg = mix(t.bg, colours[0], 0.06)
        return t
    }

    // MARK: Page

    static func initial(of title: String) -> String {
        guard let first = title.trimmingCharacters(in: .whitespacesAndNewlines).first else { return "•" }
        return String(first).uppercased()
    }

    /// A favourite's web address, or nil for anything that is not a plain http(s) address (a `javascript:` address never links).
    static func safeAddress(_ address: String) -> String? {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let parts = URLComponents(string: trimmed), let scheme = parts.scheme?.lowercased(), scheme == "http" || scheme == "https",
              let host = parts.host, !host.isEmpty else { return nil }
        return parts.string
    }

    /// `scheme` is the one the theme's contrast rule picked; nil (no theme) lets the page follow the system's light or dark.
    static func html(engine: SearchEngine, favorites: [Favorite], theme: WorkspaceTheme?, scheme: ColorScheme?) -> String {
        let form = searchForm(for: engine)
        let base = tokens(theme: theme, scheme: scheme ?? .light)
        let darkBlock = scheme == nil ? "@media (prefers-color-scheme:dark){:root{\(tokens(theme: theme, scheme: .dark).block())}}" : ""
        let colorScheme = scheme == nil ? "light dark" : (scheme == .dark ? "dark" : "light")
        let hidden = form.hidden.map { "<input type=\"hidden\" name=\"\(escape($0.name))\" value=\"\(escape($0.value))\">" }.joined()
        var seen = Set<String>()
        let tiles = favorites.compactMap { favorite -> String? in
            guard let address = safeAddress(favorite.address), seen.insert(address).inserted else { return nil }
            let shown = favorite.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let label = shown.isEmpty ? (URLComponents(string: address)?.host ?? address) : shown
            // Only an icon in the exact form `ChromiumFaviconRules` makes is embedded, so the CSP (`img-src data:`) is all the page needs.
            let glyph = favorite.icon.flatMap { ChromiumFaviconRules.isStartPageDataURI($0) ? "<img src=\"\($0)\" alt=\"\" width=\"32\" height=\"32\">" : nil } ?? escape(initial(of: label))
            return "<a class=\"tile\" href=\"\(escape(address))\" title=\"\(escape(label))\"><span class=\"dot c\(seen.count % 3)\">\(glyph)</span><span class=\"name\">\(escape(label))</span></a>"
        }.prefix(maxFavorites).joined()
        let favoriteRow = tiles.isEmpty ? "" : "<nav class=\"tiles\" aria-label=\"Favorites\">\(tiles)</nav>"
        let noteHTML = notes.enumerated().map { index, note in
            "<p class=\"note n\(index + 1)\">\(escape(note).replacingOccurrences(of: "\n", with: "<br>"))</p>"
        }.joined()
        let csp = "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src data:; form-action \(escape(form.origin)); base-uri 'none'"
        return """
        <!doctype html><html lang="en" data-flare-page="start"><head><meta charset="utf-8"><title>\(title)</title>
        <meta name="viewport" content="width=device-width,initial-scale=1"><meta name="color-scheme" content="\(colorScheme)">
        <meta http-equiv="Content-Security-Policy" content="\(csp)">
        <style>
        :root{color-scheme:\(colorScheme);\(base.block())}
        \(darkBlock)
        *{box-sizing:border-box}
        html,body{height:100%;margin:0}
        body{position:relative;overflow:hidden;background:var(--bg);color:var(--ink);font:16px -apple-system,system-ui,sans-serif;
        display:flex;align-items:center;justify-content:center}
        .paint,.grain{position:fixed;inset:0;width:100%;height:100%;pointer-events:none}
        .paint .blob{opacity:.42}.paint .doodle{fill:none;stroke:var(--doodle);stroke-width:3;stroke-linecap:round;stroke-linejoin:round;opacity:.5}
        .grain{mix-blend-mode:var(--grain);opacity:.5}
        main{position:relative;z-index:1;width:min(640px,calc(100% - 48px));text-align:center}
        .hand{font-family:'Bradley Hand','Noteworthy','Snell Roundhand',cursive}
        #hello{margin:0;font-size:44px;font-weight:600;line-height:1.1}
        #clock{margin:6px 0 0;font-size:20px;color:var(--sub)}#date{margin:2px 0 26px;font-size:15px;color:var(--sub)}
        form{display:flex;align-items:center;gap:10px;padding:6px 8px 6px 20px;border:1.5px solid var(--line);border-radius:999px;background:var(--card);
        box-shadow:0 8px 28px rgba(60,30,10,.12)}
        form:focus-within{border-color:var(--doodle)}
        input[type=search]{flex:1;min-width:0;height:44px;border:0;outline:0;background:transparent;color:var(--ink);font:inherit;font-size:18px}
        input::placeholder{color:var(--sub)}
        button{height:38px;padding:0 18px;border:0;border-radius:999px;background:var(--doodle);color:var(--bg);font:inherit;font-weight:600;cursor:pointer}
        .tiles{display:flex;flex-wrap:wrap;justify-content:center;gap:14px 10px;margin-top:34px}
        .tile{display:flex;flex-direction:column;align-items:center;width:84px;text-decoration:none;color:var(--ink);font-size:12.5px}
        .dot{display:flex;align-items:center;justify-content:center;width:54px;height:54px;border-radius:50% 46% 52% 48%;font-size:22px;font-weight:600;color:var(--ink);
        border:1.5px solid var(--line);margin-bottom:6px}
        .dot img{width:32px;height:32px;object-fit:contain;border-radius:7px}
        .c0{background:var(--a1)}.c1{background:var(--a2)}.c2{background:var(--a3)}
        .dot{transition:transform .12s ease-out}
        .tile:hover .dot,.tile:focus-visible .dot{transform:rotate(-6deg) scale(1.06)}
        @media (prefers-reduced-motion:reduce){.dot{transition:none}.tile:hover .dot,.tile:focus-visible .dot{transform:none}}
        .name{max-width:84px;overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
        .note{position:fixed;z-index:1;margin:0;font-family:'Bradley Hand','Noteworthy','Snell Roundhand',cursive;font-size:23px;line-height:1.25;color:var(--sub);
        transform:rotate(-4deg);pointer-events:none}
        .n1{left:5%;top:16%}.n2{right:5%;top:22%;transform:rotate(3deg)}.n3{left:6%;bottom:14%;transform:rotate(2deg)}.n4{right:6%;bottom:12%;transform:rotate(-3deg);font-size:20px}
        @media (max-width:1040px){.note{display:none}}
        @media (max-height:560px){#hello{font-size:34px}.tiles{margin-top:20px}}
        </style></head><body>
        <svg class="paint" viewBox="0 0 1440 900" preserveAspectRatio="xMidYMid slice" aria-hidden="true">
        <defs><filter id="wobble" x="-10%" y="-10%" width="120%" height="120%"><feTurbulence type="fractalNoise" baseFrequency=".012" numOctaves="2" seed="7" result="n"/>
        <feDisplacementMap in="SourceGraphic" in2="n" scale="34"/></filter>
        <filter id="pen"><feTurbulence type="fractalNoise" baseFrequency=".05" numOctaves="2" seed="3" result="n"/><feDisplacementMap in="SourceGraphic" in2="n" scale="3.5"/></filter>
        <radialGradient id="g1"><stop offset="0" stop-color="var(--a1)"/><stop offset="1" stop-color="var(--a1)" stop-opacity="0"/></radialGradient>
        <radialGradient id="g2"><stop offset="0" stop-color="var(--a2)"/><stop offset="1" stop-color="var(--a2)" stop-opacity="0"/></radialGradient>
        <radialGradient id="g3"><stop offset="0" stop-color="var(--a3)"/><stop offset="1" stop-color="var(--a3)" stop-opacity="0"/></radialGradient></defs>
        <g filter="url(#wobble)"><ellipse class="blob" cx="260" cy="190" rx="470" ry="330" fill="url(#g1)"/><ellipse class="blob" cx="1220" cy="260" rx="430" ry="320" fill="url(#g2)"/>
        <ellipse class="blob" cx="880" cy="800" rx="560" ry="300" fill="url(#g3)"/><ellipse class="blob" cx="130" cy="780" rx="360" ry="250" fill="url(#g2)"/></g>
        <g filter="url(#pen)"><path class="doodle" d="M150 520 q40-70 90-20 t90-10 t80 40"/><path class="doodle" d="M1180 640 q30-60 80-30 t70 30 t60-20"/>
        <path class="doodle" d="M1290 120 m-34 0 a34 34 0 1 1 34 34 a24 24 0 1 1-24-24 a14 14 0 1 1 14 14"/><path class="doodle" d="M1296 52 v-30 M1340 70 l22-22 M1356 124 h30 M1250 70 l-22-22"/>
        <path class="doodle" d="M360 80 l10 24 26 2 -20 17 7 25 -23-14 -23 14 7-25 -20-17 26-2z"/><path class="doodle" stroke-dasharray="2 14" d="M240 840 C420 760 560 880 760 810 S1020 760 1120 850"/>
        <path class="doodle" d="M70 300 q-14 40 18 74 M70 374 l-2-26 M70 374 l24-10"/><path class="doodle" d="M980 90 q40-34 80 0 M1000 118 q22-16 44 0"/></g>
        </svg>
        <svg class="grain" aria-hidden="true"><filter id="paper" x="0" y="0" width="100%" height="100%"><feTurbulence type="fractalNoise" baseFrequency=".85" numOctaves="3" seed="11" stitchTiles="stitch"/>
        <feColorMatrix values="0 0 0 0 .35  0 0 0 0 .25  0 0 0 0 .18  0 0 0 .55 -.12"/></filter><rect width="100%" height="100%" filter="url(#paper)"/></svg>
        \(noteHTML)
        <main><h1 id="hello" class="hand">Hello</h1><p id="clock"></p><p id="date"></p>
        <form method="get" action="\(escape(form.action))" autocomplete="off"><input type="search" name="\(escape(form.field))" placeholder="\(searchPlaceholder)" aria-label="\(searchPlaceholder)" spellcheck="false">\(hidden)<button type="submit">Search</button></form>
        \(favoriteRow)</main>
        <script>(function(){var c=document.getElementById('clock'),d=document.getElementById('date'),g=document.getElementById('hello');function tick(){var n=new Date(),h=n.getHours();c.textContent=n.toLocaleTimeString([],{hour:'numeric',minute:'2-digit'});d.textContent=n.toLocaleDateString([],{weekday:'long',month:'long',day:'numeric'});g.textContent=h<5?'Still up?':h<12?'Good morning':h<18?'Good afternoon':'Good evening'}tick();setInterval(tick,15000)})()</script>
        </body></html>
        """
    }

    // MARK: Address

    private static let urlPrefix = "data:text/html;charset=utf-8;base64,"
    /// Base64 of the page's fixed opening, cut to a multiple of three bytes so it is a prefix of every page's encoding.
    private static let addressMarker: String = {
        let head = Array(#"<!doctype html><html lang="en" data-flare-page="start">"#.utf8)
        return urlPrefix + Data(head.prefix(head.count / 3 * 3)).base64EncodedString()
    }()

    static func address(forHTML html: String) -> String { urlPrefix + Data(html.utf8).base64EncodedString() }

    /// Whether `address` is a start page of this kind: it shows as an empty New Tab, never as the page's own `data:` text.
    static func isStartPageAddress(_ address: String?) -> Bool { address?.hasPrefix(addressMarker) == true }

    /// The address every blank tab of a regular window loads: the page set in Settings ▸ "New tabs open: A web page" (stored
    /// already checked as an http(s) address), else the blank start page. Chromium's landing page is never shown.
    static func newTabAddress(settings: AppSettings, favorites: [Favorite], theme: WorkspaceTheme?, systemScheme: ColorScheme) -> String {
        if let homepage = settings.homepage, URL(string: homepage).flatMap(SessionSanitizer.persistableURL) != nil { return homepage }
        // No start page: a blank tab is the Space's own colour and nothing else (the command bar is where you search).
        let scheme = theme.map { ChromiumThemeContrast.scheme(for: $0, inherited: systemScheme) }
        return address(forHTML: blankHTML(theme: theme, scheme: scheme))
    }

    /// The empty page: the theme's background colour, no text, no search box, no doodles.
    static func blankHTML(theme: WorkspaceTheme?, scheme: ColorScheme?) -> String {
        let base = tokens(theme: theme, scheme: scheme ?? .light)
        let darkBlock = scheme == nil ? "@media (prefers-color-scheme:dark){:root{\(tokens(theme: theme, scheme: .dark).block())}}" : ""
        return #"<!doctype html><html lang="en" data-flare-page="start"><head><meta charset="utf-8"><title>New Tab</title>"#
            + "<style>:root{\(base.block())}\(darkBlock)html,body{margin:0;height:100%;background:var(--bg)}</style></head><body></body></html>"
    }
}

extension FlareStartPage {
    /// Whether `address` is one of Chromium's own new-tab landing pages (`chrome://newtab`, `chrome://new-tab-page`, the untrusted
    /// frame, the legacy `chrome-search://local-ntp`, `about:newtab`), compared by scheme and exact host, case-insensitively.
    /// `about:blank` is not one: a page that navigates there deliberately is left alone.
    static func isChromiumNewTabAddress(_ address: String) -> Bool {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text == "about:newtab" || text.hasPrefix("about:newtab?") || text.hasPrefix("about:newtab#") { return true }
        let hosts: [String: Set<String>] = [
            "chrome": ["newtab", "new-tab-page", "new-tab-page-third-party", "ntp"],
            "chrome-untrusted": ["new-tab-page"],
            "chrome-search": ["local-ntp", "most-visited", "remote-ntp", "ntp"],
        ]
        // Google's own hosted landing page, which Chromium loads as the new tab page when Google is the search engine.
        if let parts = URLComponents(string: text), parts.scheme == "https", let host = parts.host,
           host == "www.google.com" || (host.hasPrefix("www.google.") && !host.dropFirst(11).contains(".") || host.hasPrefix("www.google.co.")),
           parts.path.hasPrefix("/_/chrome/newtab") { return true }
        guard let colon = text.firstIndex(of: ":"), let allowed = hosts[String(text[..<colon])] else { return false }
        let rest = text[text.index(after: colon)...]
        guard rest.hasPrefix("//") else { return false }
        let host = rest.dropFirst(2).prefix { $0 != "/" && $0 != "?" && $0 != "#" }
        return allowed.contains(String(host))
    }
}

/// For the native shell: whether an address is a Chromium new-tab landing page that Flare's start page replaces.
@_cdecl("FlareLayoutIsChromiumNewTabAddress")
public func flareLayoutIsChromiumNewTabAddress(_ address: UnsafePointer<CChar>?) -> Bool {
    address.map { FlareStartPage.isChromiumNewTabAddress(String(cString: $0)) } ?? false
}

/// For the native shell: whether a page address is Flare's start page, which counts as a blank new tab there.
@_cdecl("FlareLayoutIsStartPageAddress")
public func flareLayoutIsStartPageAddress(_ address: UnsafePointer<CChar>?) -> Bool {
    address.map { FlareStartPage.isStartPageAddress(String(cString: $0)) } ?? false
}
