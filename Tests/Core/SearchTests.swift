import AppKit

func runActionSymbolTests() {
    check(BrowserAction.openLibrary(.downloads).symbol == LibrarySection.downloads.symbol, "Library commands show their section's symbol")
    check(BrowserAction.pageTool(.printPage).symbol == "printer" && BrowserAction.newTab.symbol != nil, "common commands have their own symbol")
    check(BrowserAction.selectTab(UUID()).symbol == nil, "page results keep their page or kind icon")
}
