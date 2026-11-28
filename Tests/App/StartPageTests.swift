import Foundation
import SwiftUI

// Flare's own start page (App/Pages/StartPage.swift): escaping, search form, favourites, theme, address and setting rules. Windowless.

@MainActor
func runStartPageTests() {
    typealias P = FlareStartPage
    let hostile = [#"<script>alert(1)</script>"#, #""><img src=x onerror=alert(1)>"#, #"' onmouseover='alert(1)"#, "a&b <b>", "line\u{0}break\u{7}", "</style><script>x()</script>"]
    let favorites = hostile.map { P.Favorite(title: $0, address: "https://example.com/?q=\($0.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "")") }
        + [P.Favorite(title: "js", address: "javascript:alert(1)"), P.Favorite(title: "data", address: "data:text/html,<script>x</script>"),
           P.Favorite(title: "quote", address: #"https://example.com/" onmouseover="alert(1)"#), P.Favorite(title: "ok", address: "https://swift.org/")]
    var theme = WorkspaceTheme(primary: "#3B82F6", secondary: "#F472B6")
    let html = P.html(engine: .duckDuckGo, favorites: favorites, theme: theme, scheme: .light)

    check(html.components(separatedBy: "<script").count == 2, "exactly one script: the constant clock")
    check(!html.contains("<script>alert") && !html.contains("<img") && !html.contains("</style><script>"), "hostile titles never become markup")
    check(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;") && html.contains("a&amp;b &lt;b&gt;"), "hostile titles are escaped as text")
    check(!html.contains("\u{0}") && !html.contains("\u{7}"), "control characters are dropped")
    check(!html.lowercased().contains("javascript:") && !html.contains("data:text/html,"), "non-web favourite addresses are not linked")
    check(!html.contains(#"" onmouseover="#), "a quote in an address cannot open an attribute")
    check(html.contains(#"href="https://swift.org/""#), "a plain favourite links")
    check(P.safeAddress("JAVASCRIPT:1") == nil && P.safeAddress("ftp://x.org/") == nil && P.safeAddress("https:///x") == nil && P.safeAddress("http://a.b/c") == "http://a.b/c", "address rule")
    check(P.escape("<>&\"'") == "&lt;&gt;&amp;&quot;&#39;", "escape covers markup and quotes")

    // No network and no external fonts.
    for banned in ["<link", "@import", "url(http", "src=\"http", "src='http", "<iframe", "<img", "@font-face", "fonts.googleapis", "<object", "<embed"]
    { check(!html.contains(banned), "nothing loads from the network: \(banned)") }
    check(html.contains("Bradley Hand") && html.contains("Noteworthy") && html.contains("Snell Roundhand") && html.contains("cursive"), "built-in handwriting fonts only")
    check(html.contains("Content-Security-Policy") && html.contains("default-src 'none'") && html.contains("form-action https://duckduckgo.com"), "CSP locks the page to its search engine")
    check(html.contains("feTurbulence") && html.contains("feDisplacementMap"), "wallpaper uses SVG filters for grain and hand-drawn wobble")

    // Search form per engine.
    for engine in SearchEngine.allCases {
        let form = P.searchForm(for: engine)
        check(form.action.hasPrefix("https://") && !form.action.contains("?") && !form.field.isEmpty, "\(engine) form is an https GET with a query field")
        let page = P.html(engine: engine, favorites: [], theme: nil, scheme: nil)
        check(page.contains("action=\"\(P.escape(form.action))\"") && page.contains("name=\"\(form.field)\"") && page.contains("form-action \(form.origin)"), "\(engine) page submits to its engine")
        check(engine.searchURL(for: "x")?.absoluteString.hasPrefix(form.action) == true, "\(engine) form matches the engine's own search address")
    }
    check(P.searchForm(for: .yahoo).field == "p" && P.searchForm(for: .google).field == "q", "field names come from the engine")

    // Favourites: omitted when none, capped, deduplicated.
    check(!P.html(engine: .google, favorites: [], theme: nil, scheme: nil).contains("class=\"tiles\""), "no favourites, no row")
    let many = (0..<30).map { P.Favorite(title: "Site \($0)", address: "https://s\($0).example.com/") } + [P.Favorite(title: "dup", address: "https://s0.example.com/")]
    check(P.html(engine: .google, favorites: many, theme: nil, scheme: nil).components(separatedBy: "class=\"tile\"").count - 1 == P.maxFavorites, "favourites are capped")
    check(P.html(engine: .google, favorites: [P.Favorite(title: "", address: "https://empty.example.org/x")], theme: nil, scheme: nil).contains(">empty.example.org<"), "an untitled favourite shows its host")

    // Notes: only facts from this repository, with the patch count.
    check(P.notes.contains { $0.contains("one person") } && P.notes.contains { $0.contains("\(P.enginePatchCount) engine patches") } && html.contains("rebuilt from source"), "margin notes say the solo, hand-built story")
    check(P.enginePatchCount == 24, "the patch count matches Chromium/cef-patches (update both together)")

    // Theme and scheme.
    let warm = P.html(engine: .google, favorites: [], theme: nil, scheme: nil)
    check(warm.contains("prefers-color-scheme:dark") && warm.contains("color-scheme:light dark") && warm.contains("--bg:rgb(247,236,219)"), "no theme: warm palette, system light or dark")
    check(html.contains("color-scheme:light") && !html.contains("prefers-color-scheme") && html.contains("--bg:"), "a theme fixes the scheme the contrast rule chose")
    check(html != P.html(engine: .duckDuckGo, favorites: favorites, theme: nil, scheme: .light), "the theme tints the page")
    check(P.html(engine: .google, favorites: [], theme: theme, scheme: .dark).contains("color-scheme:dark"), "dark scheme")
    theme.appearance = .dark
    check(P.newTabAddress(settings: startPage(), favorites: [], theme: theme, systemScheme: .light)  .contains(P.address(forHTML: "").prefix(10)), "a dark-forced theme still builds")

    // Address.
    let address = P.address(forHTML: html)
    check(P.isStartPageAddress(address) && !P.isStartPageAddress(nil) && !P.isStartPageAddress(FlareIncognitoStartPage.url) && !P.isStartPageAddress("https://example.com/"), "the start page is recognised; others are not")
    check(P.isStartPageAddress(P.address(forHTML: warm)) && P.isStartPageAddress(P.address(forHTML: P.html(engine: .kagi, favorites: many, theme: theme, scheme: .dark))), "every variant shares the marker")
    check(Data(base64Encoded: String(address.dropFirst("data:text/html;charset=utf-8;base64,".count))).flatMap { String(data: $0, encoding: .utf8) } == html, "the address decodes to the page")
    check(html.utf8.count < 40_000, "the page stays small (\(html.utf8.count) bytes)")
    check(ChromiumAddressDisplay.isNewPage(address) && ChromiumAddressDisplay.text(url: address, title: "New Tab", host: "") == nil && ChromiumAddressDisplay.paletteSeed(url: address) == "" && ChromiumAddressDisplay.fullText(url: address) == nil,
          "the address bar shows the placeholder, never the data: URL")
    check(!ChromiumAddressDisplay.isNewPage(FlareIncognitoStartPage.url), "the Incognito page is left as it was")

    // Setting: only "Blank tab" builds the page.
    check(P.isStartPageAddress(P.newTabAddress(settings: startPage(), favorites: [], theme: nil, systemScheme: .dark)), "Blank tab builds the page")
    var web = startPage(); web.homepage = "https://example.com/"
    check(P.newTabAddress(settings: web, favorites: [], theme: nil, systemScheme: .light) == "https://example.com/", "with \"A web page\" chosen, a new tab opens that page")
    var unusable = startPage(); unusable.homepage = "javascript:alert(1)"
    check(P.isStartPageAddress(P.newTabAddress(settings: unusable, favorites: [], theme: nil, systemScheme: .light)), "an address that is not a web page falls back to the start page")
    let stored = try? JSONDecoder().decode(AppSettings.self, from: Data(#"{"showStartPageContent":false}"#.utf8))
    check(stored.map { ChromiumNewTabChoice.current($0) == .startPage } == true, "a stored blank-page choice migrates to the start page")

    // Chromium's landing pages are recognised (and redirected by the shell); nothing else is.
    for address in ["chrome://newtab", "chrome://newtab/", "CHROME://NewTab/?x=1", "chrome://new-tab-page/", "chrome://new-tab-page-third-party/", "chrome-untrusted://new-tab-page/foo",
                    "chrome-search://local-ntp/local-ntp.html", "chrome-search://most-visited/title.html", "about:newtab", " chrome://newtab#a "] {
        check(P.isChromiumNewTabAddress(address), "\(address) is Chromium's new tab page")
    }
    for address in ["", "about:blank", "chrome://settings", "chrome://newtab.evil.com/", "chrome://new-tab-pages/", "https://newtab/", "https://example.com/chrome://newtab",
                    "chrome:newtab", "chrome-search://other/", "chrome-untrusted://terminal/", "about:newtabs", FlareIncognitoStartPage.url]  {
        check(!P.isChromiumNewTabAddress(address), "\(address.prefix(40)) is not")
    }
    check(!P.isChromiumNewTabAddress(address), "Flare's own start page is not Chromium's")
    var google = startPage(); google.searchEngine = .google
    let blank = decoded(P.newTabAddress(settings: google, favorites: [], theme: nil, systemScheme: .light)) ?? ""
    check(!blank.contains("<form") && !blank.contains("Good") && blank.contains("background:var(--bg)"), "a blank tab is the theme colour only: no search box, greeting or doodles")
}

private func startPage() -> AppSettings { var s = AppSettings(); s.homepage = nil; return s }

private func decoded(_ address: String) -> String? {
    Data(base64Encoded: String(address.dropFirst("data:text/html;charset=utf-8;base64,".count))).flatMap { String(data: $0, encoding: .utf8) }
}
