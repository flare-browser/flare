import AppKit
import Foundation
import SwiftUI

// UI tests. Windowless: never opens Chromium or a window. Colour math, contrast, palette paging and
// commit-only saving for the compact theme picker.
@MainActor
func runThemePickerTests(root: URL) {
    _ = NSApplication.shared
    func near(_ a: Double, _ b: Double, _ tolerance: Double = 0.02) -> Bool { abs(a - b) <= tolerance }

    // Field position and hex round trip at the centre and the edges.
    let centre = ThemeColorField.position(of: ThemeColorField.hex(atX: 0.5, y: 0.5))
    check(near(centre.x, 0.5) && near(centre.y, 0.5), "picker: the field centre is grey and round-trips to the centre")
    for (x, y) in [(1.0, 0.5), (0.0, 0.5), (0.5, 0.0), (0.5, 1.0)] {
        let back = ThemeColorField.position(of: ThemeColorField.hex(atX: x, y: y))
        check(near(back.x, x) && near(back.y, y), "picker: the field edge (\(x), \(y)) round-trips")
    }
    let outside = ThemePickerMath.clampToDisc(x: 1.4, y: 0.5)
    check(near(outside.x, 1.0) && near(outside.y, 0.5), "picker: a handle dragged past the edge stays on the colour disc")
    let inside = ThemePickerMath.clampToDisc(x: 0.6, y: 0.5)
    check(inside.x == 0.6 && inside.y == 0.5, "picker: a handle inside the disc is not moved")
    let unknown = ThemePickerMath.fieldUnit(CGPoint(x: 10, y: 10), side: 0)
    check(unknown.x == 0.5 && unknown.y == 0.5, "picker: unknown field geometry means the centre, not an edge")

    // Add and remove limits.
    let single = ThemePickerDraft.neutralStart
    check(single.points.count == 1 && !single.canRemovePoint, "picker: the neutral start is one colour that cannot be removed")
    var saves: [WorkspaceTheme?] = []
    var accept = true
    let draft = ThemePickerDraft(theme: nil, inherited: nil, monochromeActive: false, save: { theme in saves.append(theme); return accept })
    check(draft.theme.points.count == 1 && !draft.canRemoveColor && draft.canAddColor && saves.isEmpty, "picker: an unthemed Space opens on one colour and saves nothing")
    draft.addColor(); draft.addColor(); draft.addColor()
    check(draft.theme.points.count == ThemeColorField.maxPickerColors && !draft.canAddColor, "picker: colours stop at the picker limit")
    check(saves.count == 2 && saves.last??.points.count == 3, "picker: each add is one commit, and a refused add saves nothing more")
    draft.removeSelected(); draft.removeSelected(); draft.removeSelected()
    check(draft.theme.points.count == 1 && saves.count == 4, "picker: removing stops at one colour")
    check(draft.theme.point(draft.selected) != nil, "picker: the selection always names an existing colour")

    // A drag is previews plus exactly one save at its end.
    let before = saves.count
    let side: CGFloat = 356
    let start = CGPoint(x: side / 2, y: side / 2)
    for step in 0..<40 { draft.dragField(start: start, location: CGPoint(x: side / 2 + CGFloat(step) * 3, y: side / 2 - CGFloat(step) * 2), side: side) }
    check(saves.count == before && draft.hasUncommittedChange, "picker: dragging a handle previews without saving")
    check(draft.grab != nil, "picker: the dragged handle follows the pointer")
    draft.endField()
    check(saves.count == before + 1 && !draft.hasUncommittedChange && draft.grab == nil, "picker: a drag saves once, at its end")
    draft.endField()
    check(saves.count == before + 1, "picker: a release with nothing changed saves nothing")
    check(ThemeColorField.position(of: draft.theme.points[0].hex).x > 0.5, "picker: the dragged colour moved with the pointer")

    // Taps are one commit each; a refusal keeps the draft, shows why and can be retried.
    let tapBase = saves.count
    draft.setAppearance(.dark)
    draft.setAppearance(.dark)
    check(saves.count == tapBase + 1 && saves.last??.appearance == .dark, "picker: a mode tap saves once and a repeat saves nothing")
    accept = false
    draft.setSelectedColor("#112233")
    check(draft.error != nil && draft.theme.points[0].hex == "#112233" && draft.hasUncommittedChange, "picker: a refused save keeps the draft and shows a reason")
    draft.failureReason = { "Custom reason." }
    draft.setSelectedColor("#223344")
    check(draft.error == "Custom reason.", "picker: the parent's reason is shown")
    accept = true
    check(draft.commit() && draft.error == nil && !draft.hasUncommittedChange, "picker: a retry stores the draft")

    // Monochrome keeps the notice state.
    let mono = ThemePickerDraft(theme: nil, inherited: nil, monochromeActive: true, save: { _ in true })
    mono.setAppearance(.light)
    check(mono.savedWhileMonochrome, "picker: a theme saved while monochrome is flagged")
    mono.preview { $0.appearance = .dark }
    check(!mono.savedWhileMonochrome, "picker: a further edit clears the monochrome flag")

    // Intensity and grain.
    let dials = ThemePickerDraft(theme: WorkspaceTheme(), inherited: nil, monochromeActive: false, save: { _ in true })
    dials.setIntensity(unit: 2)
    check(dials.theme.intensity == WorkspaceTheme.intensityRange.upperBound, "picker: intensity clamps to its range")
    check(near(ThemePickerMath.sliderValue(x: 8, width: 224), 0, 0.0001) && near(ThemePickerMath.sliderValue(x: 216, width: 224), 1, 0.0001), "picker: the wave maps its ends to 0 and 1")
    check(ThemePickerMath.sliderValue(x: .nan, width: 224) == 0 && ThemePickerMath.sliderValue(x: 5, width: 4) == 0, "picker: the wave refuses unknown geometry")
    var noises: [Double] = [0]
    for _ in 0..<5 { dials.stepNoise(); noises.append(dials.noise) }
    check(noises == [0, 0.25, 0.5, 0.75, 1, 0], "picker: the dial steps through its values and wraps to none")
    dials.setNoise(0.01)
    check(dials.theme.pattern == .none && dials.noise == 0, "picker: nearly no grain turns the texture off")
    check(ThemePickerMath.dialValue(start: 0.5, delta: 1000) == 1 && ThemePickerMath.dialValue(start: 0.5, delta: -1000) == 0, "picker: the dial clamps")

    // Handle choice.
    let pair = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0, y: 0, hex: ThemeColorField.hex(atX: 0.9, y: 0.5)),
                                       ThemeColorPoint(id: UUID(), x: 0, y: 0, hex: ThemeColorField.hex(atX: 0.1, y: 0.5))])
    let nearRight = ThemePickerMath.nearestHandle(to: CGPoint(x: 0.9 * side + 5, y: 0.5 * side), in: pair.points, side: side)
    check(nearRight == pair.points[0].id, "picker: a press grabs the nearest handle")
    check(ThemePickerMath.nearestHandle(to: CGPoint(x: 0.5 * side, y: 0.05 * side), in: pair.points, side: side) == nil, "picker: a press away from every handle grabs none")

    // Palette paging.
    check(ThemeSwatches.pages.count == 1 + ThemeColorField.presetPages.count + 1, "picker: neutral, colour and preset pages are all present")
    check(ThemeSwatches.pages.allSatisfy { page in
        switch page {
        case .colors(let list): return list.count == ThemeSwatches.slots && list.allSatisfy { WorkspaceTheme.normalizedHex($0) != nil }
        case .themes(let list): return !list.isEmpty && list.count <= ThemeSwatches.slots
        }
    }, "picker: every page fits the row and holds valid colours")
    check(ThemeSwatches.clamp(-3) == 0 && ThemeSwatches.clamp(99) == ThemeSwatches.pages.count - 1, "picker: paging clamps at both ends")
    check(ThemeSwatches.pages.last == .themes(WorkspaceTheme.presets), "picker: the last page is Flare's theme presets")
    draft.page = 99
    check(ThemeSwatches.clamp(draft.page) == ThemeSwatches.pages.count - 1, "picker: a stale page index is clamped when shown")
    let presetDraft = ThemePickerDraft(theme: nil, inherited: nil, monochromeActive: false, save: { _ in true })
    presetDraft.setAppearance(.light)
    let count = presetDraft.saveCount
    presetDraft.apply(preset: WorkspaceTheme.presets[1])
    check(presetDraft.saveCount == count + 1 && presetDraft.theme.appearance == .light && presetDraft.theme.points.count == WorkspaceTheme.presets[1].theme.points.count,
          "picker: a preset applies in one commit and keeps the chosen appearance")
    check(presetDraft.theme.point(presetDraft.selected) != nil, "picker: a preset leaves a valid selection")

    // Contrast follows the theme, not the system appearance.
    check(near(ThemePickerMath.luminance("#FFFFFF") ?? -1, 1, 0.001) && near(ThemePickerMath.luminance("#000000") ?? -1, 0, 0.001), "picker: luminance spans black to white")
    check(ThemePickerMath.luminance("nope") == nil, "picker: a bad colour has no luminance")
    check(near(ThemePickerMath.contrast(1, 0), 21, 0.001), "picker: black on white is 21 to 1")
    var pale = WorkspaceTheme(primary: "#FFF3B0", secondary: "#FFE98A", intensity: 0.85); pale.appearance = .dark
    var deep = WorkspaceTheme(primary: "#10203A", secondary: "#182848", intensity: 0.85); deep.appearance = .light
    check(!ThemePickerMath.inkIsLight(pale, systemDark: true), "picker: a pale theme gets dark glyphs even in a dark appearance")
    check(ThemePickerMath.inkIsLight(deep, systemDark: false), "picker: a deep theme gets light glyphs even in a light appearance")
    var plain = WorkspaceTheme(primary: "#808080", secondary: "#808080", intensity: 0); plain.appearance = .system
    check(ThemePickerMath.inkIsLight(plain, systemDark: true) && !ThemePickerMath.inkIsLight(plain, systemDark: false), "picker: the automatic appearance follows the system's base")
    check(ThemePickerMath.waveOffset(at: 15, value: 1) != ThemePickerMath.waveOffset(at: 15, value: 0), "picker: the wave grows with intensity")

    // The picker renders on its theme's surface.
    let view = NSHostingView(rootView: ThemeColorPicker(draft: draft, advanced: {}))
    view.frame = NSRect(x: 0, y: 0, width: ThemeColorPicker.width, height: max(view.fittingSize.height, 300))
    view.layoutSubtreeIfNeeded()
    if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
        view.cacheDisplay(in: view.bounds, to: bitmap)
        check(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0 && view.fittingSize.width == ThemeColorPicker.width, "picker: renders at its fixed width")
    } else { check(false, "picker: renders at its fixed width") }
}

nonisolated(unsafe) private var previewSends = 0

/// Live theme preview while the theme panel is open: the throttle, the per-window override and the panel's hook.
@MainActor
func runThemeLivePreviewTests() {
    _ = NSApplication.shared
    let red = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#FF0000")], intensity: WorkspaceTheme.defaultIntensity, finish: .gradient)
    let blue = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#0000FF")], intensity: WorkspaceTheme.defaultIntensity, finish: .gradient)
    let green = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#00FF00")], intensity: WorkspaceTheme.defaultIntensity, finish: .gradient)

    // Throttle: the first value lands at once, values inside the interval wait, the last one always lands.
    var delivered: [WorkspaceTheme?] = []
    var deferred: [() -> Void] = []
    var clock = Date(timeIntervalSince1970: 1000)
    let live = ChromiumThemeLivePreview(interval: 1.0 / 30) { delivered.append($0) }
    live.now = { clock }
    live.schedule = { _, body in deferred.append(body) }
    live.offer(red)
    check(delivered == [red], "live preview: the first change is drawn at once")
    clock += 0.01; live.offer(blue)
    clock += 0.01; live.offer(green)
    check(delivered == [red] && deferred.count == 1, "live preview: changes inside 1/30 s wait, with one deferred delivery")
    clock += 0.02; deferred.removeFirst()()
    check(delivered == [red, green], "live preview: the last waiting change lands when the interval ends (the drag's end is never lost)")
    clock += 0.1; live.offer(blue)
    check(delivered.last == blue, "live preview: a change after the interval is drawn at once")
    clock += 0.001; live.offer(red); live.flush(green)
    check(delivered.last == green && deferred.count == 1, "live preview: a commit is drawn at once")
    deferred.removeFirst()()
    check(delivered.last == green, "live preview: a flush drops the waiting value")
    live.offer(red); live.stop(); deferred.forEach { $0() }; live.offer(blue); live.flush(blue)
    check(delivered.last == green, "live preview: nothing is drawn after the panel stopped it")

    // Override rule: only the previewed Space in this window; clear goes back to the saved theme.
    let space = UUID(), other = UUID()
    var override = ChromiumThemePreviewRule.apply(.show(red), workspace: space, to: nil, fallback: blue)
    check(ChromiumThemePreviewRule.drawn(saved: blue, shown: space, preview: override) == red, "preview: the edited theme is drawn for its Space")
    check(ChromiumThemePreviewRule.drawn(saved: green, shown: other, preview: override) == green, "preview: another Space draws its saved theme")
    override = ChromiumThemePreviewRule.apply(.show(nil), workspace: space, to: override, fallback: green)
    check(override?.fallback == blue && ChromiumThemePreviewRule.drawn(saved: blue, shown: space, preview: override) == blue, "preview: the app default keeps what the Space drew when the preview began")
    check(ChromiumThemePreviewRule.apply(.clear, workspace: other, to: override) == override, "preview: clearing another Space leaves this one")
    override = ChromiumThemePreviewRule.apply(.clear, workspace: space, to: override)
    check(override == nil && ChromiumThemePreviewRule.drawn(saved: blue, shown: space, preview: override) == blue, "preview: clearing goes back to the saved theme")

    // Sidebar model: the preview changes the drawn theme without a send, and clears.
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in previewSends += 1 })
    model.applyThemePreview(.show(red), workspace: space)
    check(model.themePreview?.theme == red && previewSends == 0, "preview: the window's override is set without sending anything")
    model.applyThemePreview(.clear, workspace: space)
    check(model.themePreview == nil, "preview: the override clears")

    // Panel hook: the panel reports changes, never saves for them, and clears when it closes.
    let parent = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    parent.isReleasedWhenClosed = false
    var browser = BrowserModel.fresh()
    let workspace = browser.currentWorkspace
    var saves: [WorkspaceTheme?] = []
    var changes: [ChromiumThemePreviewChange] = []
    let panel = ChromiumWorkspaceThemePanel.show(workspace: workspace, parent: parent, save: { theme in saves.append(theme); try? browser.setWorkspaceTheme(workspace.id, to: theme); return true },
                                                 preview: { changes.append($0) })
    panel.draft.edit { $0.pattern = .dots }
    check(saves.isEmpty, "preview: editing in the panel saves nothing")
    check(panel.saveDraft() && saves.count == 1, "preview: Save is the one commit")
    if case .show(let theme)? = changes.dropLast().last { check(theme?.pattern == .dots, "preview: the committed theme is drawn at once") } else { check(false, "preview: the committed theme is drawn at once") }
    check(!panel.window.isVisible && changes.last == .clear, "preview: closing the panel clears the override")
    let reopened = ChromiumWorkspaceThemePanel.show(workspace: workspace, parent: parent, save: { _ in true }, preview: { changes.append($0) })
    let count = changes.count
    parent.close()
    check(!reopened.window.isVisible && changes.count == count + 1 && changes.last == .clear, "preview: closing the browser window closes the panel and clears its override")
}
