import Foundation

// Sidebar header: Space control and search field (pure rules and the model entry points). Windowless.

private var headerRequests: [[String: Any]] = []

@MainActor
func runSidebarHeaderTests() {
    check(ChromiumSidebarHeaderRule.target >= 28 && ChromiumSidebarHeaderRule.searchHeight >= 28, "header targets are at least 28 pt")
    check(ChromiumSidebarHeaderRule.nameSize >= 13 && ChromiumSidebarHeaderRule.iconSize >= 14, "the Space name draws at 13 pt or more beside its mark")
    check(ChromiumSidebarHeaderRule.searchHelp.contains("Filter") && ChromiumSidebarHeaderRule.noMatches == "No matches", "the search field is a sidebar filter with a No matches empty state")
    check(ChromiumSidebarHeaderRule.controlLabel(name: "Work", profile: nil) == "Work" && ChromiumSidebarHeaderRule.controlLabel(name: "Work", profile: "Dev") == "Work, profile Dev"
          && ChromiumSidebarHeaderRule.controlLabel(name: "", profile: nil) == "Space", "the Space control is labelled with its name and profile")

    var layout = ChromiumSidebarLayout(model: .fresh())
    let entries = ChromiumSidebarHeaderRule.switchEntries(layout.spaces, current: layout.workspace.id)
    check(entries.count == layout.spaces.count && entries.filter(\.current).map(\.id) == [layout.workspace.id], "exactly the shown Space is marked in the switch list")
    layout.spaces[0].name = ""
    check(ChromiumSidebarHeaderRule.switchEntries(layout.spaces, current: layout.workspace.id)[0].title == "Untitled Space", "a nameless Space still has a menu title")

    let model = ChromiumSidebarModel(context: NSObject(), action: { request, _ in
        guard let request, let data = String(cString: request).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if object["operation"] as? String == "paletteQuery" { return }
        headerRequests.append(object)
    })
    let page = ChromiumSidebarSnapshot.Page(id: 1, title: "Docs", displayHost: "example.com", url: "https://example.com/", loading: false, canSave: true, record: UUID(), workspace: layout.workspace.id)
    model.snapshot = ChromiumSidebarSnapshot(pages: [page], selected: 1, isPrivate: false, workspaceLayout: layout)
    model.windowFrame = 240
    // The search field filters the sidebar; it never opens the command bar.
    var sidebarLayout = layout
    func saved(_ title: String, _ url: String) -> SavedPage { SavedPage(id: UUID(), url: url, title: title) }
    let fav = saved("Linear", "https://linear.app/team"), pinA = saved("GitHub", "https://github.com/rea"), pinB = saved("Docs Home", "https://docs.example.com/")
    let folder = PinFolder(id: UUID(), name: "Work", collapsed: true, children: [.page(pinB)])
    let tab = TabRecord(id: UUID(), url: "https://news.ycombinator.com/", title: "Hacker News")
    let other = TabRecord(id: UUID(), url: "https://example.org/", title: "Example")
    sidebarLayout.workspace.favorites = [fav]
    sidebarLayout.workspace.pinTree = [.page(pinA), .folder(folder)]
    sidebarLayout.workspace.tabs = [tab, other]
    let ws = sidebarLayout.workspace
    typealias Filter = ChromiumSidebarFilter
    check(Filter.plan(workspace: ws, filter: "  ") == nil && !Filter.isActive(""), "a blank filter shows every row")
    let github = Filter.plan(workspace: ws, filter: "GITHUB")!
    check(github.pinned.map(\.id) == [pinA.id] && github.favorites.isEmpty && github.tabs.isEmpty && github.first == pinA.id, "the filter matches titles and hosts, ignoring case")
    check(Filter.plan(workspace: ws, filter: "ycombinator")!.tabs == [tab.id], "a tab matches by its host")
    check(Filter.plan(workspace: ws, filter: "docs")!.pinned.map(\.id) == [folder.id, pinB.id], "a folder is shown, expanded, when a page inside matches")
    check(Filter.plan(workspace: ws, filter: "work")!.pinned.map(\.id) == [folder.id, pinB.id], "a matching folder shows its pages")
    let none = Filter.plan(workspace: ws, filter: "zzz")!
    check(none.isEmpty && none.first == nil && none.count == 0, "no match is an empty plan (the sidebar says No matches)")
    check(Filter.plan(workspace: ws, filter: "linear e")!.favorites == [fav.id] && Filter.plan(workspace: ws, filter: "e")!.first == fav.id, "every word must match; favorites come first for Return")
    check(Filter.plan(workspace: ws, filter: "hacker", liveTitle: { $0 == other.id ? "Hacker Live" : nil })!.tabs == [tab.id, other.id], "an open tab matches its live title")
    check(SidebarFilterText.ranges(in: "Hacker News", filter: "hack ws").count == 2 && SidebarFilterText.ranges(in: "Café", filter: "cafe").count == 1, "matches are highlighted, ignoring case and accents")
    model.snapshot = ChromiumSidebarSnapshot(pages: [page], selected: 1, isPrivate: false, workspaceLayout: sidebarLayout)
    model.windowFrame = 240
    model.setSidebarFilter("hub")
    check(model.sidebarFilterPlan?.first == pinA.id && !model.paletteOpen, "typing filters and does not open the command bar")
    check(model.submitSidebarFilter() && headerRequests.last?["operation"] as? String == "selectPage" && model.sidebarFilter.isEmpty && !model.paletteOpen,
          "Return selects the first match, clears the search and does not open the command bar")
    model.setSidebarFilter("zzz")
    check(!model.submitSidebarFilter() && model.sidebarFilter == "zzz", "Return with no match changes nothing")
    model.clearSidebarFilter()
    check(model.sidebarFilter.isEmpty && model.sidebarFilterPlan == nil, "Escape clears the filter")
    headerRequests = []
    model.send(.new)
    check(model.paletteOpen && model.paletteNewTab && headerRequests.isEmpty, "New Tab opens the command bar")
    model.paletteOpen = false

    check(model.canCreateSpace && model.beginNewSpace() && model.newSpace != nil, "New Space… from the header menu opens the Create a Space panel")
    model.snapshot = ChromiumSidebarSnapshot(pages: [page], selected: 1, isPrivate: true, workspaceLayout: layout)
    check(!model.canCreateSpace, "a private window cannot create a Space, so the menu item is disabled")

    model.editName(layout.spaces[1 % layout.spaces.count])
    check(model.nameEditorOpen && model.editingWorkspace == layout.spaces[1 % layout.spaces.count].id, "Rename Space… opens the name editor for that Space")
}
