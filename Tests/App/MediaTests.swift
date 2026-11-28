import Foundation
import JavaScriptCore

// Which page the sidebar's media row offers, through the layout bridge the native shell calls, and the page script's
// reports. No Chromium and no playback; nothing is persisted.

func runChromiumMediaTests(root: URL) {
    let owner = Bridge(root.appendingPathComponent("media", isDirectory: true))
    let window = UUID()
    func report(_ browser: Int, playing: Bool, hasMedia: Bool = true, hasVideo: Bool = false) -> [String: Any] {
        let body: [String: Any] = ["flareMedia": true, "playing": playing, "hasMedia": hasMedia, "hasVideo": hasVideo, "muted": false]
        let text = String(decoding: try! JSONSerialization.data(withJSONObject: body), as: UTF8.self)
        return owner.request("mediaReport", window, ["browser": browser, "name": text])
    }
    func player(_ browsers: [Int], visible: [Int]) -> [String: Any]? { owner.request("mediaPlayer", window, ["browsers": browsers, "visibleBrowsers": visible])["media"] as? [String: Any] }

    check(player([1, 2, 3], visible: [1]) == nil, "with nothing reported there is no row")
    check(ok(report(2, playing: true, hasVideo: true)) && player([1, 2, 3], visible: [1])?["browser"] as? Int == 2 && player([1, 2, 3], visible: [1])?["hasVideo"] as? Bool == true, "a playing page that is not on screen gets the row")
    check(player([1, 2, 3], visible: [2]) == nil, "the page on screen never gets the row")
    check(player([1, 3], visible: [1]) == nil, "a page outside the window's pages never gets the row")
    Thread.sleep(forTimeInterval: 0.01)
    check(ok(report(3, playing: true)) && player([1, 2, 3], visible: [1])?["browser"] as? Int == 3, "the most recently playing page gets the row")
    check(ok(report(3, playing: false)), "a paused page reports")
    check(player([1, 2, 3], visible: [1])?["browser"] as? Int == 2 && player([1, 2, 3], visible: [1])?["playing"] as? Bool == true, "a paused page gives way to one still playing")
    check(ok(report(2, playing: false)) && player([1, 2, 3], visible: [1]) == nil, "paused media leaves the row by itself")
    Thread.sleep(forTimeInterval: 0.01)
    _ = report(3, playing: true)
    check(ok(owner.request("mediaAction", window, ["browser": 3, "name": "toggle"])) && ok(report(3, playing: false)) && player([1, 2, 3], visible: [1])?["browser"] as? Int == 3 && player([1, 2, 3], visible: [1])?["playing"] as? Bool == false,
          "pausing from the row keeps it in place, paused")
    _ = report(3, playing: true)
    check(ok(owner.request("mediaAction", window, ["browser": 3, "name": "toggle"])) && ok(report(3, playing: false)), "pausing again")
    check(ok(owner.request("mediaAction", window, ["browser": 3, "name": "close"])) && player([1, 2, 3], visible: [1]) == nil, "closing the row lets it go")
    _ = report(3, playing: true)
    check(player([1, 2, 3], visible: [1])?["browser"] as? Int == 3, "playing again brings it back")
    check(ok(owner.request("mediaForget", window, ["browser": 3])) && player([1, 2, 3], visible: [1]) == nil, "a navigated or closed page is forgotten")
    check(ok(report(4, playing: true, hasMedia: false)) && player([4, 1], visible: [1])?["browser"] as? Int == 4, "a playing report implies media")

    // Malformed reports and requests are refused, and leave the row alone.
    let before = player([1, 4], visible: [1])
    func raw(_ name: String, browser: Int? = 9) -> [String: Any] { var fields: [String: Any] = ["name": name]; if let browser { fields["browser"] = browser }; return owner.request("mediaReport", window, fields) }
    check(code(raw("{\"playing\":\"yes\"}")) == "request" && code(raw("3")) == "request" && code(raw("not json")) == "request" && code(raw("{\"playing\":true}")) == "request", "reports that are not the expected booleans are refused")
    check(code(raw("{}", browser: nil)) == "request" && code(raw(String(repeating: " ", count: 2000) + "{}")) == "request", "a report without a page, or an oversized one, is refused")
    check(code(owner.request("mediaAction", window, ["browser": 4, "name": "eject"])) == "request" && code(owner.request("mediaAction", window, ["name": "toggle"])) == "request", "an unknown media action or a missing page is refused")
    check(NSDictionary(dictionary: player([1, 4], visible: [1]) ?? [:]).isEqual(to: before ?? [:]), "refused requests change nothing")
    var many = 0
    for browser in 100..<700 where ok(report(browser, playing: false)) { many += 1 }
    check(many <= ChromiumMediaTracker.maxPages, "the number of tracked pages is bounded")

    // The page script, run against a stand-in page: it reports through the router's function and only ever sends booleans.
    let context = JSContext()!
    context.evaluateScript("""
    var sent = [];
    var window = { flareQuery: function (o) { sent.push(JSON.parse(o.request)); } };
    var document = { querySelectorAll: function () { return []; }, addEventListener: function () {} };
    function HTMLMediaElement() {}
    """)
    context.evaluateScript(ChromiumMediaScript.source)
    check(context.exception == nil, "the media script is valid JavaScript")
    let sent = context.evaluateScript("JSON.stringify(sent)")?.toString() ?? ""
    let first = (try? JSONSerialization.jsonObject(with: Data(sent.utf8))) as? [[String: Any]]
    check(first?.count == 1 && first?[0]["flareMedia"] as? Bool == true && MediaActivity(report: first![0]) == MediaActivity.none, "the script reports its starting state in the form the layout owner accepts")
    check(context.evaluateScript("window.__flareMedia.toggle()")?.toBool() == true && context.evaluateScript("window.__flareMedia.pause()")?.toBool() == true && !ChromiumMediaScript.source.contains("webkit"), "the script offers play, pause and Picture in Picture and no WebKit calls")
}
