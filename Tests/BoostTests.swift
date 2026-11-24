// Site Styles: origin rules, validation, document, script text and file sharing.
import AppKit
import Network
import WebKit

@MainActor
func runBoostTests(root: URL) {
    boostOriginTests()
    boostValidationTests()
    boostDocumentTests()
    boostScriptTests()
    runBoostTransferTests()
}

// MARK: - Origins

@MainActor
private func boostOriginTests() {
    func origin(_ text: String) -> String? { if case .success(let o) = WebOrigin.parse(text) { return o.description }; return nil }
    check(origin("https://Example.COM/path?q=1#frag") == "https://example.com", "origin drops path/query/fragment and lowercases")
    check(origin("  HTTP://example.com:80  ") == "http://example.com", "default http port is omitted")
    check(origin("https://example.com:443/x") == "https://example.com", "default https port is omitted")
    check(origin("https://example.com:80") == "https://example.com:80", "non-default port is kept")
    check(origin("http://example.com:443") == "http://example.com:443", "https default is not http default")
    check(origin("https://bücher.de") == "https://xn--bcher-kva.de", "IDN hosts become punycode like location.origin")
    check(origin("http://127.0.0.1:3000/") == "http://127.0.0.1:3000", "IPv4 origin")
    check(origin("http://localhost:8080") == "http://localhost:8080", "localhost origin")
    check(origin("https://a.com.") == "https://a.com.", "trailing dot is kept as the page reports it")
    check(origin("https://example.com") != origin("http://example.com"), "scheme is part of the origin")
    check(origin("https://example.com") != origin("https://www.example.com"), "subdomains are different origins")
    check(origin("https://example.com:81") != origin("https://example.com:82"), "ports are different origins")

    for bad in ["", "   ", "example.com", "ftp://example.com", "file:///tmp/x", "javascript:alert(1)", "https://", "https://user:pw@example.com",
                "http://[::1]:80/", "https://exa mple.com", "https://ex%61mple.com", "http://127.1", "http://0x7f.0.0.1", "http://300.1.1.1",
                "http://01.2.3.4", "https://a..com", "https://.a.com", "https://example.com:0", "https://example.com:70000", "about:blank", "data:text/html,x"] {
        check(origin(bad) == nil, "origin rejected: \(bad)")
    }
    check(WebOrigin(url: URL(string: "https://Example.com:443/a"))?.description == "https://example.com", "origin from a page URL")
    check(WebOrigin(url: URL(string: "about:blank")) == nil && WebOrigin(url: nil) == nil, "non-web pages have no origin")
}

// MARK: - Validation

@MainActor
private func boostValidationTests() {
    func make(name: String = "Dark", origin: String = "https://example.com", css: String = "a{}", enabled: Bool = true) -> Result<Boost, BoostError> {
        BoostDocument.makeBoost(BoostDraft(name: name, origin: origin, css: css, enabled: enabled), id: UUID())
    }
    if case .success(let boost) = make(name: "  Dark mode  ", origin: "HTTPS://Example.com/x") {
        check(boost.name == "Dark mode" && boost.origin == "https://example.com", "name is trimmed and origin normalised")
    } else { check(false, "valid site style accepted") }
    check(make(name: "") == .failure(.invalidName("Give the Site Style a name.")), "blank name rejected")
    check({ if case .failure(.invalidName) = make(name: " \n\t ") { return true }; return false }(), "whitespace name rejected")
    check({ if case .failure(.invalidName) = make(name: "a\nb") { return true }; return false }(), "name with a line break rejected")
    check({ if case .failure(.invalidName) = make(name: String(repeating: "x", count: BoostLimits.maxNameLength + 1)) { return true }; return false }(), "overlong name rejected, not cut")
    check({ if case .success = make(name: String(repeating: "x", count: BoostLimits.maxNameLength)) { return true }; return false }(), "name at the limit accepted")
    check({ if case .failure(.invalidOrigin) = make(origin: "nope") { return true }; return false }(), "invalid origin rejected")

    let exact = String(repeating: "a", count: BoostLimits.maxCSSBytes)
    if case .success(let boost) = make(css: exact) { check(boost.css == exact, "CSS at the limit is kept whole") } else { check(false, "CSS at the limit accepted") }
    check(make(css: exact + "a") == .failure(.cssTooLarge(bytes: BoostLimits.maxCSSBytes + 1, limit: BoostLimits.maxCSSBytes)), "CSS over the limit is rejected, never truncated")
    let multibyte = String(repeating: "é", count: BoostLimits.maxCSSBytes / 2 + 1)
    check({ if case .failure(.cssTooLarge) = make(css: multibyte) { return true }; return false }(), "the CSS limit counts UTF-8 bytes")
    check({ if case .failure(.invalidCSS) = make(css: "a{}\u{0}") { return true }; return false }(), "NUL in CSS rejected")
    let messy = "  /* x */\r\n#t::after { content: \"“\" }\u{2028}\n"
    if case .success(let boost) = make(css: messy) { check(boost.css == messy, "CSS text is stored exactly as written") } else { check(false, "odd CSS accepted") }
    check(BoostErrorSamples.allDescribed, "every error has user-facing text")
}

private enum BoostErrorSamples {
    static var allDescribed: Bool {
        let all: [BoostError] = [.invalidName("a"), .invalidOrigin("b"), .invalidCSS("c"), .cssTooLarge(bytes: 2048, limit: 1024), .tooManyBoosts(limit: 2), .storageFull(limit: 4096), .notFound, .saveFailed("d")]
        return all.allSatisfy { !$0.description.isEmpty }
    }
}

// MARK: - Document

@MainActor
private func boostDocumentTests() {
    var doc = BoostDocument()
    let a = BoostDraft(name: "A", origin: "https://a.example", css: "a{}")
    guard case .success((let d1, let boostA)) = doc.adding(a) else { check(false, "add"); return }
    check(doc.boosts.isEmpty && d1.boosts == [boostA], "adding returns a new document and leaves the old one")
    doc = d1
    check(doc.boosts(for: WebOrigin(url: URL(string: "https://a.example/x?y"))) == [boostA], "lookup is by exact origin")
    check(doc.boosts(for: WebOrigin(url: URL(string: "https://a.example:8443/"))).isEmpty, "other port does not match")
    check(doc.boosts(for: WebOrigin(url: URL(string: "http://a.example/"))).isEmpty, "other scheme does not match")

    guard case .success((let d2, let edited)) = doc.replacing(boostA.id, with: BoostDraft(name: "A2", origin: "https://b.example", css: "b{}", enabled: false)) else { check(false, "replace"); return }
    check(edited.id == boostA.id && edited.name == "A2" && !edited.enabled && d2.boosts.count == 1, "replace keeps identity")
    check({ if case .failure(.notFound) = doc.replacing(UUID(), with: a) { return true }; return false }(), "replacing a missing site style fails")
    guard case .success((let d3, let toggled)) = d2.setting(enabled: true, for: boostA.id) else { check(false, "toggle"); return }
    check(toggled.enabled && d3.boosts[0].enabled && !d2.boosts[0].enabled, "toggle changes only the enabled flag")
    guard case .success((let d4, _)) = d3.removing(boostA.id) else { check(false, "remove"); return }
    check(d4.boosts.isEmpty, "remove")

    // Capacity is refused, never trimmed.
    var full = BoostDocument()
    for i in 0..<BoostLimits.maxBoosts {
        if case .success((let next, _)) = full.adding(BoostDraft(name: "B\(i)", origin: "https://a.example", css: "")) { full = next }
    }
    check(full.boosts.count == BoostLimits.maxBoosts, "reaches the count limit")
    check({ if case .failure(.tooManyBoosts) = full.adding(a) { return true }; return false }(), "count limit refuses the next site style")
    var big = BoostDocument()
    let chunk = String(repeating: "x", count: BoostLimits.maxCSSBytes)
    var accepted = 0
    while case .success((let next, _)) = big.adding(BoostDraft(name: "c", origin: "https://a.example", css: chunk)) { big = next; accepted += 1 }
    check(accepted == BoostLimits.maxTotalCSSBytes / BoostLimits.maxCSSBytes, "total CSS limit stops the next site style")
    if let id = big.boosts.first?.id {
        check({ if case .failure = big.replacing(id, with: BoostDraft(name: "c", origin: "https://a.example", css: chunk + "y")) { return true }; return false }(), "replace respects the limits")
    }

    // Loaded data is re-validated.
    let good = Boost(id: UUID(), name: "ok", origin: "https://a.example:443", css: "a{}", enabled: true)
    var badOrigin = good; badOrigin.id = UUID(); badOrigin.origin = "ftp://x"
    var badName = good; badName.id = UUID(); badName.name = " "
    var dup = good; dup.name = "dup"
    let sanitized = BoostDocument(boosts: [good, badOrigin, badName, dup]).sanitized()
    check(sanitized.boosts.count == 1 && sanitized.boosts[0].origin == "https://a.example", "sanitize drops invalid and duplicate site styles and normalises the origin")
}

// MARK: - Script text

@MainActor
private func boostScriptTests() {
    let hostile = "</style><script>window.pwned=1</script>\" ' \\ ` ${x} */ \u{2028}\u{2029} #t::after{content:\"\\\"\"}"
    let source = BoostScript.source(table: ["https://a.example": [BoostScript.Entry(id: "id\"1", css: hostile)]])
    check(source.hasPrefix(BoostScript.marker), "script starts with the ownership marker")
    check(!source.contains("\u{2028}") && !source.contains("\u{2029}"), "line separators are escaped in the JSON literal")
    check(!source.contains("</style><script>window.pwned") || source.contains("\\/script") || source.contains("<\\/"), "CSS reaches the script only inside a JSON string")
    check(BoostScript.source(table: [:]).contains("var table = {};"), "empty table only removes")
}

// MARK: - Sharing Site Styles as files

@MainActor
func runBoostTransferTests() {
    let boost = Boost(id: UUID(), name: "Reader/Mode", origin: "https://a.example", css: "p { color: red }", enabled: false,
                      js: "document.body.dataset.x = 1", runsScript: true)
    guard let data = try? BoostTransfer.export(boost) else { return check(false, "a Site Style exports") }
    let text = String(decoding: data, as: UTF8.self)
    check(text.contains("\"format\" : \"flare-boost\"") && !text.contains(boost.id.uuidString) && !text.contains("runsScript"), "the file holds the Site Style's content, not its identity or switches")
    check(BoostTransfer.suggestedFileName(for: boost) == "Reader-Mode.flareboost", "the file name drops path separators")
    guard case .success(let received) = BoostTransfer.read(data) else { return check(false, "a shared Site Style reads back") }
    check(received.draft.name == "Reader/Mode" && received.draft.css == boost.css && received.draft.js == boost.js && received.hasScript, "content round-trips")
    check(!received.draft.runsScript && received.draft.enabled, "received JavaScript arrives switched off")
    var bad = BoostTransfer.File(format: "flare-boost", version: 1, name: "x", origin: "not a site", css: "", js: nil)
    check(BoostTransfer.read(try! JSONEncoder().encode(bad)).isFailureResult, "an invalid site is refused like typed input")
    bad.origin = "https://a.example"; bad.version = 9
    check(BoostTransfer.read(try! JSONEncoder().encode(bad)).isFailureResult, "an unknown version is refused")
    check(BoostTransfer.read(Data("{}".utf8)).isFailureResult && BoostTransfer.read(Data(count: BoostTransfer.maxFileBytes + 1)).isFailureResult, "other files are refused")
}

private extension Result {
    var isFailureResult: Bool { if case .failure = self { return true } else { return false } }
}
