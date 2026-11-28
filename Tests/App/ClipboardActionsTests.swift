import AppKit

@MainActor
func runClipboardActionsTests() {
    let board = NSPasteboard(name: NSPasteboard.Name("FlareClipboardTests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    typealias Actions = ChromiumClipboardActions
    let address = "https://user:secret@example.com/path?q=1#part"
    let clean = "https://example.com/path?q=1#part"
    check(Actions.link(address: address, title: "", format: .address) == .success(clean), "copy strips credentials and preserves URL components")
    check(Actions.link(address: address, title: "A [title]\\\nnext", format: .markdown) == .success("[A \\[title\\]\\\\ next](<\(clean)>)"), "Markdown copy uses Core escaping")
    check(Actions.link(address: address, title: " \n ", format: .quote) == .success("> \(clean)\n> \(clean)"), "blank title falls back to sanitized URL")
    for value in ["", "about:blank", "file:///tmp/private", "javascript:alert(1)"] {
        check(Actions.link(address: value, title: "Page", format: .address) == .failure(.noAddress), "non-web or absent address cannot be copied")
    }
    board.setString("sentinel", forType: .string)
    check(Actions.copy(address: "", title: "", format: .address, pasteboard: board) == .failure(.noAddress), "invalid copy fails explicitly")
    check(board.string(forType: .string) == "sentinel", "invalid copy leaves existing clipboard alone")
    check(Actions.copy(address: address, title: "Page", format: .address, pasteboard: board, writer: { _, _ in false }) == .failure(.writeFailed), "failed write is reported")
    check(Actions.copy(address: address, title: "Page", format: .address, pasteboard: board) == .success("Copied URL"), "copy reports actual write success")
    check(board.string(forType: .string) == clean, "copy writes sanitized URL to named clipboard")
    board.clearContents(); board.setString(" example.com/path ", forType: .string)
    let changeCount = board.changeCount
    check(Actions.pasteAndGo(engine: .bing, siteSearches: [], pasteboard: board) == .success(URL(string: "https://example.com/path")!), "paste resolves a host through shared resolver")
    check(board.changeCount == changeCount, "paste preserves clipboard")
    check(Actions.resolve("cats", engine: .bing, siteSearches: []).map(\.host) == .success("www.bing.com"), "paste respects configured search engine")
    let site = SiteSearch(id: UUID(), name: "Example", keyword: "ex", template: "https://example.com/search?q=%s")
    check(Actions.resolve("ex cats", engine: .bing, siteSearches: [site]).map(\.host) == .success("example.com"), "paste respects configured site searches")
    check(Actions.resolve(" \n", engine: .bing, siteSearches: []) == .failure(.noText), "blank paste is explicit failure")
    check(Actions.resolve(String(repeating: "a", count: AddressResolver.maxInputLength + 1), engine: .bing, siteSearches: []) == .failure(.inputTooLong), "paste rejects oversized input before resolution")
    board.clearContents()
    check(Actions.pasteAndGo(engine: .bing, siteSearches: [], pasteboard: board) == .failure(.noText), "non-text clipboard fails explicitly")
}
