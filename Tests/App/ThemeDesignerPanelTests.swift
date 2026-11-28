import AppKit
import Foundation
import SwiftUI

// The theme designer in the panel kit and Quick Window following the Space theme. Windowless: the pure rules both
// share (the surface Quick Window paints, the designer's copy and swatches) and the C bridge between them. Window chrome and
// the painted result were checked by reading only.

private func themed(_ hexes: [String], ys: [Double]? = nil, intensity: Double = 0.7, appearance: Appearance = .system,
                    finish: SidebarFinish = .gradient) -> WorkspaceTheme {
    let points = hexes.enumerated().map { ThemeColorPoint(id: UUID(), x: 0.5, y: ys?[$0.offset] ?? Double($0.offset) / 4, hex: $0.element) }
    return WorkspaceTheme(points: points, intensity: intensity, finish: finish, appearance: appearance)
}

@MainActor
func runThemeDesignerPanelTests() {
    _ = NSApplication.shared

    // No theme: nothing to paint, the system's scheme.
    for system in [ColorScheme.light, .dark] {
        let none = PanelThemeSurface.make(theme: nil, system: system)
        check(none.colors.isEmpty && none.tintAlpha == 0 && none.scrim == 0, "Quick Window draws no tint or scrim without a Space theme")
        check(none.dark == (system == .dark), "Quick Window follows the system scheme without a Space theme")
    }

    // The scheme is the one ChromiumThemeContrast picks for the theme, so text and controls read on the tint.
    var pale = themed(["#FFF3B0", "#FFE98A"], intensity: 0.85); pale.appearance = .dark
    var deep = themed(["#10203A", "#182848"], intensity: 0.85); deep.appearance = .light
    for (theme, system) in [(pale, ColorScheme.dark), (deep, .light), (themed(["#3B82F6"]), .light), (themed(["#3B82F6"]), .dark)] {
        let surface = PanelThemeSurface.make(theme: theme, system: system)
        check(surface.dark == (ChromiumThemeContrast.scheme(for: theme, inherited: system) == .dark), "the surface's scheme is the contrast rule's choice")
        check(surface.scrim == ChromiumThemeContrast.scrim(theme, scheme: surface.dark ? .dark : .light), "the surface carries the contrast scrim")
        check((0...ChromiumThemeContrast.maxScrim).contains(surface.scrim), "the scrim stays within the contrast rule's cap")
        check(surface.tintAlpha >= 0.12 && surface.tintAlpha <= 0.5, "the tint stays a quiet wash over the material")
    }
    check(PanelThemeSurface.make(theme: pale, system: .dark).dark == false, "a pale theme flips Quick Window to the light scheme in a dark system")
    var deepDark = deep; deepDark.appearance = .dark
    check(PanelThemeSurface.make(theme: deepDark, system: .light).dark == true, "a deep dark theme draws Quick Window in the dark scheme in a light system")
    check(PanelThemeSurface.make(theme: themed(["#10203A"], intensity: 0.1, appearance: .dark), system: .light).scrim == 0,
          "a theme that already reads needs no scrim")

    // Colours run from the top of the window to the bottom and are at most three.
    let ordered = PanelThemeSurface.make(theme: themed(["#0000FF", "#00FF00", "#FF00FF"], ys: [0.9, 0.1, 0.5]), system: .light)
    check(ordered.colors == [PanelRGB(hex: 0x00FF00), PanelRGB(hex: 0xFF00FF), PanelRGB(hex: 0x0000FF)], "colours are ordered top of the window first")
    let many = (0..<6).map { PanelRGB(Double($0) / 10, 0, 0) }
    check(PanelThemeSurface.pick(many, solid: false) == [many[0], many[3], many[5]], "more than three colours keep the first, a middle and the last")
    check(PanelThemeSurface.pick(many, solid: true) == [many[0]], "the solid finish is the first colour only")
    check(PanelThemeSurface.pick([many[1], many[2]], solid: false) == [many[1], many[2]], "two colours are kept")
    check(PanelThemeSurface.pick([], solid: false).isEmpty, "no colours stay none")
    check(PanelThemeSurface.make(theme: themed(["#3B82F6", "#8F61D9"], finish: .solid), system: .light).colors.count == 1, "a solid theme paints one flat colour")

    // The buffer shared with QuickWindow.mm: fixed length, documented slots.
    let surface = PanelThemeSurface(dark: true, colors: [PanelRGB(0.1, 0.2, 0.3), PanelRGB(0.4, 0.5, 0.6)], tintAlpha: 0.3, scrim: 0.2)
    let buffer = surface.encoded
    check(buffer.count == 16, "the bridge buffer is sixteen doubles")
    check(buffer[0] == 1 && buffer[1] == 2 && buffer[2] == 0.3 && buffer[3] == 0.2, "the buffer carries scheme, count, tint and scrim")
    check(Array(buffer[4...9]) == [0.1, 0.2, 0.3, 0.4, 0.5, 0.6] && buffer[10...].allSatisfy { $0 == 0 }, "colours sit in slots 4 to 9, the rest stay zero")
    let overfull = PanelThemeSurface(dark: false, colors: many, tintAlpha: 0.1, scrim: 0).encoded
    check(overfull[1] == 3 && overfull.count == 16, "an over-long colour list is cut to three in the buffer")

    // The C entry point reads the active Space's theme fresh and refuses a short buffer.
    let savedProvider = PanelSpaceTheme.provider
    var current: WorkspaceTheme? = themed(["#3B82F6", "#8F61D9"], appearance: .dark)
    PanelSpaceTheme.provider = { current }
    var out = [Double](repeating: -1, count: 16)
    check(flarePanelThemeSurfaceCurrent(&out, 16), "the bridge fills a full buffer")
    check(out == PanelThemeSurface.make(theme: current, system: PanelChrome.systemScheme).encoded, "the bridge hands over the active Space's surface")
    current = nil
    check(flarePanelThemeSurfaceCurrent(&out, 16) && out[1] == 0 && out[2] == 0, "a Space with no theme reads back as none")
    var short = [Double](repeating: -1, count: 4)
    check(!flarePanelThemeSurfaceCurrent(&short, 4) && short == [-1, -1, -1, -1], "a short buffer is refused and left alone")
    check(!flarePanelThemeSurfaceCurrent(nil, 16), "a missing buffer is refused")
    PanelSpaceTheme.provider = savedProvider

    // The designer: copy, options and swatches.
    check(ChromiumThemeEditorLayout.percent(0.455) == "46%" && ChromiumThemeEditorLayout.percent(0) == "0%" && ChromiumThemeEditorLayout.percent(1) == "100%",
          "sliders read as whole percentages")
    check(ChromiumThemeEditorLayout.percent(.nan) == "0%" && ChromiumThemeEditorLayout.percent(.infinity) == "0%", "a non-finite slider value reads 0%")
    check(ChromiumThemeEditorLayout.appearanceOptions().map(\.value) == Appearance.allCases, "every appearance is offered, in order")
    check(ChromiumThemeEditorLayout.finishOptions().map(\.value) == SidebarFinish.allCases, "every style is offered, in order")
    check(ChromiumThemeEditorLayout.patternOptions().map(\.value) == ThemePattern.allCases, "every pattern is offered, in order")
    check(ChromiumThemeEditorLayout.patternOptions().map(\.title) == ThemePattern.allCases.map(\.title), "option titles are the models' own")
    for preset in WorkspaceTheme.presets {
        for appearance in Appearance.allCases {
            let swatch = ChromiumThemeEditorLayout.swatch(preset, appearance: appearance)
            check(swatch.appearance == appearance && swatch.finish != .glass, "a swatch takes the draft's appearance and never the glass finish")
            check(swatch.points == preset.theme.points, "a swatch keeps the preset's colours")
        }
    }
    check(ChromiumThemeEditorLayout.cornerRadius == 16, "the designer keeps the picker panel's 16 pt corners")

    // Source ownership, checked only where the sources are readable from the working directory.
    if let little = try? String(contentsOfFile: "App/Host/QuickWindow.mm", encoding: .utf8) {
        check(little.contains("FlarePanelThemeSurfaceCurrent") && little.contains("#import \"PanelThemeBridge.h\""), "Quick Window reads the Space theme through the bridge")
        check(little.contains("windowDidBecomeKey") && little.contains("[self applyTheme]"), "Quick Window re-reads the Space theme when it becomes key")
        check(!little.contains("NSVisualEffectMaterialHUDWindow"), "Quick Window does not use the fixed HUD material")
    }
    if let header = try? String(contentsOfFile: "App/Bridge/PanelThemeBridge.h", encoding: .utf8) {
        check(header.contains("FlarePanelThemeSurfaceLength = 16"), "the header and the encoder agree on the buffer length")
    }
    if let appearance = try? String(contentsOfFile: "App/Spaces/WorkspaceAppearance.swift", encoding: .utf8),
       let start = appearance.range(of: "struct ChromiumThemeEditor: View"), let end = appearance.range(of: "// MARK: Contrast that follows") {
        let editor = String(appearance[start.lowerBound..<end.lowerBound])
        check(editor.contains("panelSpaceThemedRoot()") && !editor.contains("panelRoot("), "the designer draws on the themed kit root, not the system one")
        for legacy in ["PanelHeader(", "PanelSection(", "PanelPickerRow(", "PanelToggleRow(", "PanelButtonStyle(", "IconButton("] {
            check(!editor.contains(legacy), "the designer no longer uses \(legacy)")
        }
    }
}
