import Foundation
import JavaScriptCore

// Windowless. JavaScript Site Styles: the wrapper text is run in JavaScriptCore with a stand-in `location`,
// so the origin guard and the escaping are exercised as code, not only as text. Nothing here opens Chromium, the
// network or the clipboard, and everything persisted lives under `root`.

private func boost(js: String, origin: String = "https://example.com", name: String = "Quiet", enabled: Bool = true, runs: Bool = true) -> Boost {
    Boost(id: UUID(), name: name, origin: origin, css: "", enabled: enabled, js: js, runsScript: runs)
}

/// What a page script would see: `location`, a recording `console.error`, and the user's side effects on `globalThis`.
private struct Page {
    let context = JSContext()!
    var errors: [String] = []
    init(origin: String, protocol scheme: String) {
        context.exceptionHandler = { _, value in fatalError("the wrapper itself threw: \(value?.toString() ?? "?")") }
        context.evaluateScript("var location = { origin: \(BoostDocumentStart.literal(origin)), protocol: \(BoostDocumentStart.literal(scheme)) }; var __errors = []; var console = { error: function () { __errors.push(Array.prototype.slice.call(arguments).map(String).join(' ')); } };")
    }
    func run(_ boost: Boost) { context.evaluateScript(BoostDocumentStart.source(for: boost)) }
    func value(_ name: String) -> JSValue { context.evaluateScript("globalThis[\(BoostDocumentStart.literal(name))]") }
    var errorCount: Int { Int(context.evaluateScript("__errors.length").toInt32()) }
}

func runBoostScriptTests(root: URL) {
    // The site guard.
    let marker = "ran"
    let site = boost(js: "globalThis.\(marker) = location.origin;")
    let home = Page(origin: "https://example.com", protocol: "https:")
    home.run(site)
    check(home.value(marker).toString() == "https://example.com", "a Site Style's script runs on its own site")
    for (origin, scheme, why) in [("https://other.example", "https:", "another site"), ("http://example.com", "http:", "the same host over HTTP"),
                                  ("https://example.com:8443", "https:", "another port"), ("https://sub.example.com", "https:", "a subdomain"),
                                  ("null", "about:", "a blank frame"), ("null", "data:", "a data frame"), ("file://", "file:", "a file page")] {
        let page = Page(origin: origin, protocol: scheme)
        page.run(site)
        check(page.value(marker).isUndefined && page.errorCount == 0, "a Site Style's script does not run on \(why), and stays silent there")
    }
    check(Page(origin: "https://example.com", protocol: "ftp:").also { $0.run(site) }.value(marker).isUndefined, "a matching origin string on a non-web scheme does not run it")

    // Escaping: the user's source is data to the wrapper, whatever it contains.
    let awkward = "tick`s ${not} </script><!-- \\\\ \\n \"quoted\" 'single' \u{2028}\u{2029} \u{1F600} \u{00E9}\u{4E2D}"
    let stored = BoostDocumentStart.literal(awkward)
    let echo = Page(origin: "https://example.com", protocol: "https:")
    echo.run(boost(js: "globalThis.text = \(BoostDocumentStart.literal(awkward));"))
    check(echo.value("text").toString() == awkward, "backticks, template markers, quotes, backslashes, line separators and unicode in the user's source reach the page intact")
    let text = BoostDocumentStart.source(for: boost(js: "var a = `</script><!--`; // end"))
    check(!text.contains("</script>") && !text.contains("<!--") && !text.contains("\u{2028}") && !text.contains("\u{2029}"), "the wrapper text never contains a script-closing or comment-opening sequence or a raw line separator")
    check(stored.hasPrefix("\"") && stored.hasSuffix("\"") && !stored.contains("</"), "a literal is one JSON string with no closing tag")
    let tail = Page(origin: "https://example.com", protocol: "https:")
    tail.run(boost(js: "globalThis.tail = 1; // no final newline"))
    check(tail.value("tail").toInt32() == 1 && tail.errorCount == 0, "a last-line comment without a newline does not swallow the wrapper")
    let breakout = Page(origin: "https://other.example", protocol: "https:")
    breakout.run(boost(js: "}}); globalThis.escaped = true; (function(){ try {{"))
    check(breakout.value("escaped").isUndefined, "unbalanced braces in the user's source cannot move code in front of the site guard")
    let onSite = Page(origin: "https://example.com", protocol: "https:")
    onSite.run(boost(js: "}}); globalThis.escaped = true; (function(){ try {{"))
    check(onSite.value("escaped").isUndefined && onSite.errorCount == 1, "unbalanced braces on its own site are a reported error, not code that runs")
    let broken = Page(origin: "https://example.com", protocol: "https:")
    broken.run(boost(js: "globalThis.before = 1; throw new Error('boom'); globalThis.after = 1;", name: "Loud </script> `name`"))
    check(broken.value("before").toInt32() == 1 && broken.value("after").isUndefined && broken.errorCount == 1 && broken.context.evaluateScript("__errors[0]").toString().contains("Loud </script> `name`"), "a throwing script is reported once with the Site Style's name and does not escape the wrapper")
    let strict = Page(origin: "https://example.com", protocol: "https:")
    strict.run(boost(js: "var leaked = 1; globalThis.sloppy = (function () { return this === globalThis; })();"))
    check(strict.value("leaked").toInt32() == 1 && strict.value("sloppy").toBool(), "the user's code runs as an ordinary global script, not strict mode and not inside the wrapper's scope")

    // Which Site Styles run.
    func entries(_ boosts: [Boost], on: Bool = true) -> [BoostDocumentStart.Script] {
        BoostDocumentStart.scripts(in: BoostDocument(boosts: boosts), boostsEnabled: on)
    }
    let live = boost(js: "1")
    check(entries([live]).map(\.id) == [live.id.uuidString] && entries([live])[0].source == BoostDocumentStart.source(for: live), "an enabled Site Style with JavaScript switched on yields its script under its own id")
    check(entries([live], on: false).isEmpty, "with Site Styles off globally no script is returned")
    check(entries([boost(js: "1", enabled: false)]).isEmpty, "a switched-off Site Style returns no script")
    check(entries([boost(js: "1", runs: false)]).isEmpty, "a Site Style whose JavaScript was not switched on returns no script")
    check(entries([boost(js: " \n\t")]).isEmpty && entries([boost(js: "")]).isEmpty, "a Site Style with no code returns no script")
    check(entries((0..<(BoostDocumentStart.maxScripts + 5)).map { _ in boost(js: "1") }).count == BoostDocumentStart.maxScripts, "the number of registered scripts is bounded")

    // The layout operations, over a real store.
    let dir = root.appendingPathComponent("boost-scripts"), window = UUID()
    let file = root.appendingPathComponent("script.flareboost")
    let imported = "{\"format\":\"flare-boost\",\"version\":1,\"name\":\"Scripted\",\"origin\":\"https://example.com\",\"css\":\"\",\"js\":\"globalThis.x = 1\"}"
    try! Data(imported.utf8).write(to: file)
    var owner: Bridge? = Bridge(dir)
    func scripts() -> [[String: Any]] { (owner!.request("boostScripts", window)["scripts"] as? [[String: Any]]) ?? [["missing": true]] }
    check(scripts().isEmpty, "with no Site Styles the operation answers an empty list, which removes every registration")
    let received = owner!.request("importBoost", window, ["path": file.path])
    check(ok(received) && scripts().isEmpty, "a Site Style imported with JavaScript does not run it until its own switch is turned on")
    let scriptedID = id(received)
    check(ok(owner!.request("setBoostScript", window, ["id": scriptedID.uuidString, "select": true])) && scripts().count == 1 && scripts()[0]["id"] as? String == scriptedID.uuidString, "turning its JavaScript on returns the script")
    check((owner!.request("listBoosts", window)["boosts"] as! [[String: Any]]).first?["runsScript"] as? Bool == true, "the Site Style list reports the switch")
    check(ok(owner!.request("saveBoost", window, ["id": scriptedID.uuidString, "name": "Scripted", "url": "https://example.com", "css": "a{}"])) && scripts().count == 1, "editing the CSS keeps the JavaScript and its switch")
    check(code(owner!.request("setBoostScript", window, ["id": UUID().uuidString, "select": true])) == "boost", "switching a missing Site Style fails explicitly")
    owner = nil; owner = Bridge(dir)
    check(scripts().count == 1, "the JavaScript switch survives a restart")
    _ = owner!.request("setBoostEnabled", window, ["id": scriptedID.uuidString, "select": false])
    check(scripts().isEmpty, "switching the Site Style off returns an empty list")
    _ = owner!.request("setBoostEnabled", window, ["id": scriptedID.uuidString, "select": true])
    check(scripts().count == 1, "switching it on again returns the script")
    check(ok(owner!.request("setPowerup", window, ["name": "boostsEnabled", "select": false])) && scripts().isEmpty, "the global Site Style switch off returns an empty list")
    _ = owner!.request("setPowerup", window, ["name": "boostsEnabled", "select": true])
    check(scripts().count == 1, "the global switch on returns it again without touching the Site Style")
    _ = owner!.request("setBoostScript", window, ["id": scriptedID.uuidString, "select": false])
    check(scripts().isEmpty, "turning only the JavaScript off returns an empty list")
    _ = owner!.request("setBoostScript", window, ["id": scriptedID.uuidString, "select": true])
    _ = owner!.request("deleteBoost", window, ["id": scriptedID.uuidString])
    check(scripts().isEmpty, "deleting the Site Style returns an empty list")
    owner = nil
}

private extension Page {
    func also(_ body: (Page) -> Void) -> Page { body(self); return self }
}
