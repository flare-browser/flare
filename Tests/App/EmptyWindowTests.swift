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
    check(ChromiumWindowMetrics.coversEmptyWindow(true, sidebar: 0) && ChromiumWindowMetrics.coversEmptyWindow(true, sidebar: 242),
          "emptywindow: with no tabs the page is covered with the sidebar hidden or in full screen too, never a black blank page")
    check(!ChromiumWindowMetrics.coversEmptyWindow(true, sidebar: nil) && !ChromiumWindowMetrics.coversEmptyWindow(false, sidebar: 0),
          "emptywindow: the attached side panel and a window with tabs are not covered")
    var ids: [Int32] = [4, 5], closing: [Int32] = [4, 5]
    check(flareWindowNeedsPlaceholder(&ids, 2, &closing, 2, true, false, false) && !flareWindowNeedsPlaceholder(&ids, 2, &closing, 1, true, false, false), "emptywindow: the native bridge applies the same rule")
    let snap = try? JSONDecoder().decode(ChromiumSidebarSnapshot.self, from: Data(#"{"pages":[],"selected":0,"isPrivate":false,"emptyWindow":true}"#.utf8))
    check(snap?.emptyWindow == true, "emptywindow: the snapshot carries the flag")
    let sidebar = ewSource("App/Sidebar/SidebarView.swift")
    check(sidebar.contains("ChromiumFavoritesDropStrip(model:model,drag:model.spaceDrag,workspace:workspace)") && sidebar.contains("if workspace.favorites.isEmpty { ChromiumFavoritesDropStrip"),
          "favorites: a Space with no Favorites shows a drop strip at the top while a tab is dragged")
    check(sidebar.contains("Drop here to favorite") && sidebar.contains("model.send(.favoritePage,record:$0)"), "favorites: dropping on the strip favorites the page")
    let space = ewSource("App/Spaces/NewSpacePanel.swift")
    check(!space.contains("ChromiumNewSpaceProfileRow(model: model, draft: draft, layout: layout)"), "create space: the Profile row is gone from the panel")
    let top = sidebar.components(separatedBy: "private struct ChromiumSidebarTopRow")
    check(top.count > 1 && top[1].prefix(4200).contains(".background(ChromiumWindowDragArea())"), "window drag: the sidebar's top row (beside the traffic lights) moves the window")
    let native = ewSource("App/Host/NativeShell.mm")
    check(native.contains("weakPoll.fireDate = NSDate.distantFuture;") && native.contains("self.extensionTimer.tolerance = 0.5;")
          && native.contains("idleTimer.tolerance = 10;"), "perf: the extension poll parks while Flare is inactive; timers allow coalescing")
    let powerups = ewSource("App/Settings/SettingsPowerupsPane.swift")
    check(!powerups.contains("Keychain.read") && powerups.contains("account.map(Keychain.contains)"),
          "perf: the Powerups pane checks for a saved key off the main thread without reading the secret")
    let bridge = ewSource("App/Bridge/LayoutBridge.swift")
    check(bridge.contains("if request.operation == .updateTab { store.saveSoon(next, sanitized: true) } else { try store.save(next, sanitized: true) }")
          && bridge.contains("document = next\n                store.saveSoon(next, sanitized: true)") && bridge.contains("store.flush()"),
          "perf: tab activity and page titles are saved later off the main thread; structural changes save at once; quit and window close flush")
    check(native.contains("if (browsers_.size() == 1 && !quitInProgress && ![self.workspaceReply[@\"selectedPage\"] isEqual:record]) {\n    NSDictionary* info = [self layout:@\"pageInfo\""),
          "perf: a page event asks the layout about the page only when the window must select it, not on every title change")
    check(bridge.contains("if !includeArchive { projected?.archive = [] }") && bridge.contains("return reply(window: window, includeArchive: true)"),
          "perf: bridge replies leave out the Archive, except a full snapshot")
    typealias R = ChromiumSpaceReorder
    let (s1, s2, s3) = (UUID(), UUID(), UUID())
    check(R.space(from: R.payload(s2)) == s2 && R.space(from: s2.uuidString) == nil, "spaces: a Space drag is never read as a page drop, and back")
    check(R.anchor(moving: s3, onto: s1, order: [s1, s2, s3]) == .some(s1), "spaces: dragged leftward onto a mark, a Space lands before it")
    check(R.anchor(moving: s1, onto: s2, order: [s1, s2, s3]) == .some(s3) && R.anchor(moving: s1, onto: s3, order: [s1, s2, s3]) == .some(nil),
          "spaces: dragged rightward onto a mark, a Space lands after it (last when it is the last)")
    check(R.anchor(moving: s2, onto: s2, order: [s1, s2, s3]) == nil, "spaces: dropped on itself, nothing moves")
    check(native.contains("[self layout:@\"moveWorkspace\" fields:@{@\"id\":action[@\"workspace\"],@\"before\":action[@\"anchor\"] ?: NSNull.null}]")
          && sidebar.contains(".draggable(ChromiumSpaceReorder.payload(space.id))") && sidebar.contains("Button(\"Move Left\")"),
          "spaces: a Space's mark can be dragged, or moved from its menu, to reorder the Spaces")
    check(native.contains("if (emptyWindow || (rows.count == 0 && self.layoutWindow && !self.isPrivateWindow && !self.blank)) state[@\"emptyWindow\"] = @YES;"),
          "empty window: a Space with no open page shows the empty state, not another Space's page or a black page")
    check(native.contains("intendedAddresses[@(browser->GetIdentifier())] = address;\n    }\n  }\n  FlarePendingPage* pending"),
          "peek: Open as Tab (and any saved page opened anew) loads the page's address, never the start page")
    check(native.contains("} else if (first && restoreInitialPage && !selected && browsers_.size() == 1") && native.contains("emptyPlaceholders.insert(browser->GetIdentifier());\n        browser->GetMainFrame()->LoadURL(\"about:blank\");"),
          "empty window: a first launch with nothing saved opens on the empty window, not an about:blank tab")
    check(sidebar.contains("ChromiumEmptyWindowPrompt(model:model,hint:true)") && sidebar.contains("Press ⌘T for a new tab"),
          "empty window: full screen and a hidden sidebar show the Space's theme and a ⌘T hint")
    check(native.contains("startupPlaceholders.contains(browser->GetIdentifier())) {") && native.contains("LoadURL(\"about:blank\")"), "empty window: a placeholder goes to a blank page, never the start page or Chromium's landing page")
    check(native.contains("CefRefPtr<CefBrowser> target;\n  for (const auto& browser : browsers_) if (browser->GetIdentifier() == identifier) { target = browser; break; }\n  if (!target) return;"), "close tab: closeIdentifier holds its own CefRefPtr, never an element of browsers_, across FlareNativeWillCloseTab (which appends the placeholder)")
    check(native.contains("[self layout:@\"pageInfo\" fields:@{@\"id\":pageRecords[@(identifier)]}][@\"page\"][@\"closeSuccessor\"]")
          && native.contains("      [self selectRecord:next];\n    }\n  }\n  FlareNativeWillCloseTab(target);"),
          "close tab: the layout's same-Space successor is selected before the engine closes the page, so the engine never picks across Spaces")
    check(native.contains("closeReturns[@(identifier)] = pageRecords[@(identifier)];") && native.contains("if (kept) [shells[Key(FlareNativeWindowForBrowser(browser))] selectRecord:kept];"),
          "close tab: choosing Stay in the page's Leave dialog selects the kept page again, so the next ⌘W does not close its neighbour")
    check(sidebar.contains("ChromiumWhileDragging(drag:model.spaceDrag) { _ in") && !sidebar.contains("if model.spaceDrag.state.active && shownFavorites")
          && sidebar.contains("count:SidebarMetrics.favoriteColumns(shownFavorites.count))") && !sidebar.contains("ChromiumFavoriteGhostTile(plus:"),
          "favorites: a drag never adds a slot to a Favorites row, so tiles don't resize mid-drag, and the empty-row slots carry no star")
    check(native.contains("if (blank || !IsWebAddress(url)) return;"), "empty window: a blank page is never saved, so no New Tab row is made for it")
    check(sidebar.contains("ChromiumEmptyWindowPrompt(model:model,hint:sidebar == 0)") && sidebar.contains("if hint {") && sidebar.contains("No tabs open. Press Command T for a new tab."),
          "empty window: with the sidebar showing the page area is blank (the sidebar says what to do); a hint shows only without it")
    check(native.contains("LoadURL(url.length ? url.UTF8String : \"about:blank\")"), "restore: a saved blank page loads a blank page, not Chromium's landing page")
    check(native.contains("startupPlaceholders.insert(browser->GetIdentifier());\n          // The saved page cannot be loaded"), "restore: a saved page that cannot load shows a blank page, not Chromium's landing page")
    check(FlareStartPage.isChromiumNewTabAddress("https://www.google.com/_/chrome/newtab?ie=UTF-8") && FlareStartPage.isChromiumNewTabAddress("https://www.google.co.in/_/chrome/newtab")
          && !FlareStartPage.isChromiumNewTabAddress("https://www.google.com/search?q=yt") && !FlareStartPage.isChromiumNewTabAddress("https://evil.example/_/chrome/newtab"),
          "newtab: Google's hosted new tab page is a landing page, ordinary Google searches and other hosts are not")
    check(native.contains("std::string address = start ? start : \"about:blank\";"), "newtab: with no start page yet (launch), the tab goes blank rather than showing Chromium's landing page")
    check(!native.contains("performWindowDragWithEvent") && !sidebar.contains("performDrag(with") && !ewSource("App/TopStrip/TopStripView.swift").contains("performDrag(with")
          && ewSource("App/Panels/PanelKit.swift").contains("func flareDrag(with"), "window drag: every drag area tracks the pointer itself instead of asking the system, so a frameless window moves")
    check(native.contains("if (![value isKindOfClass:NSString.class] || !value.length) return false;"), "IsWebAddress refuses nil before NSURLComponents (a command-bar new tab with no address yet crashed)")
    let peek = ewSource("App/Host/Peek.mm")
    check(peek.contains("kPeekBlur = 1.0;") && peek.contains("kPeekDim = 0.34;") && peek.contains("kPeekShadowRadius = 36;"),
          "peek: the page behind is clearly blurred and shaded, and the card lifts off it with a deep soft shadow")
    let views = ewSource("App/Host/ViewsHost.mm")
    check(views.contains("kCardInset + (barShown ? kPageBarHeight : 0) + chrome.developer") && views.contains("CefInsets(chrome.top + chrome.developer,")
          && ewSource("App/Host/NativeShell.mm").contains("FlareViewsHostSetDeveloperBar(_host, (int)ceil(FlareTopStripDeveloperBar("),
          "Developer Mode bar: the page starts below the bar instead of under it, with the sidebar shown or hidden")
    let thin = ewSource("Chromium/cef-patches/0024-flare-thin-split.patch")
    check(ewSource("Chromium/cef-patches/series.json").contains("0024-flare-thin-split.patch")
          && thin.contains("+-  static constexpr int kHandleResizeAxisPadding = 6;") && thin.contains("++  static constexpr int kHandleResizeAxisPadding = 0;")
          && thin.contains("++  static constexpr int kSplitViewContentInset = 0;") && thin.contains("++constexpr int kSplitViewContentPadding = 0;"),
          "split: panes fill the page card with a 2 px divider (the 2 px handle, no padding) and no extra padding")
    check(!native.contains("if (selected) [self selectRecord:selected]; else [self newTab:nil];")
          && native.contains("[(NSView*)responder isDescendantOf:page]) [self.window makeFirstResponder:nil];")
          && native.contains("hidden->GetHost()->SendMouseMoveEvent(leave, true);"),
          "empty Space: switching to a Space with no tabs shows its empty state, takes the keys off the hidden page and clears its link bubble")
    check(peek.contains("kPeekWidthFraction = 0.78;") && peek.contains("const CGFloat x = round((size.width - width) / 2);")
          && peek.contains("[panel setFrame:parentWindow.frame display:YES];"),
          "peek: the card is wide and centred on the whole window, sidebar included")
}
