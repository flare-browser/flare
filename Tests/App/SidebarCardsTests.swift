import Foundation

private func cardsSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

@MainActor
func runSidebarCardsTests() {
    let page = PinNode.page(SavedPage(id: UUID(), url: "https://a.example", title: "A"))
    let one = PinFolder(id: UUID(), name: "Work", collapsed: true, children: [page])
    let two = PinFolder(id: UUID(), name: "Docs", collapsed: false, children: [page, page])
    check(SidebarFolderCard.count(two) == 2 && SidebarFolderCard.countText(one) == "1", "cards: the folder count is its direct children")
    check(SidebarFolderCard.spoken(one) == "Work, folder, 1 item" && SidebarFolderCard.spoken(two) == "Docs, folder, 2 items", "cards: the spoken label carries the count")
    check(SidebarFolderCard.symbol(one) == "folder" && SidebarFolderCard.symbol(two) == "folder.fill", "cards: the icon follows collapse")
    check(SidebarMetrics.tileColumns == 4 && SidebarMetrics.rowHeight >= 28 && SidebarMetrics.closeSlot >= 28, "cards: tiles are a row of four and rows keep a 28 pt target")
    let appearance = cardsSource("Sources/UI/SidebarAppearance.swift")
    check(appearance.contains(".frame(maxWidth: .infinity, minHeight: SidebarMetrics.tileHeight, maxHeight: SidebarMetrics.tileHeight)") && !appearance.contains("struct SidebarFolderLabel"), "cards: tiles are squircles and the old folder label is gone")
    let view = cardsSource("App/Sidebar/SidebarView.swift")
    check(appearance.contains("enum SiteIconTint") && view.contains("SidebarMetrics.favoriteColumns(shownFavorites.count"), "cards: Favorites fill the row")
    check(view.contains("SidebarPinSegment.segments(shownPinRows)") && view.contains("pinRow(row,inCard:true)"), "cards: a folder and its pages sit on one card")
    check(!view.contains("ChromiumSpaceHeaderControl(model:model,layout:layout)"), "header: no Space dropdown at the top of the sidebar")
    if let favs = view.range(of: "if !shownFavorites.isEmpty {"), let pins = view.range(of: "SidebarPinSegment.segments(shownPinRows)"),
       let div = view.range(of: "ChromiumTodayDivider(model:model,layout:layout,state:divider)"), let new = view.range(of: "{ model.send(.new) }.modifier(ChromiumSpaceAreaDrop"),
       let tabs = view.range(of: "ChromiumSplitPlan.rows(tabs:shownTabIDs") {
        check(favs.lowerBound < pins.lowerBound && pins.lowerBound < div.lowerBound && div.lowerBound < new.lowerBound && new.lowerBound < tabs.lowerBound, "order: Favorites, pinned, divider, New Tab, tabs")
    } else { check(false, "order: every sidebar section is present") }
    check(!view.contains("// Section label: the Space name") && view.contains("{ .pinnedEnd }") && view.contains("{ .favoritesEnd }") || view.contains("placement:.favoritesEnd"), "order: no Space name row between Favorites and pinned; drop targets remain")
    check(view.contains("ChromiumFavoriteGhostTile"), "favorites: dragging shows squircle drop slots")
    check(view.contains("SidebarFolderCardLabel(folder:folder,hovered:hover.on") && view.contains("SidebarFolderCard.spoken(folder)"), "cards: the folder row uses the card and speaks its count")
    check(view.contains("page.playing == true && page.muted != true ? Color.accentColor"), "cards: the row's audio glyph tints while playing")
}
