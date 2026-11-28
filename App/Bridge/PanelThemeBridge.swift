import AppKit
import SwiftUI

// What a panel built from AppKit views (Quick Window) needs to follow the active Space's theme: the appearance that reads on
// it, a tint made of the theme's colours, and the scrim ChromiumThemeContrast asks for. The decisions are pure and live here;
// the .mm only paints them (App/Bridge/PanelThemeBridge.h describes the buffer).

struct PanelThemeSurface: Equatable {
    static let maxColors = 3

    /// The appearance text and AppKit controls draw in: the one that reads on the theme (the system's without a theme).
    var dark: Bool
    /// Up to `maxColors` theme colours from the top of the window to the bottom; empty without a theme.
    var colors: [PanelRGB]
    /// How strongly the colours tint the panel's material. Kept below the theme's own strength: the panel is a frosted sheet.
    var tintAlpha: Double
    /// Black (dark) or white (light) wash from `ChromiumThemeContrast.scrim`; 0 when the tint already reads.
    var scrim: Double

    static func make(theme: WorkspaceTheme?, system: ColorScheme) -> PanelThemeSurface {
        guard let given = theme else { return PanelThemeSurface(dark: system == .dark, colors: [], tintAlpha: 0, scrim: 0) }
        let theme = given.sanitized()
        let scheme = ChromiumThemeContrast.scheme(for: theme, inherited: system)
        let ordered = theme.points.sorted { $0.y < $1.y }.compactMap { point in
            WorkspaceTheme.rgb(point.hex).map { PanelRGB($0.r, $0.g, $0.b) }
        }
        return PanelThemeSurface(dark: scheme == .dark, colors: pick(ordered, solid: theme.finish == .solid),
                                 tintAlpha: min(0.5, max(0.12, theme.intensity * 0.6)),
                                 scrim: ChromiumThemeContrast.scrim(theme, scheme: scheme))
    }

    /// The first, a middle and the last colour (just the first for the solid finish), so the gradient spans the theme.
    static func pick(_ colors: [PanelRGB], solid: Bool) -> [PanelRGB] {
        guard let first = colors.first else { return [] }
        if solid || colors.count == 1 { return [first] }
        if colors.count == 2 { return colors }
        return [first, colors[colors.count / 2], colors[colors.count - 1]]
    }

    /// The buffer `FlarePanelThemeSurfaceCurrent` fills.
    var encoded: [Double] {
        var out = [Double](repeating: 0, count: 16)
        out[0] = dark ? 1 : 0
        let shown = Array(colors.prefix(Self.maxColors))
        out[1] = Double(shown.count)
        out[2] = tintAlpha
        out[3] = scrim
        for (index, color) in shown.enumerated() { out[4 + index * 3] = color.r; out[5 + index * 3] = color.g; out[6 + index * 3] = color.b }
        return out
    }
}

@_cdecl("FlarePanelThemeSurfaceCurrent")
public func flarePanelThemeSurfaceCurrent(_ out: UnsafeMutablePointer<Double>?, _ length: Int32) -> Bool {
    guard Thread.isMainThread, let out, length >= 16 else { return false }
    MainActor.assumeIsolated {
        let surface = PanelThemeSurface.make(theme: PanelSpaceTheme.active(), system: PanelChrome.systemScheme)
        for (index, value) in surface.encoded.enumerated() { out[index] = value }
    }
    return true
}
