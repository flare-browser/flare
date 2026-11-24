import Foundation

// New Tab is the command bar, not a blank tab . Windowless: the sidebar model through its real action callback.

private var newTabRequests: [[String: Any]] = []

@MainActor
func runNewTabCommandBarTests() {
    let model = ChromiumSidebarModel(context: NSObject(), action: { request, _ in
        guard let request, let data = String(cString: request).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if object["operation"] as? String == "paletteQuery" { return }
        newTabRequests.append(object)
    })
    let layout = ChromiumSidebarLayout(model: .fresh())
    let page = ChromiumSidebarSnapshot.Page(id: 1, title: "Docs", displayHost: "example.com", url: "https://example.com/", loading: false, canSave: true, record: UUID(), workspace: layout.workspace.id)
    func open(pages: [ChromiumSidebarSnapshot.Page], isPrivate: Bool = false) {
        model.paletteOpen = false
        model.snapshot = ChromiumSidebarSnapshot(pages: pages, selected: pages.first?.id ?? 0, isPrivate: isPrivate, workspaceLayout: layout)
        newTabRequests = []
    }

    open(pages: [page]); model.windowFrame = 240
    check(!model.newTabRowSelected, "the New Tab row is not selected while the bar is closed")
    model.send(.new)
    check(newTabRequests.isEmpty && model.paletteOpen && model.paletteNewTab && model.paletteQuery.isEmpty, "New Tab opens the bar in new-tab mode and creates nothing")
    check(model.newTabRowSelected, "the New Tab row shows selected while the bar is open")
    model.paletteOpen = false
    check(newTabRequests.isEmpty && !model.newTabRowSelected, "closing the bar (Escape, click outside) changes nothing and clears the row")
    model.create(.newTab)
    check(newTabRequests.isEmpty && model.paletteOpen && model.paletteNewTab, "the Create menu enters through the same bar")

    let navigate = ChromiumPaletteItem(id: "a", kind: "address", label: "Address", title: "example.org", subtitle: "", shortcut: nil, symbol: "globe", intent: "Navigate", step: .init(operation: "navigate", name: "example.org"))
    model.choose(navigate)
    check(newTabRequests.last?["operation"] as? String == "openInNewTab" && newTabRequests.last?["name"] as? String == "example.org" && !model.paletteOpen, "committing an address creates the tab with it")
    model.requestNewTab()
    let switchTab = ChromiumPaletteItem(id: "t", kind: "tab", label: "Tab", title: "Docs", subtitle: "", shortcut: nil, symbol: "square", intent: "Switch to tab", step: .init(operation: "openPage", record: page.record))
    newTabRequests = []
    model.choose(switchTab)
    check(newTabRequests.count == 1 && newTabRequests[0]["operation"] as? String == "openPage", "choosing an open tab switches to it without a new tab")

    model.requestNewTab()
    newTabRequests = []
    model.choose(ChromiumPaletteItem(id: "n", kind: "command", label: "Command", title: "New Tab", subtitle: "", shortcut: nil, symbol: "plus", intent: "Command", step: .init(operation: "new")))
    check(newTabRequests.isEmpty && model.paletteOpen && model.paletteNewTab, "the New Tab command inside the new-tab bar keeps it open")

    model.openPalette("", newTab: false)
    model.choose(ChromiumPaletteItem(id: "n", kind: "command", label: "Command", title: "New Tab", subtitle: "", shortcut: nil, symbol: "plus", intent: "Command", step: .init(operation: "new")))
    check(newTabRequests.isEmpty && model.paletteNewTab, "the New Tab command in the navigate bar switches it to new-tab mode")
    model.openPalette("swift", newTab: false)
    check(!model.paletteNewTab && !model.newTabRowSelected, "Cmd-L style navigation keeps editing the current tab")

    open(pages: [])
    model.send(.new)
    check(newTabRequests.compactMap { $0["operation"] as? String } == ["new"] && !model.paletteOpen, "a window with no pages falls back to the blank start-page tab")
    open(pages: [page], isPrivate: true)
    model.send(.new)
    check(newTabRequests.compactMap { $0["operation"] as? String } == ["new"] && !model.paletteOpen, "a private window keeps Chromium's blank tab")
    open(pages: [page]); model.windowFrame = nil
    model.send(.new)
    check(newTabRequests.compactMap { $0["operation"] as? String } == ["new"], "without a sidebar view the request falls through")
}
