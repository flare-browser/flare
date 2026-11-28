import SwiftUI
import AppKit
import Foundation

// Windowless: pure rules behind the Create a
// Space whole-window cover, the draft theme, the frame geometry, the bottom bar's dots, the command bar, the panel and the
// Settings window. The drawn result needs a window and is checked by eye.

/// Requests the sidebar model sent through its C callback during these tests.
private var flareCreateSpaceRequests: [[String: Any]] = []

@MainActor
func runCreateSpaceTests() {
    flareFrameMetricTests()
    flareDraftSurfaceTests()
    flareCoverModelTests()
    flareMenuCommandTests()
    flareSpaceStripTests()
    flareNewSpacePanelMetricTests()
    flareCustomThemeTests()
    flareSettingsMetricTests()
}

@MainActor
private func flareFrameMetricTests() {
    typealias M = ChromiumWindowMetrics
    check(M.inset == 5 && M.cornerRadius == 10 && M.sidebarRadius == 10, "the page card and sidebar panel sit 5 pt in with about 10 pt corners ")
    check(M.sidebarPanel(height: 700, sidebar: 240) == CGRect(x: 5, y: 5, width: 235, height: 690), "the sidebar panel is inset 5 pt from the left, top and bottom")
    check(M.sidebarPanel(height: 4, sidebar: 2) == CGRect(x: 5, y: 5, width: 0, height: 0), "a tiny window never gives the panel a negative size")
    check(M.spaceThemeFade == 0.2 && M.draftWash == 0.1, "the theme cross-fades in 0.2 s and the draft's page surface is a 10% white wash")
    check(M.coversPage(creating: true, sidebar: 240, immersive: false), "a drafted Space covers the page while the sidebar shows")
    check(!M.coversPage(creating: false, sidebar: 240, immersive: false), "no draft, no cover")
    check(!M.coversPage(creating: true, sidebar: 0, immersive: false) && !M.coversPage(creating: true, sidebar: 0, immersive: true),
          "with the sidebar hidden the page stays visible (the panel is not on screen)")
    check(!M.coversPage(creating: true, sidebar: nil, immersive: false), "the attached side panel never covers Chrome's page")
    check(!M.coversPage(creating: true, sidebar: 240, immersive: true), "an immersive window is never covered")
    check(M.commandRowHeight == 45 && M.commandRowHeight + M.commandRowSpacing == 50 && M.commandBarHeader == 69,
          "command bar rows are a 45 pt highlight on a 50 pt pitch under a 69 pt header ")
    check(abs(M.commandBarTop(height: 776) - 221) < 0.01 && abs(M.commandBarTop(height: 1073) - 369.5) < 0.01,
          "the command bar is centred, 4 pt above centre")
    check(M.commandBarTop(height: 300) == 24 && M.commandBarTop(height: .nan) == 24 && M.commandBarTop(height: .infinity) == 24,
          "a short or invalid window keeps the bar 24 pt from the top")
    check(M.spaceDot == 8 && M.spaceDotIdle == 0.4 && ChromiumSpaceMark.slot == 30, "Space dots are 8 pt, 40% when not chosen, in a 30 pt target")
}

private func hex(_ rgb: ChromiumThemeContrast.RGB) -> (Int, Int, Int) {
    (Int((rgb.r * 255).rounded()), Int((rgb.g * 255).rounded()), Int((rgb.b * 255).rounded()))
}

private func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), _ tolerance: Int) -> Bool {
    abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
}

@MainActor
private func flareDraftSurfaceTests() {
    let theme = ChromiumNewSpaceTheme.draftSurface
    check(theme.appearance == .dark && theme.finish == .solid && theme.points.map(\.hex) == ["#0C0D24", "#130D23"],
          "the draft surface is a dark navy, drawn as one solid wash")
    let samples = ChromiumThemeContrast.surfaces(theme, scheme: .dark)
    let sidebar = samples.first.map(hex) ?? (0, 0, 0)
    check(near(sidebar, (12, 13, 36), 2), "the draft sidebar renders within 2/255 of #0c0d24 (got \(sidebar))")
    let wash = ChromiumWindowMetrics.draftWash
    let page = samples.first.map { hex((r: $0.r + (1 - $0.r) * wash, g: $0.g + (1 - $0.g) * wash, b: $0.b + (1 - $0.b) * wash)) } ?? (0, 0, 0)
    check(near(page, (38, 38, 58), 3), "the draft page surface renders within 3/255 of #26263a (got \(page))")
    check(ChromiumThemeContrast.scheme(for: theme, inherited: .light) == .dark && ChromiumThemeContrast.scrim(theme, scheme: .dark) == 0,
          "the draft surface reads with light text and needs no scrim")
    check(ChromiumNewSpaceFields().request(profiles: []) == nil && ChromiumNewSpaceTheme.none.theme == nil,
          "the draft surface is only a preview: an untouched theme choice still sends no theme")
}

@MainActor
private func flareCoverModelTests() {
    let callback: FlareSidebarAction = { request, _ in
        guard let request, let data = String(cString: request).data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        flareCreateSpaceRequests.append(object)
    }
    func notices() -> [Bool] { flareCreateSpaceRequests.filter { $0["operation"] as? String == "newSpaceChanged" }.compactMap { $0["open"] as? Bool } }
    let model = ChromiumSidebarModel(context: NSObject(), action: callback)
    let layout = ChromiumSidebarLayout(model: .fresh())
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    model.windowFrame = 240
    flareCreateSpaceRequests = []

    let before = model.themeRevision
    check(model.beginNewSpace() && model.chromeTheme == ChromiumNewSpaceTheme.draftSurface, "an open panel with no theme chosen draws the dark draft surface")
    check(model.themeRevision != before, "opening the panel cross-fades to the draft surface")
    check(model.coversPage, "the panel covers the page card in Flare's own window")
    check(notices() == [true], "native hears once that the panel opened")
    check(model.beginNewSpace() && notices() == [true], "opening an open panel again sends nothing")

    model.newSpace?.fields.theme = .preset("moss")
    check(model.chromeTheme == ChromiumNewSpaceTheme.preset("moss").theme, "a chosen theme replaces the draft surface everywhere")
    model.newSpace?.fields.theme = .none
    check(model.chromeTheme == ChromiumNewSpaceTheme.draftSurface, "going back to no theme shows the draft surface again")

    model.windowFrame = 0
    check(!model.coversPage, "hiding the sidebar uncovers the page")
    model.windowFrame = 240
    model.fullScreen = true
    check(model.coversPage, "full screen with the sidebar showing keeps the cover")
    model.fullScreen = false

    let open = model.themeRevision
    model.cancelNewSpace()
    check(model.newSpace == nil && !model.coversPage && model.chromeTheme == layout.effectiveTheme, "Cancel brings back the page and the Space's theme")
    check(model.themeRevision != open || layout.effectiveTheme == ChromiumNewSpaceTheme.draftSurface, "Cancel cross-fades back to the Space's theme")
    check(notices() == [true, false], "native hears once that the panel closed")
    model.cancelNewSpace()
    check(notices() == [true, false], "closing a closed panel sends nothing")

    flareCreateSpaceRequests = []
    model.beginNewSpace()
    model.newSpace?.fields.name = "Garden"
    model.createNewSpace()
    let operations = flareCreateSpaceRequests.compactMap { $0["operation"] as? String }
    check(operations == ["newSpaceChanged", "newSpaceChanged", "createWorkspace"] && notices() == [true, false],
          "Create closes the cover once, before its one createWorkspace")
    check(!model.coversPage, "the page returns after Create")

    let side = ChromiumSidebarModel(context: NSObject(), action: callback)
    side.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    check(side.beginNewSpace() && !side.coversPage, "the attached side panel opens the panel without covering Chrome's page")
    side.cancelNewSpace()
    flareCreateSpaceRequests = []
}

@MainActor
private func flareMenuCommandTests() {
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    check(!model.menuCommand("renameSpace") && !model.menuCommand("revealPage"), "menu commands need a layout")
    let layout = ChromiumSidebarLayout(model: .fresh())
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: false, workspaceLayout: layout)
    model.beginNewSpace()
    check(model.menuCommand("renameSpace") && model.nameEditorOpen && model.editingWorkspace == layout.workspace.id
          && model.workspaceName == layout.workspace.name && model.newSpace == nil, "Rename Space opens the name editor on the shown Space, closing a draft")
    model.nameEditorOpen = false
    let reveal = model.revealRequest
    let revealed = model.menuCommand("revealPage")
    check(revealed == (layout.workspace.selectedID != nil) && (model.revealRequest != reveal) == revealed, "Reveal Tab asks the list to scroll only when a page is selected")
    check(!model.menuCommand("unknown"), "an unknown menu command is refused")
    model.snapshot = ChromiumSidebarSnapshot(pages: [], selected: 0, isPrivate: true, workspaceLayout: layout)
    check(!model.menuCommand("renameSpace"), "a private window refuses Space menu commands")
}

private func flareSpaceStripTests() {
    typealias R = ChromiumSpaceStripRule
    check(R.capsuleIndex(spaces: 3, current: 1, drafting: false) == 1, "the capsule sits on the shown Space")
    check(R.capsuleIndex(spaces: 3, current: 1, drafting: true) == 3, "while drafting the capsule sits on the draft's mark after the last Space")
    check(R.capsuleIndex(spaces: 3, current: nil, drafting: false) == 0 && R.capsuleIndex(spaces: 0, current: nil, drafting: true) == 0, "missing positions fall back to the first slot")
    check(R.showsDot(glyph: nil, emoji: nil) && !R.showsDot(glyph: .home, emoji: nil) && !R.showsDot(glyph: nil, emoji: "🌿"),
          "a Space without a glyph or emoji shows a dot; one with either keeps it")
    check(R.dotOpacity(selected: true, hovered: false) == 1 && R.dotOpacity(selected: false, hovered: true) == 1 && R.dotOpacity(selected: false, hovered: false) == 0.4,
          "the chosen or hovered dot is full strength, the others 40%")
}

private func flareNewSpacePanelMetricTests() {
    typealias N = ChromiumNewSpaceMetrics
    check(N.nameRowHeight == 36 && N.profileRowHeight == 37 && N.themeRowHeight == 37 && N.rowGap == 8, "panel rows are 36/37/37 pt with 8 pt gaps ")
    check(N.buttonHeight == 36 && N.chipHeight == 24 && N.chipFont == 12 && N.titleSize == 16 && N.cancelSize == 13, "button 36 pt, profile chip 24 pt with 12 pt text, title 16 pt, Cancel 13 pt")
    check(N.illustrationHeight == 43 && N.illustrationTop == 85 && N.headerPadding == 85 - (ChromiumWindowMetrics.inset + 38),
          "the illustration is 43 pt high with its top 85 pt below the window's top")
    check(N.rowFill == 0.08 && N.cancelOpacity == 0.85, "rows are 8% fills; Cancel is 85% (raised from 70% for contrast)")
    check(WorkspaceTheme.rgb(N.disabledButton) != nil && WorkspaceTheme.rgb(N.disabledLabel) != nil, "the disabled Create colours parse")
    if let fill = WorkspaceTheme.rgb(N.disabledButton), let label = WorkspaceTheme.rgb(N.disabledLabel) {
        check(fill.b > fill.r && fill.b > fill.g && label.b > label.r, "disabled Create is an indigo with a lighter indigo label")
    }
    check(N.namePlaceholder == "Space name…" && N.caret == NSColor.systemOrange, "the name field says Space name… with an orange caret")
}

private func flareSettingsMetricTests() {
    typealias S = ChromiumSettingsPane
    check(S.width == 684 && S.standardHeight == 650, "Settings opens at 684x650")
    check(S.minimumSize == NSSize(width: 640, height: 440) && S.windowHeight(available: 2000) == 650 && S.windowHeight(available: 500) == 440,
          "Settings stays resizable down to 640x440 and fits a short screen")
    check(S.tabPitch == 56 && S.tabHeight == 48 && S.tabIcon == 24 && S.tabLabel == 13, "tabs: 56 pt pitch, 48 pt high, 24 pt icon, 13 pt label")
    let packed = CGFloat(S.allCases.count) * S.tabPitch
    check(packed < S.minimumSize.width, "the packed tab row fits the narrowest window")
}

// MARK: Custom themes in the Create a Space panel

@MainActor
private func flareCustomThemeTests() {
    let suite = "flare.custom-theme-tests.\(UUID().uuidString)"
    guard let defaults = UserDefaults(suiteName: suite) else { check(false, "custom themes: a scratch defaults suite opens"); return }
    defer { defaults.removePersistentDomain(forName: suite) }
    let store = ChromiumCustomThemeStore(defaults: defaults)
    let draft = ChromiumNewSpaceDraft(store: store)

    // The designer starts from the current choice and makes the Space's theme custom.
    draft.fields.name = "Studio"
    draft.openCustom()
    check(draft.pickerOpen && draft.fields.theme == .custom(ChromiumNewSpaceTheme.customStart.sanitized()), "custom: Custom opens the designer on the start theme")
    draft.closeCustom()
    draft.choose(.color(.teal))
    draft.openCustom()
    check(draft.fields.theme.theme?.primary == ChromiumNewSpaceTheme.color(.teal).theme?.primary, "custom: the designer starts from the chosen colour")

    // Design: three colours, dark, strong, grain. The window sees it live (rate-limited) and at the commit.
    var shown: [WorkspaceTheme?] = []
    draft.preview = { shown.append($0) }
    guard let picker = draft.picker else { check(false, "custom: the designer exists"); return }
    picker.addColor(); picker.addColor()
    picker.setAppearance(.dark)
    picker.setIntensity(unit: 0.9); picker.setNoise(0.75, commitNow: true)
    guard case .custom(let designed) = draft.fields.theme else { check(false, "custom: the Space's theme stays custom"); return }
    check(designed.points.count == 3 && designed.appearance == .dark && designed.pattern == .grain && abs(designed.textureStrength - 0.75) < 0.001,
          "custom: every edit reaches the draft (colours, appearance, grain)")
    check(abs(designed.intensity - 0.9 * WorkspaceTheme.intensityRange.upperBound) < 0.001, "custom: the wave's intensity reaches the draft")
    check(shown.last.flatMap { $0 } == designed, "custom: the window preview ends on the committed theme")

    // Live updates are spaced; a commit always lands.
    draft.liveInterval = 10
    let before = shown.count
    draft.setCustom(designed, live: true)
    var other = designed; other.intensity = 0.2
    draft.setCustom(other, live: true, now: Date().addingTimeInterval(0.001))
    check(shown.count - before <= 1, "custom: live drag updates are rate limited")
    draft.setCustom(other, live: false)
    check(draft.fields.theme == .custom(other), "custom: a commit is never dropped by the rate limit")
    draft.setCustom(designed, live: false)

    // The request carries the whole theme, and the bridge's decoder gives it back unchanged.
    var fields = draft.fields
    fields.name = "Studio"
    fields.setIcon("🎨")
    guard let action = fields.request(profiles: []), let data = try? JSONEncoder().encode(action),
          let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let theme = object["theme"] as? [String: Any] else {
        check(false, "custom: the request encodes"); return
    }
    check(object["operation"] as? String == "createWorkspace" && object["name"] as? String == "Studio", "custom: the request is one createWorkspace")
    check((theme["points"] as? [[String: Any]])?.count == 3 && theme["appearance"] as? String == "dark" && theme["pattern"] as? String == "grain"
          && theme["finish"] != nil && theme["intensity"] != nil && theme["texture"] != nil, "custom: the request holds every colour stop, appearance, intensity, grain and finish")
    let decoded = try? JSONDecoder().decode(WorkspaceTheme.self, from: JSONSerialization.data(withJSONObject: theme))
    check(decoded == designed.sanitized(), "custom: the encoded theme decodes to the designed theme")

    // Saving: names, duplicates, the limit and deletion.
    check(!store.contains(designed) && draft.saveCustom() == .added && store.themes.map(\.name) == ["Custom 1"], "custom: Save theme keeps the designed theme")
    check(draft.saveCustom() == .duplicate && store.themes.count == 1, "custom: the same theme is not saved twice")
    check(ChromiumCustomThemeStore(defaults: defaults).themes == store.themes, "custom: the saved list survives a restart")
    draft.choose(.color(.red))
    draft.choose(saved: store.themes[0])
    check(draft.fields.theme == .custom(designed.sanitized()), "custom: a saved theme is chosen as custom")
    var list = store.themes
    for index in 1..<(ChromiumCustomThemes.limit + 3) {
        var next = designed; next.intensity = Double(index) * 0.01
        let added = ChromiumCustomThemes.adding(next, to: list)
        list = added.list
        check(added.result == (index < ChromiumCustomThemes.limit ? .added : .full), "custom: theme \(index + 1) is \(index < ChromiumCustomThemes.limit ? "added" : "refused at the limit")")
    }
    check(list.count == ChromiumCustomThemes.limit && Set(list.map(\.name)).count == list.count, "custom: at most 12 themes, each with its own name")
    let removed = ChromiumCustomThemes.removing(list[3].id, from: list)
    check(removed.count == list.count - 1 && ChromiumCustomThemes.nextName(in: removed) == list[3].name, "custom: deleting frees a slot and its name")
    check(ChromiumCustomThemes.decode(Data("not json".utf8)).isEmpty && ChromiumCustomThemes.decode(nil).isEmpty, "custom: unreadable stored bytes give an empty list")
    check(ChromiumCustomThemes.decode(ChromiumCustomThemes.encode(list + list)).count == ChromiumCustomThemes.limit, "custom: a stored list is trimmed to the limit without duplicates")
    draft.pendingDelete = store.themes[0].id
    draft.deleteSaved(store.themes[0].id)
    check(store.themes.isEmpty && draft.pendingDelete == nil && ChromiumCustomThemeStore(defaults: defaults).themes.isEmpty, "custom: deleting a saved theme removes it for good")

    // Escape: the pending delete or the designer first, then the panel; one key press delivered twice does not close both.
    let start = Date()
    draft.openCustom()
    check(draft.escape(now: start) == .collapsedPicker && !draft.pickerOpen, "custom: Escape collapses the designer first")
    check(draft.escape(now: start.addingTimeInterval(0.01)) == .ignored, "custom: a duplicate delivery of the same Escape does nothing")
    check(draft.escape(now: start.addingTimeInterval(0.5)) == .cancelPanel, "custom: the next Escape closes the panel")
    check(draft.fields.theme.isCustom && !draft.fields.isPristine && draft.fields.canCreate, "custom: collapsing the designer keeps the theme, and Create works with a name")
    draft.choose(.none)
    check(draft.fields.theme == .none && !draft.pickerOpen, "custom: App Default clears a custom theme")
}
