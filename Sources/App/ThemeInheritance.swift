import SwiftUI

// Shared by Flare.app and the Chromium build (shell/layout-sources.json): the colors of the built-in themes and the
// theme a Space without its own theme inherits.

extension ChromeTheme {
    var colors: [Color] {
        switch self {
        case .aurora: return [Color(red: 0.52, green: 0.36, blue: 0.92), Color(red: 0.98, green: 0.48, blue: 0.65)]
        case .dusk: return [.indigo, .purple]
        case .ocean: return [.blue, .cyan]
        case .forest: return [.green, .teal]
        case .sunset: return [WorkspaceTheme.color("#9E4A33"), WorkspaceTheme.color("#4F2219")] // Flare ember, toned down: the bright #D4532C glared on launch
        case .graphite: return [.gray, .black]
        }
    }
}

extension AppSettings {
    /// Shared inherited appearance for the app and theme designer. Stored workspace colors are never rewritten.
    func inheritedWorkspaceTheme(for workspace: Workspace) -> WorkspaceTheme {
        if monochromeInterface { return WorkspaceTheme(primary: "#555555", secondary: "#999999", intensity: themeIntensity, finish: .solid) }
        return WorkspaceTheme(primary: useWorkspaceColor ? workspace.color.chromeHex : WorkspaceTheme.hex(chromeTheme.colors[0]),
                              secondary: WorkspaceTheme.hex(chromeTheme.colors[1]), intensity: themeIntensity, finish: sidebarFinish, angle: 45)
    }
}
