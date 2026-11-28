import AppKit
import SwiftUI

private func pixels(_ view: NSView) -> NSBitmapImageRep? {
    view.layoutSubtreeIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    return bitmap
}

/// Theme designer seam for the Chromium host: the shared draft, editor and renderer under a parent-owned save.
@MainActor
func workspaceAppearanceTests() {
    _ = NSApplication.shared
    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    var model = BrowserModel.fresh()
    let space = model.currentWorkspace
    var saved: [WorkspaceTheme?] = []
    var accept = true
    let store: (WorkspaceTheme?) -> Bool = { theme in
        saved.append(theme)
        guard accept else { return false }
        try? model.setWorkspaceTheme(space.id, to: theme)
        return true
    }

    weak var released: ChromiumWorkspaceThemeWindow?
    autoreleasepool {
        let panel = ChromiumWorkspaceThemePanel.show(workspace: space, parent: parent, save: store)
        check(ChromiumWorkspaceThemePanel.show(workspace: space, parent: parent, save: store) === panel, "one theme designer per Space")
        check(panel.window.isVisible && panel.draft.inherit && space.theme == nil, "an unthemed Space opens on the app default")
        if let bitmap = pixels(panel.window.contentView!) {
            check(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0, "the shared designer renders in the Chromium host")
        } else { check(false, "the shared designer renders in the Chromium host") }
        panel.draft.edit { $0.pattern = .dots }
        check(model.workspace(space.id)?.theme == nil && saved.isEmpty, "edits stay in the draft until Save")
        panel.window.close()
        check(saved.isEmpty && model.workspace(space.id)?.theme == nil, "closing the designer discards the draft")
        check(!panel.saveDraft() && saved.isEmpty, "a closed designer cannot save late")
        released = panel
    }
    check(spin(timeout: 2) { released == nil }, "a closed designer releases its hosted view and the parent's save")

    let failing = ChromiumWorkspaceThemePanel.show(workspace: space, parent: parent, save: store)
    check(failing !== released, "a closed designer is replaced by a fresh draft")
    failing.draft.edit { $0.pattern = .grid }
    accept = false
    check(!failing.saveDraft() && failing.window.isVisible, "a failed save keeps the designer open")
    check(failing.draft.error != nil && failing.draft.theme.pattern == .grid, "a failed save shows why and keeps the edit")
    accept = true
    check(failing.saveDraft() && !failing.window.isVisible, "a successful save closes the designer")
    check(saved.count == 2 && saved.last??.pattern == .grid && model.workspace(space.id)?.theme?.pattern == .grid, "Save hands the draft to the parent once")

    let defaulting = ChromiumWorkspaceThemePanel.show(workspace: model.workspace(space.id)!, parent: parent, save: store)
    check(!defaulting.draft.inherit && defaulting.draft.theme.pattern == .grid, "a themed Space opens on its saved theme")
    defaulting.draft.useAppDefault(true)
    check(defaulting.saveDraft() && saved.last! == nil && model.workspace(space.id)?.theme == nil, "the app default saves as no custom theme")

    let hidden = ChromiumWorkspaceThemePanel.show(workspace: space, parent: parent, monochromeActive: true, save: store)
    hidden.draft.edit { $0.pattern = .waves }
    check(!hidden.saveDraft() && hidden.window.isVisible && hidden.draft.savedWhileMonochrome, "a theme hidden by monochrome is saved with a notice")
    ChromiumWorkspaceThemePanel.closeAll()
    check(!hidden.window.isVisible, "closeAll closes every designer")

    let orphan = ChromiumWorkspaceThemePanel.show(workspace: space, parent: parent, save: store)
    orphan.draft.edit { $0.pattern = .none }
    let before = saved.count
    parent.close()
    check(!orphan.window.isVisible && orphan.isClosed && saved.count == before, "closing the parent cancels its designer")

    var dark = WorkspaceTheme(primary: "#203040", secondary: "#405060", finish: .solid); dark.appearance = .dark
    var light = dark; light.appearance = .light
    let hosted = { (theme: WorkspaceTheme?) -> NSView in
        let view = NSHostingView(rootView: Color.clear.frame(width: 120, height: 80).chromiumWorkspaceBackground(theme))
        view.frame = NSRect(x: 0, y: 0, width: 120, height: 80)
        return view
    }
    let renders = [dark, light, nil].map { pixels(hosted($0))?.colorAt(x: 60, y: 40) }
    check(renders.allSatisfy { ($0?.alphaComponent ?? 0) > 0 }, "the sidebar backdrop paints for themed and plain Spaces")
    check(renders[0] != renders[1], "the backdrop follows the theme's light or dark appearance")
}
