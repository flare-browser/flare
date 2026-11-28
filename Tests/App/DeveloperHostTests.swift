import AppKit
import Foundation

// The Developer Mode bar's host classifier, visibility rule, geometry and action requests. Windowless.

@MainActor
func runDeveloperHostTests() {
    let local = ["http://localhost:3000/", "https://LOCALHOST/x", "http://127.0.0.1:8080", "http://127.5.6.7/", "http://[::1]:5173/", "http://app.localhost/",
                 "http://a.b.localhost:3000/", "http://printer.local/", "https://my-mac.local:8443/a?b#c", "http://localhost./"]
    for address in local { check(DeveloperHost.isLocal(address: address), "local: \(address)") }
    let remote = ["https://example.com/", "http://localhost.evil.com/", "http://evil-localhost/", "http://128.0.0.1/", "http://10.0.0.5/", "http://192.168.1.2/",
                  "http://[::2]/", "http://[2001:db8::1]/", "http://local/", "http://notlocal/", "http://foo.local.example.com/", "http://127.0.0.1.example.com/",
                  "ftp://localhost/", "file:///tmp/a", "about:blank", "flare://start", "not a url", "", "http://127.0.0.256/"]
    for address in remote { check(!DeveloperHost.isLocal(address: address), "not local: \(address)") }
    check(!DeveloperHost.isLocal(address: nil), "no address is not local")
    check(DeveloperHost.host(of: "http://[::1]:5173/") == "::1", "IPv6 host loses its brackets")
    check(DeveloperHost.isLocal(host: "[::1]") && DeveloperHost.isLocal(host: "0:0:0:0:0:0:0:1"), "bracketed and expanded ::1")
    check(!DeveloperHost.isLocal(host: ".local") && !DeveloperHost.isLocal(host: "local") && !DeveloperHost.isLocal(host: ".localhost"), "bare suffixes are not hosts")

    typealias Rule = DeveloperModeBarRule
    check(Rule.host(url: "http://localhost:3000/a", enabled: true, dismissed: []) == "localhost", "shown for localhost")
    check(Rule.host(url: "http://localhost:3000/a", enabled: false, dismissed: []) == nil, "the setting turns it off")
    check(Rule.host(url: "http://localhost:3000/a", enabled: true, dismissed: ["localhost"]) == nil, "a dismissed host hides it")
    check(Rule.host(url: "http://127.0.0.1/", enabled: true, dismissed: ["localhost"]) == "127.0.0.1", "dismissal is per host")
    check(Rule.host(url: "https://example.com", enabled: true, dismissed: []) == nil, "not shown for remote hosts")
    check(AppSettings().developerModeBar, "the setting defaults on")

    let size = CGSize(width: 1200, height: 800)
    if let frame = Rule.frame(size: size, sidebar: 240, toolbarVisible: true, immersive: false) {
        check(frame.minY == 5 + ChromiumWindowMetrics.barHeight && frame.minX == 240 && frame.height == Rule.height, "sits under the page bar on the card")
        check(frame.maxX == size.width - 5, "spans the card width")
    } else { check(false, "frame with the toolbar") }
    check(Rule.frame(size: size, sidebar: 240, toolbarVisible: false, immersive: false)?.minY == 5, "with the toolbar hidden it starts at the card top")
    check(Rule.frame(size: size, sidebar: 0, toolbarVisible: true, immersive: true)?.minY == 0, "immersive: the page is edge to edge")
    check(Rule.frame(size: size, sidebar: .nan, toolbarVisible: true, immersive: false) == nil, "non-finite sidebar gives none")
    check(Rule.frame(size: CGSize(width: 100, height: 20), sidebar: 240, toolbarVisible: true, immersive: false) == nil, "a window too small gives none")

    let requests = DeveloperBarAction.allCases.map(\.request)
    check(requests.count == 5, "five actions")
    check(DeveloperBarAction.hardReload.request == .init(operation: "command", command: "IDC_RELOAD_BYPASSING_CACHE"), "hard reload bypasses the cache")
    check(DeveloperBarAction.clearCacheReload.request == .init(operation: "clearSiteData", name: "cache"), "clear cache uses the site-data step")
    check(DeveloperBarAction.copyURL.request == .init(operation: "copyPageLink", name: "address"), "copy URL copies the address")
    check(DeveloperBarAction.inspect.request.command == "IDC_DEV_TOOLS_INSPECT" && DeveloperBarAction.console.request.command == "IDC_DEV_TOOLS_CONSOLE", "inspect and console commands")
    if let data = try? JSONEncoder().encode(DeveloperBarAction.copyURL.request), let text = String(data: data, encoding: .utf8) {
        check(!text.contains("command"), "unset fields are not encoded")
    } else { check(false, "request encodes") }
}
