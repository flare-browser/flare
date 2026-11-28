import AppKit

@MainActor
func runChromeCorrectnessTests() {
    let https = URL(string: "https://example.com")!
    check(ConnectionStatus.resolve(url: https, loading: false, failed: false, hasTrust: false, secureContent: true) == .unknown, "missing trust does not imply failed navigation")
    check(ConnectionStatus.resolve(url: https, loading: false, failed: true, hasTrust: true, secureContent: true) == .failed, "actual navigation failure stays distinct")
    check(ConnectionStatus.resolve(url: https, loading: false, failed: false, hasTrust: true, secureContent: false) == .mixedContent, "mixed content needs actual TLS evidence")
    check(PaletteLayout.resultsHeight(count: 2, viewportHeight: 800, top: 90) == 115, "a two-result palette fits two rows")
    check(PaletteLayout.resultsHeight(count: 30, viewportHeight: 480, top: 62) == 298, "long palettes stay inside the viewport")
    check(PaletteLayout.resultsHeight(count: 0, viewportHeight: 800, top: 90) == 64, "empty-state palette has bounded content height")
    let result = PaletteResult(id: "existing", kind: .favorite, title: "Page", subtitle: "", action: .selectTab(UUID()))
    check(result.intentLabel(opensNewTab: true) == "Switch to favorite", "existing destinations say they switch pages")
    var navigate = result
    navigate.action = .openInNewTab(https)
    check(navigate.intentLabel(opensNewTab: true) == "Open in new tab" && navigate.intentLabel(opensNewTab: false) == "Navigate", "address result describes the actual navigation")
}
