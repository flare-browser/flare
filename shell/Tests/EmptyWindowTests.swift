import Foundation

private func ewSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

func runEmptyWindowTests() {
    typealias W = ChromiumEmptyWindow
    func needs(_ live: [Int], _ closing: Set<Int>, saved: Bool = true, windowClosing: Bool = false, quitting: Bool = false) -> Bool {
        W.needsPlaceholder(live: live, closing: closing, saved: saved, windowClosing: windowClosing, quitting: quitting)
    }
    check(needs([1], [1]), "emptywindow: closing the only tab keeps the window with a placeholder")
    check(needs([1, 2, 3], [1, 2, 3]), "emptywindow: archiving or clearing every tab keeps the window")
    check(!needs([1, 2], [1]), "emptywindow: a window with another page left needs no placeholder")
    check(!needs([1], [1], windowClosing: true) && !needs([1], [1], quitting: true), "emptywindow: closing the window or quitting still closes it")
    check(!needs([1], [1], saved: false) && !needs([], []), "emptywindow: private and blank windows, and windows with no pages, are left alone")
    check(W.showsEmptyState(placeholders: 1, recordedPages: 0) && !W.showsEmptyState(placeholders: 1, recordedPages: 1) && !W.showsEmptyState(placeholders: 0, recordedPages: 0),
          "emptywindow: the cover shows only while the placeholder is all that remains")
    check(W.retiresPlaceholder(placeholders: 1, recordedPages: 1) && !W.retiresPlaceholder(placeholders: 1, recordedPages: 0), "emptywindow: a new page retires the placeholder")
    check(ChromiumWindowMetrics.coversPage(creating: true, sidebar: 242, immersive: false), "emptywindow: the empty state uses the Create a Space cover")
    var ids: [Int32] = [4, 5], closing: [Int32] = [4, 5]
    check(flareWindowNeedsPlaceholder(&ids, 2, &closing, 2, true, false, false) && !flareWindowNeedsPlaceholder(&ids, 2, &closing, 1, true, false, false), "emptywindow: the native bridge applies the same rule")
    let snap = try? JSONDecoder().decode(ChromiumSidebarSnapshot.self, from: Data(#"{"pages":[],"selected":0,"isPrivate":false,"emptyWindow":true}"#.utf8))
    check(snap?.emptyWindow == true, "emptywindow: the snapshot carries the flag")
    let sidebar = ewSource("shell/SidebarView.swift")
    check(sidebar.contains("ChromiumFavoritesDropStrip(model:model,drag:model.spaceDrag,workspace:workspace)") && sidebar.contains("if workspace.favorites.isEmpty { ChromiumFavoritesDropStrip"),
          "favorites: a Space with no Favorites shows a drop strip at the top while a tab is dragged")
    check(sidebar.contains("Drop here to favorite") && sidebar.contains("model.send(.favoritePage,record:$0)"), "favorites: dropping on the strip favorites the page")
    let space = ewSource("shell/NewSpacePanel.swift")
    check(!space.contains("ChromiumNewSpaceProfileRow(model: model, draft: draft, layout: layout)"), "create space: the Profile row is gone from the panel")
    let top = sidebar.components(separatedBy: "private struct ChromiumSidebarTopRow")
    check(top.count > 1 && top[1].prefix(4200).contains(".background(ChromiumWindowDragArea())"), "window drag: the sidebar's top row (beside the traffic lights) moves the window")
    let native = ewSource("shell/NativeShell.mm")
    check(native.contains("startupPlaceholders.contains(browser->GetIdentifier())) {") && native.contains("LoadURL(\"about:blank\")"), "empty window: a placeholder goes to a blank page, never the start page or Chromium's landing page")
    check(native.contains("CefRefPtr<CefBrowser> target;\n  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) { target = browser; break; }\n  if (!target) return;"), "close tab: closeIdentifier holds its own CefRefPtr, never an element of browsers_, across FlareNativeWillCloseTab (which appends the placeholder)")
    check(native.contains("[self layout:@\"pageInfo\" fields:@{@\"id\":pageRecords[@(identifier)]}][@\"page\"][@\"closeSuccessor\"]")
          && native.contains("if ([next isKindOfClass:NSString.class]) [self selectRecord:next];\n  }\n  FlareNativeWillCloseTab(target);"),
          "close tab: the layout's same-Space successor is selected before the engine closes the page, so the engine never picks across Spaces")
    check(sidebar.contains("ChromiumWhileDragging(drag:model.spaceDrag) { dragging in") && !sidebar.contains("if model.spaceDrag.state.active && shownFavorites")
          && sidebar.contains("if dragging && shownFavorites.count < BrowserModel.maxFavorites { ChromiumFavoriteGhostTile(plus:true) }"),
          "favorites: the grid's drop slot observes the drag session, so it goes when the drag ends instead of staying until the next model change")
    check(native.contains("if (blank || !IsWebAddress(url)) return;"), "empty window: a blank page is never saved, so no New Tab row is made for it")
    check(!sidebar.contains("Text(\"No tabs open\")") && sidebar.contains("No tabs open. Press Command T for a new tab."), "empty window: the page area is blank, with no New Tab text or button")
    check(native.contains("LoadURL(url.length ? url.UTF8String : \"about:blank\")"), "restore: a saved blank page loads a blank page, not Chromium's landing page")
    check(native.contains("startupPlaceholders.insert(browser->GetIdentifier());\n          // The saved page cannot be loaded"), "restore: a saved page that cannot load shows a blank page, not Chromium's landing page")
    check(FlareStartPage.isChromiumNewTabAddress("https://www.google.com/_/chrome/newtab?ie=UTF-8") && FlareStartPage.isChromiumNewTabAddress("https://www.google.co.in/_/chrome/newtab")
          && !FlareStartPage.isChromiumNewTabAddress("https://www.google.com/search?q=yt") && !FlareStartPage.isChromiumNewTabAddress("https://evil.example/_/chrome/newtab"),
          "newtab: Google's hosted new tab page is a landing page, ordinary Google searches and other hosts are not")
    check(native.contains("std::string address = start ? start : \"about:blank\";"), "newtab: with no start page yet (launch), the tab goes blank rather than showing Chromium's landing page")
    check(!native.contains("performWindowDragWithEvent") && !sidebar.contains("performDrag(with") && !ewSource("shell/TopStripView.swift").contains("performDrag(with")
          && ewSource("shell/PanelKit.swift").contains("func flareDrag(with"), "window drag: every drag area tracks the pointer itself instead of asking the system, so a frameless window moves")
    check(native.contains("if (![value isKindOfClass:NSString.class] || !value.length) return false;"), "IsWebAddress refuses nil before NSURLComponents (a command-bar new tab with no address yet crashed)")
}
