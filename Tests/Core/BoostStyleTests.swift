// Site Style panel: CSS generation, selector validation, and the managed block.
import AppKit
import WebKit

private func bsRule(_ result: Result<[String], BoostStyleError>) -> [String]? { if case .success(let list) = result { return list }; return nil }

@MainActor
func runBoostStyleTests(root: URL) {
    boostStyleGenerationTests()
    boostSelectorTests()
    boostSelectorWebKitCrossCheck()
    boostStyleBlockTests()
}

// MARK: - Generation

@MainActor
private func boostStyleGenerationTests() {
    check(BoostStyle().isEmpty && BoostStyle().css.isEmpty, "default style generates nothing")
    check(BoostFont.allCases.count == 20 && Set(BoostFont.allCases.map(\.stack)).count == 20, "twenty distinct font stacks")
    check(BoostFont.allCases.allSatisfy { !$0.stack.contains("{") && !$0.stack.contains(";") && !$0.label.isEmpty }, "font stacks are plain values")

    check(BoostColor.parse("#0a1B2c")?.hex == "#0a1b2c", "color hex round trips, lowercased")
    for bad in ["", "#fff", "123456", "#12345g", "#1234567", "red", "#+12345", " #123456"] { check(BoostColor.parse(bad) == nil, "color rejected: \(bad)") }

    var style = BoostStyle()
    style.background = BoostColor.parse("#112233")
    check(style.css == "html, body { background-color: #112233 !important; }", "background rule")
    style = BoostStyle(); style.text = BoostColor.parse("#ffeedd")
    check(style.css.contains("color: #ffeedd !important") && !style.css.contains("background"), "text color rule only")
    style = BoostStyle(); style.brightness = 120; style.contrast = 90
    check(style.css == "html { filter: brightness(1.2) contrast(0.9) !important; }", "brightness and contrast share one filter")
    style = BoostStyle(); style.brightness = 80
    check(style.css == "html { filter: brightness(0.8) !important; }", "brightness alone")
    style = BoostStyle(); style.textSize = 130
    check(style.css == "html { font-size: 130% !important; }", "text size rule")
    style = BoostStyle(); style.font = .mono; style.textCase = .upper
    check(style.css.contains("font-family: ui-monospace") && style.css.contains("text-transform: uppercase"), "font and case rules")
    style = BoostStyle(); style.textCase = .normal
    check(style.css.isEmpty, "normal case adds nothing")
    style = BoostStyle(); style.hidden = [".ad", "#banner > img"]
    check(style.css == ".ad { display: none !important; }\n#banner > img { display: none !important; }", "one hide rule per selector")

    style = BoostStyle(); style.brightness = 5000; style.contrast = -3; style.textSize = 1
    let clamped = style.normalized()
    check(clamped.brightness == 150 && clamped.contrast == 50 && clamped.textSize == 70, "ranges are clamped, not rejected")
    style = BoostStyle(); style.hidden = ["a{}", ".ok", ".ok", "html", ".fine"]
    check(style.normalized().hidden == [".ok", ".fine"], "invalid and duplicate selectors never reach the stylesheet")
    check(!style.css.contains("a{}") && !style.css.contains("html {"), "generation re-validates selectors")
    style.hidden = (0..<80).map { ".c\($0)" }
    check(style.normalized().hidden.count == BoostStyleLimits.maxHidden, "hidden selectors are capped")
}

// MARK: - Selectors

private let accepted = [
    ".ad", "#cookie-notice", "div", "div.ad.big", "ul > li", "a + b", "a ~ b", "h1   h2", "*.x", "[data-x]", "[data-x=\"y z\"]",
    "[href*='/ads/' i]", "[a|=b]", "[class^=ad_]", "a:hover", "li:first-child", "li:nth-child(2n+1)", "li:nth-of-type(odd)",
    "p:not(.keep)", "div:is(.a, .b) > p", "div:where(.a)", "section:has(> img)", "section:has(.x, + .y)", ".a::before",
    "input::placeholder", "p:lang(en-US)", "#\\31 23", ".a\\:b", "._x", ".-x", ".--var", ".ünï", "div:not(:hover):not(.x)",
]

private let rejected = [
    "", "   ", "a{}", "a { color: red }", "a;b", ".x /* c */", "} a {", "@import 'x'", "a >", "> a", "a,,b", "a,", ",a",
    "a:unknown", "a::weird", ".a:", "a[", "a[b=]", "a[b=c d]", "..x", "#1", ".1x", "a:not(", "a:not()", "a:nth-child(foo)",
    "a:nth-child()", "html", "BODY", "*", ":root", "a\nb", "a\tb\u{7}", "<script>", "a:not(b:not(c:not(d:not(e))))",
    "a[b=\"c]", "a[b='c\"]", "[=x]", "a::before.x", "a::before::after", "a b >", "a:hover(", "a:lang()", "a:lang(en ja)", "a*b",
    "a|b", "a\\", ":is", "a:has", "a::before(1)", "div:has(", String(repeating: "a", count: BoostStyleLimits.maxSelectorLength + 1),
]

@MainActor
private func boostSelectorTests() {
    for selector in accepted {
        if case .success(let value) = BoostSelector.validate(selector) { check(value == selector, "selector kept as typed: \(selector)") }
        else { check(false, "selector accepted: \(selector)") }
    }
    for selector in rejected { check({ if case .failure = BoostSelector.validate(selector) { return true }; return false }(), "selector rejected: \(selector.debugDescription)") }

    check(bsRule(BoostSelector.parse("  .a ,  .b > c , d:hover ")) == [".a", ".b > c", "d:hover"], "a comma list is split and trimmed")
    check(bsRule(BoostSelector.parse("div:is(.a, .b), p")) == ["div:is(.a, .b)", "p"], "commas inside parentheses stay inside")
    check(bsRule(BoostSelector.parse("a, }")) == nil, "one bad entry rejects the whole list")
    check(bsRule(BoostSelector.parse("[x=\",\"], b")) == nil || bsRule(BoostSelector.parse("[x=\",\"], b"))?.count == 2,
          "a quoted comma never splits a value into broken text")
    check({ if case .failure(.invalidSelector(let text)) = BoostSelector.validate("a, b") { return text.contains("one selector") }; return false }(), "validate wants exactly one")
    check({ if case .failure(.invalidSelector(let text)) = BoostSelector.validate("html") { return text.contains("whole page") }; return false }(), "page-wide selectors say why")
    check({ if case .failure(.invalidSelector(let text)) = BoostSelector.validate("a{}") { return text.contains("“{”") }; return false }(), "error names the offending text")

    // Whatever is accepted must be unable to close the rule or open a comment.
    for selector in accepted {
        check(!selector.contains("{") && !selector.contains("}") && !selector.contains(";") && !selector.contains("/*") && !selector.contains("*/"),
              "accepted selector can't break its rule: \(selector)")
    }
}

/// The accepted corpus must also be valid for the engine that will read the stylesheet (test-side JS only).
@MainActor
private func boostSelectorWebKitCrossCheck() {
    let view = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
    var loaded = false
    let delegate = BoostStyleLoadDelegate { loaded = true }
    view.navigationDelegate = delegate
    view.loadHTMLString("<!doctype html><html><body><p>x</p></body></html>", baseURL: URL(string: "http://selectors.test/"))
    check(spin { loaded }, "selector cross-check page loaded")
    let json = String(decoding: (try? JSONEncoder().encode(accepted)) ?? Data("[]".utf8), as: UTF8.self)
    var out: String?
    view.evaluateJavaScript("JSON.stringify(\(json).filter(function (s) { try { document.querySelector(s); return false } catch (e) { return true } }))") { result, _ in
        out = result as? String
    }
    check(spin(timeout: 10) { out != nil } && out == "[]", "WebKit accepts every selector Flare accepts (refused by WebKit: \(out ?? "no answer"))")
    _ = delegate
}

private final class BoostStyleLoadDelegate: NSObject, WKNavigationDelegate {
    let done: () -> Void
    init(_ done: @escaping () -> Void) { self.done = done }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done() }
}

// MARK: - Managed block

@MainActor
private func boostStyleBlockTests() {
    var style = BoostStyle()
    style.background = BoostColor.parse("#101820")
    style.text = BoostColor.parse("#f0f0f0")
    style.brightness = 110
    style.contrast = 95
    style.textSize = 115
    style.font = .georgia
    style.textCase = .capitalize
    style.hidden = [".ad", "[data-x*=\"/y\" i]", "a[href='\\'']"]
    style = style.normalized()
    check(style.hidden.count == 3, "adversarial-looking selectors are valid: \(style.hidden)")

    let userSamples = ["", "a { color: red }", "\n", "  \n\n a{}\n/* note */\n", "p{}\r\nq{}\r\n", "/* flare:style v1 not json */\nx{}", "/* flare:style end */", "\n\n\nx{}"]
    for user in userSamples {
        let css = BoostStyleBlock.compose(BoostComposition(style: style, userCSS: user))
        let parts = BoostStyleBlock.split(css)
        check(parts.style == style && parts.userCSS == user, "compose/split round trip keeps settings and user CSS exactly: \(user.debugDescription)")
        check(css.hasPrefix(BoostStyleBlock.beginPrefix) && css.contains(BoostStyleBlock.endMarker), "block comes first")
        check(css.hasSuffix(user), "the user's CSS is last and untouched: \(user.debugDescription)")
        let header = css.components(separatedBy: "\n").first ?? ""
        check(!header.dropLast(2).contains("*/"), "header JSON can't close its own comment")
    }
    for user in userSamples where user != "/* flare:style end */" && !user.contains("flare:style v1") {
        check(BoostStyleBlock.compose(BoostComposition(style: BoostStyle(), userCSS: user)) == user, "no settings means the CSS is stored unchanged: \(user.debugDescription)")
        check(BoostStyleBlock.split(user) == BoostComposition(style: BoostStyle(), userCSS: user), "plain CSS has no settings")
    }

    // Editing one side never disturbs the other.
    let original = BoostStyleBlock.compose(BoostComposition(style: style, userCSS: "h1 { margin: 0 }"))
    var edited = BoostStyleBlock.split(original)
    edited.style.brightness = 100
    let again = BoostStyleBlock.split(BoostStyleBlock.compose(edited))
    check(again.userCSS == "h1 { margin: 0 }" && again.style.brightness == 100 && again.style.font == .georgia, "changing a control keeps the user CSS")
    edited.userCSS = "h1 { margin: 1px }"
    check(BoostStyleBlock.split(BoostStyleBlock.compose(edited)).style == edited.style, "changing the user CSS keeps the controls")
    edited.style = BoostStyle()
    check(BoostStyleBlock.compose(edited) == "h1 { margin: 1px }", "turning every control off removes the block")

    // Unmanaged lookalikes stay in the user's CSS.
    let damaged = "/* flare:style v1 {nope */\nhtml{}\n/* flare:style end */\nb{}"
    check(BoostStyleBlock.split(damaged) == BoostComposition(style: BoostStyle(), userCSS: damaged), "undecodable block is user CSS")
    let open = "/* flare:style v1 {\"brightness\":120} */\nhtml{}"
    check(BoostStyleBlock.split(open) == BoostComposition(style: BoostStyle(), userCSS: open), "block without an end marker is user CSS")
    let late = "x{}\n" + BoostStyleBlock.compose(BoostComposition(style: style, userCSS: "y{}"))
    let found = BoostStyleBlock.split(late)
    check(found.style == style && found.userCSS.hasPrefix("x{}\n") && found.userCSS.hasSuffix("y{}"), "a block that isn't first is still found and the rest is kept")
    let twice = BoostStyleBlock.compose(BoostComposition(style: style, userCSS: damaged))
    check(BoostStyleBlock.split(twice) == BoostComposition(style: style, userCSS: damaged), "a damaged block beside a real one survives a round trip")

    // Hand-edited headers are normalised at the boundary.
    let hand = "/* flare:style v1 {\"brightness\":900,\"font\":\"comic\",\"background\":\"red\",\"hidden\":[\"a{}\",\".k\"],\"extra\":1} */\n\n/* flare:style end */"
    let parsed = BoostStyleBlock.split(hand)
    check(parsed.style.brightness == 150 && parsed.style.font == nil && parsed.style.background == nil && parsed.style.hidden == [".k"] && parsed.userCSS.isEmpty,
          "unknown font, bad color, invalid selector and out-of-range values are dropped or clamped")
    check(BoostStyleBlock.split(BoostStyleBlock.compose(parsed)) == parsed, "normalisation is stable")
}
