import Foundation

@MainActor
func runMonochromeTests(root: URL) {
    let defaults = AppSettings()
    check(!defaults.monochromeInterface && defaults.effectiveIconStyle == .sunrise, "new sessions use the warm color direction")
    let old = Data(#"{"version":1,"chromeTheme":"sunset","iconStyle":"sunrise","themeIntensity":0.7}"#.utf8)
    var restored = try! FlareJSON.decoder().decode(AppSettings.self, from: old)
    check(!restored.monochromeInterface && restored.effectiveIconStyle == .sunrise, "missing monochrome setting uses the current color default")
    check(restored.chromeTheme == .sunset && restored.iconStyle == .sunrise && restored.themeIntensity == 0.7, "monochrome preserves original custom preferences")
    let explicit = try! FlareJSON.decoder().decode(AppSettings.self, from: Data(#"{"version":1,"monochromeInterface":true}"#.utf8))
    check(explicit.monochromeInterface && explicit.effectiveIconStyle == .monochrome, "explicit monochrome preference remains available")
    restored.monochromeInterface = false
    check(restored.effectiveIconStyle == .sunrise, "explicit opt-in restores saved icon choice")
    restored.identityCardDesign = 4
    let store = SettingsStore(directory: freshDirectory(root, "mono-settings"))
    try! store.save(restored)
    check(store.load() == .loaded(restored), "custom theme opt-in and card design survive relaunch")
    restored.identityCardDesign = 999
    check(restored.sanitized().identityCardDesign == 5, "card design selection stays within supported variants")
    var model = BrowserModel.fresh()
    let ws = try! model.addWorkspace(name: "Research", icon: "🪐", color: .purple)
    check(model.workspace(ws)?.plainBadge == "R" && model.workspace(ws)?.icon == "🪐", "chrome hides legacy emoji without deleting icon data")
    try! model.updateWorkspace(ws, name: "Research", icon: "X", color: .purple)
    check(model.workspace(ws)?.plainBadge == "X", "custom letter remains usable as a neutral icon")
    try! model.updateWorkspace(ws, name: "🎓 Learning", icon: nil, color: .purple)
    check(model.workspace(ws)?.plainBadge == "L", "workspace name beginning with emoji still gets a neutral initial")
}
