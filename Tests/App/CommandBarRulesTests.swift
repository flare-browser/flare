import Foundation

// Command bar: stale results, inline completion split, extension row titles, list height. Windowless.

@MainActor
func runCommandBarRulesTests() {
    typealias Rules = ChromiumCommandBarRules
    check(Rules.accepts(resultsQuery: "link", typed: "link") && !Rules.accepts(resultsQuery: "l", typed: "link"), "results are accepted only for the text now typed")
    check(Rules.completionSuffix("inkedin.com", resultsQuery: "l", typed: "li") == nil && Rules.completionSuffix("inkedin.com", resultsQuery: "l", typed: "l") == "inkedin.com"
          && Rules.completionSuffix("", resultsQuery: "l", typed: "l") == nil && Rules.completionSuffix("x", resultsQuery: nil, typed: "") == nil, "a completion needs results ranked for the typed text")
    let split = CommandTextField.fieldContent(typed: "l", completion: "inkedin.com")
    check(split.text == "linkedin.com" && split.selection == NSRange(location: 1, length: 11), "the field shows the typed text, then the completion selected")
    let bare = CommandTextField.fieldContent(typed: "é", completion: nil)
    check(bare.text == "é" && bare.selection == NSRange(location: 1, length: 0), "without a completion the caret ends the typed text")
    check(CommandTextField.fieldContent(typed: "😀", completion: "x").selection.location == 2, "the selection counts UTF-16 units")

    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    func item(_ id: String) -> ChromiumPaletteItem {
        ChromiumPaletteItem(id: id, kind: "tab", label: "Tab", title: id, subtitle: "", shortcut: nil, symbol: "globe", intent: "Switch", step: .init(operation: "openPage"))
    }
    model.openPalette("l")
    check(model.acceptPalette(.init(query: "l", items: [item("a")])) && model.palette.map(\.id) == ["a"] && model.paletteResultsQuery == "l", "results for the typed text are shown")
    model.setPaletteQuery("link")
    check(!model.acceptPalette(.init(query: "l", items: [item("stale")])) && model.palette.map(\.id) == ["a"], "a late reply for earlier text is dropped")
    check(model.paletteResultsQuery != model.paletteQuery, "until the reply for the new text arrives nothing completes")
    model.paletteSelection = 5
    check(model.acceptPalette(.init(query: "link", items: [item("b"), item("c")])) && model.paletteSelection == 1 && model.paletteResultsQuery == "link", "the reply for the new text replaces the list and keeps the selection in range")
    let decoded = try? JSONDecoder().decode(ChromiumPaletteResults.self, from: Data("{\"query\":\"q\",\"items\":[]}".utf8))
    check(decoded?.query == "q" && decoded?.items.isEmpty == true, "the layout's reply carries its query")

    // Extension rows: the command's human name, never its raw name.
    let id = String(repeating: "a", count: 32)
    typealias Command = ChromiumExtensionCommand
    check(Command(id: id, extName: "Speed", command: "command L").paletteTitle == nil && Command(id: id, extName: "Speed", command: "go", description: " \n").paletteTitle == nil, "a command without a description has no row title")
    check(Command(id: id, extName: "Speed", command: "inc", description: " Faster ").paletteTitle == "Faster" && Command(id: id, extName: "Speed", command: "_execute_action").paletteTitle == "Open Speed", "a described command or an action has one")
    let listed = ChromiumExtensionCommands.descriptors(actions: [], commands: [Command(id: id, extName: "Speed", command: "command L"), Command(id: id, extName: "Speed", command: "inc", description: "Faster")]).descriptors
    check(listed.map(\.title) == ["Faster"] && listed[0].extensionName == "Speed", "the command bar lists only commands that have a name, with the extension beside it")

    check(Command(id: id, extName: "Speed", command: "command A", description: "Command A").paletteTitle == nil, "a description that only repeats the raw name is not a title")
    // Empty query: Favorites and open tabs before extension commands.
    func result(_ kind: PaletteKind, _ n: String, _ action: BrowserAction) -> PaletteResult { PaletteResult(id: "\(kind.rawValue):\(n)", kind: kind, title: n, subtitle: "", shortcut: nil, action: action) }
    var ordering = PaletteSources(context: ActionContext(model: .fresh()), history: [], searchEngine: .google)
    let installed = ChromiumExtensionCommands.descriptors(actions: [], commands: [Command(id: id, extName: "Speed", command: "inc", description: "Faster")])
    ordering.extensionCommands = installed.descriptors
    let ordered = ChromiumCommandBarRules.emptyQueryResults(ordering)
    let firstExtension = ordered.firstIndex { if case .performExtension = $0.action { return true }; return false }
    check(firstExtension != nil && ordered.prefix(upTo: firstExtension!).contains { $0.kind == .command }, "with nothing typed, built-in commands come before extension commands")
    check(ordered.filter { if case .performExtension = $0.action { return true }; return false }.count == 1, "the extension command is still listed once")

    // Page Tools popover: a click opens it with nothing focused; the keyboard keeps first-button focus.
    check(ChromiumAnchoredPanel.opensFromPointer(.leftMouseDown) && ChromiumAnchoredPanel.opensFromPointer(.leftMouseUp) && !ChromiumAnchoredPanel.opensFromPointer(.keyDown) && !ChromiumAnchoredPanel.opensFromPointer(nil), "only a pointer press opens the popover without focusing a button")

    // List geometry: blocks of one pitch, capped, footer outside the list.
    typealias M = ChromiumWindowMetrics
    let pitch = Double(M.commandRowHeight + M.commandRowSpacing)
    check(ChromiumPaletteHeight.content(count: 2, headings: 0) == 2 * pitch + 11 && ChromiumPaletteHeight.content(count: 2, headings: 2) == 2 * pitch + 2 * Double(M.commandSectionHeight) + 11, "rows and headings are fixed-size blocks")
    check(ChromiumPaletteHeight.fitted(count: 100, headings: 5, viewportHeight: 2000, top: 100, footer: true) == ChromiumPaletteHeight.snapped(Double(M.commandListMax)), "a long list scrolls inside a capped region of whole rows")
    for viewport in [400.0, 480, 500, 560, 700, 2000] {
        let h = ChromiumPaletteHeight.fitted(count: 100, headings: 0, viewportHeight: viewport, top: 100, footer: true)
        let rows = (h - ChromiumPaletteHeight.listPadding.top - ChromiumPaletteHeight.listPadding.bottom) / pitch
        check(rows == rows.rounded() || h < pitch + 11, "a capped list in a \(Int(viewport)) pt window ends on a whole row (no row cut at the scroll edge)")
    }
    let short = ChromiumPaletteHeight.fitted(count: 100, headings: 5, viewportHeight: 500, top: 100, footer: true)
    check(short + Double(M.commandBarHeader + M.commandFooterHeight) + 100 <= 500, "the list, header and footer stay inside the window")
    check(ChromiumPaletteHeight.fitted(count: 0, headings: 0, viewportHeight: 800, top: 100, footer: false) == ChromiumPaletteHeight.emptyHeight, "an empty list has a fixed height")
}
