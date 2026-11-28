import AppKit
import SwiftUI

// Sidebar and tabs UX fixes. Windowless: the pure rules the fixes
// moved to their owners, plus source checks for wiring a headless run cannot reach (focus, Escape, tooltips).

private func sidebarTabsSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }
private func sidebarTabsCount(_ needle: String, in text: String) -> Int { text.components(separatedBy: needle).count - 1 }

@MainActor
func runSidebarTabsUXTests() {
    sidebarTabsMonogramTests()
    sidebarTabsPickerKeyboardTests()
    sidebarTabsSidebarRuleTests()
    sidebarTabsNewSpaceTests()
    sidebarTabsWiringTests()
}

private func sidebarTabsMonogramTests() {
    // the letter monogram is an opaque fill that carries its white letter at 4.5:1 for every hue.
    var worst = Double.infinity
    for degree in 0..<360 {
        let fill = PanelPalette.monogramFill(hue: Double(degree) / 360)
        worst = min(worst, fill.contrast(with: .white))
    }
    check(worst >= ChromiumThemeContrast.textRatio - 0.001, "every monogram hue reads white at \(ChromiumThemeContrast.textRatio):1 (worst \(worst))")
    let appearance = sidebarTabsSource("Sources/UI/SidebarAppearance.swift")
    check(appearance.contains("PanelPalette.monogramFill") && !appearance.contains("saturation:0.45,brightness:0.62"), "the monogram takes its fill from the contrast owner")
}

private func sidebarTabsPickerKeyboardTests() {
    typealias M = ThemePickerMath
    // keyboard steps stay within range and land on valid colours.
    check(M.nudge(0.98, up: true, step: 0.05) == 1 && M.nudge(0.02, up: false, step: 0.05) == 0, "a key step stops at the ends")
    check(abs(M.nudge(0.5, up: true, step: 0.25) - 0.75) < 1e-9 && abs(M.nudge(0.5, up: false, step: 0.25) - 0.25) < 1e-9, "a key step moves by its size")
    check(M.nudge(.nan, up: true, step: 0.25) == 0.25, "an unknown value steps from zero")
    let start = "#3B82F6"
    let right = M.nudgedHex(start, dx: M.handleKeyStep, dy: 0), up = M.nudgedHex(start, dx: 0, dy: -M.handleKeyStep)
    check(right != start && up != start && right != up, "arrow keys move a handle to different colours")
    check([right, up, M.nudgedHex(start, dx: 5, dy: -5)].allSatisfy { WorkspaceTheme.rgb($0) != nil }, "a moved handle is always a valid colour, even pushed far out")
    // the swatch page arrows are at least 24 pt wide in both layouts.
    check(M.arrowWidth(compact: true) >= 24 && M.arrowWidth(compact: false) >= 24, "the page arrows meet the 24 pt target")
    let picker = sidebarTabsSource("App/Spaces/ThemeColorPicker.swift")
    check(sidebarTabsCount(".onMoveCommand", in: picker) >= 3 && sidebarTabsCount(".focusable()", in: picker) >= 3, "the colour handle, the wave and the dial take keyboard focus and arrow keys")
    check(sidebarTabsCount(".flareFocusRing", in: picker) >= 3, "the keyboard controls draw the shared ring")
    check(sidebarTabsSource("App/Spaces/NewSpacePanel.swift").contains(".onDeleteCommand"), "a saved theme can be deleted from the keyboard")
}

@MainActor
private func sidebarTabsSidebarRuleTests() {
    typealias D = ChromiumTodayDivider
    // the divider's two states never stack to an unreadable alpha, and the labels are what is drawn.
    check(D.idleOpacity * D.disabledOpacity >= 0.4, "a disabled Tidy at rest keeps an effective alpha of at least 0.4")
    let tidy = D.Plan(tidy: .tidy, canTidy: true, canClear: true), undo = D.Plan(tidy: .undo, canTidy: true, canClear: false)
    check(D.tidyLabel(tidy) == "Tidy" && D.tidyLabel(undo) == "Undo" && D.clearLabel == "Clear Today", "the labels are the visible words")
    let view = sidebarTabsSource("App/Sidebar/SidebarView.swift")
    check(!view.contains("title == \"Clear\" ?") && view.contains(".accessibilityLabel(title).accessibilityHint(help)"), "Clear Today no longer announces as Undo Tidy")
    check(ChromiumWindowMetrics.minTarget >= 24, "the minimum sidebar target is 24 pt")
    // an unavailable row says so.
    check(ChromiumUnavailableRow.opacity < 1 && ChromiumUnavailableRow.value == "Unavailable", "an unavailable row dims and announces itself")
    check(ChromiumUnavailableRow.help(title: "Notes") == "Notes is not available here" && !ChromiumUnavailableRow.help(title: "").isEmpty, "its tooltip gives the reason")
    // an empty Space explains itself.
    check(ChromiumEmptySpace.shows(pinned: 0, tabs: 0, extra: 0) && !ChromiumEmptySpace.shows(pinned: 1, tabs: 0, extra: 0)
          && !ChromiumEmptySpace.shows(pinned: 0, tabs: 2, extra: 0) && !ChromiumEmptySpace.shows(pinned: 0, tabs: 0, extra: 1), "the empty hint shows only for a Space with nothing in it")
    // a tinted dot has an outline, an untinted one (already the label colour) none.
    for scheme in [ColorScheme.light, .dark] {
        check(ChromiumSpaceStripRule.dotOutline(scheme, tinted: true) > FlareChrome.hairline(scheme) && ChromiumSpaceStripRule.dotOutline(scheme, tinted: false) == 0, "tinted Space dots are outlined (\(scheme))")
    }
    // the spring ring takes the target Space's colour, not the shown Space's.
    check(ChromiumSpaceSpringRing.accent(tint: "#0057FF") != ChromiumSpaceSpringRing.accent(tint: "#00A86B"), "the spring ring follows the target Space's tint")
    check(ChromiumSpaceSpringRing.accent(tint: nil) == PanelPalette.fallback.color, "a Space with no tint gets the calm blue, not the shown Space's accent")
    // drop indicators use the Space accent, never the system tint.
    check(!view.contains("strokeBorder(.tint") && !view.contains("fill(.tint)"), "no drop indicator uses the system tint")
    // one address copy, one name for Page Tools, one spelling of Esc.
    check(view.contains("ChromiumAddressDisplay.placeholder") && !view.contains("Search or Enter URL"), "the command bar and the page bar share the address placeholder")
    let address = sidebarTabsSource("App/Sidebar/SidebarAddressBar.swift")
    check(!address.contains("Extensions and page tools") && address.contains(".help(\"Page Tools\")"), "Page Tools has one name")
    check(view.contains("Text(\"Esc\")") && !view.contains("Text(\"esc\")"), "the dismiss chip uses the Esc spelling")
    // the resize handle is wider than before and is centred on the edge.
    check(ChromiumWindowMetrics.resizeHitWidth == 12 && ChromiumWindowMetrics.resizeHitInside < 13, "the resize handle is 12 pt wide with only its inner half over the sidebar, clear of the close button")
    check(ChromiumWindowMetrics.resizeKeyStep > 0 && view.contains(".accessibilityAdjustableAction { direction in model.send(.setSidebarWidth"), "the resize handle resizes through its accessibility adjustable action (no focus plate)")
}

private func sidebarTabsNewSpaceTests() {
    typealias N = ChromiumNewSpaceMetrics
    // targets and the Cancel contrast.
    check(N.target >= 24 && N.cancelOpacity >= 0.85, "New Space controls are at least 24 pt and Cancel is not faint")
    // the spoken colour name uses the same noun as the visible copy.
    check(ChromiumNewSpaceCopy.colorLabel("blue") == "Color: Blue" && ChromiumNewSpaceCopy.colorLabel(nil) == "App default theme", "colour dots announce as Color: Name")
    let panel = sidebarTabsSource("App/Spaces/NewSpacePanel.swift")
    check(!panel.contains(" colour\")"), "no 'colour' accessibility label remains")
    // the delete hint is readable text.
    check(panel.contains("Press and hold a theme to delete it.\").font(.system(size: 11)).foregroundStyle(.secondary)"), "the delete hint is 11 pt secondary text")
    // both scroll views fade at the edges.
    check(sidebarTabsCount(".sidebarScrollEdges", in: panel) >= 2, "the New Space scroll views fade at their ends")
    // the rows that were inert have the ring.
    check(sidebarTabsCount(".flareFocusRing", in: panel) >= 8, "Cancel, Use Letter, the dots, the icon choices and the theme row draw the ring")
}

@MainActor
private func sidebarTabsWiringTests() {
    let view = sidebarTabsSource("App/Sidebar/SidebarView.swift")
    // Escape leaves the name editor; both routes share one cancel that only closes it.
    let model = ChromiumSidebarModel(context: NSObject(), action: { _, _ in })
    model.nameEditorOpen = true
    model.workspaceName = "Half typed"
    model.cancelNameEdit()
    check(!model.nameEditorOpen, "cancelling the name editor closes it")
    check(view.contains(".onExitCommand { model.cancelNameEdit() }"), "Escape in the name field cancels the editor")
    // the problem banner's dismiss is a named 28 pt control.
    check(view.contains(".help(\"Dismiss\").accessibilityLabel(\"Dismiss message\")"), "the problem banner's dismiss is labelled")
    // navigation buttons dim when disabled, show the ring and animate the Stop/Reload swap.
    check(sidebarTabsCount("enabled:navigable", in: view) >= 8, "the top row and the page bar pass the disabled state to the buttons")
    check(sidebarTabsCount(".animation(FlareMotion.hover(reduced),value:loading)", in: view) >= 2, "Stop/Reload swaps through a bound animation")
    // the command row follows either Reduce Motion source.
    check(view.contains("private var reduced: Bool { appReduced || systemReduced }"), "the command row honours system Reduce Motion")
    // a Space preview is not interactive.
    check(view.contains(".allowsHitTesting(false).accessibilityHidden(true)"), "the Space preview's controls are inert")
    // names truncate.
    check(sidebarTabsCount("lineLimit(1).truncationMode(.tail)", in: view) >= 4, "Space, preview and folder names truncate")
    // the loading line takes the Space accent.
    check(view.contains("ChromiumLoadingLine(accent:model.spaceAccent)"), "the page bar's loading line uses the Space accent")
    // the loading line's sweep ends with the line: a repeatForever transaction outlived it and re-rendered the idle sidebar every frame.
    check(view.contains("TimelineView(.animation(minimumInterval: 1.0 / 60, paused: reduced))") && !view.contains("repeatForever"),
          "the loading line animates from a timeline that stops when the line is removed")
    // no empty tooltip, and a disabled delete says why.
    check(view.contains(".help(folder.name)") && view.contains("ChromiumSpaceDeletion.lastSpaceNotice : "), "folder tooltips are never empty and Delete Space explains itself")
    // the mini player's controls are 28 pt; the immersive button eases its opacity.
    check(view.contains("PanelKitMetric.control, height: PanelKitMetric.control"), "the mini player's controls are 28 pt")
    check(view.contains(".animation(FlareMotion.hover(reduced),value:hover.on)\n        .help(\"Show Sidebar\")"), "the immersive button's opacity animates")
    // the inline completion lives in the field itself, selected after the typed text (no overlay that hides the prefix).
    check(!view.contains("ChromiumCommandGhost") && view.contains("completion: completion.suffix"), "the inline completion is drawn by the field, not an overlay")
}
