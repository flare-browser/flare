import AppKit
import Foundation

private func iconSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

@MainActor
func runFlareIconTests() {
    let resources = URL(fileURLWithPath: "Resources", isDirectory: true)
    let names = ["sunrise": "Flare", "ocean": "FlareOcean", "monochrome": "FlareMonochrome"]
    check(FlareIconStyle.allCases.map(\.rawValue) == ["sunrise", "ocean", "monochrome"], "icons: the saved setting values are unchanged")
    check(FlareIconStyle.allCases.allSatisfy { ChromiumAppIcon.resourceName($0) == names[$0.rawValue] }, "icons: every style maps to its Flare artwork")
    check(AppSettings().iconStyle == .sunrise && ChromiumAppIcon.resourceName(AppSettings().effectiveIconStyle) == "Flare", "icons: the default renders Flare.icns")
    for style in FlareIconStyle.allCases {
        let image = ChromiumAppIcon.image(style, resources: resources)
        check(image != nil && (image?.size.width ?? 0) >= 512, "icons: \(style.rawValue) loads a full-size icon from Resources")
    }
    let files = (try? FileManager.default.contentsOfDirectory(atPath: "Resources").filter { $0.hasSuffix(".icns") }.sorted()) ?? []
    check(files == ["Flare.icns", "FlareMonochrome.icns", "FlareOcean.icns"], "icons: Resources holds only the Flare icons")
    // docs/internal is not part of the public source; check the master artwork only where that folder exists.
    if FileManager.default.fileExists(atPath: "docs/internal") {
        check(FileManager.default.fileExists(atPath: "docs/internal/branding/flare-master.png"), "icons: the master artwork is kept")
    }
    check(!iconSource("App/layout-sources.json").contains("BrandArtwork"), "icons: the icon is shipped artwork, not drawn by code")
    let bridge = iconSource("App/Bridge/LayoutBridge.swift"), panes = iconSource("App/Settings/SettingsPanes.swift")
    check(iconSource("Resources/Info.plist").contains("<key>CFBundleIconFile</key><string>Flare</string>")
          && iconSource("App/CMakeLists.txt").contains("<key>CFBundleIconFile</key><string>Flare</string>"), "icons: the bundle icon is Flare")
    let cmake = iconSource("App/CMakeLists.txt")
    check(cmake.contains("FlareOcean.icns") && cmake.contains("FlareMonochrome.icns"), "icons: the variants are copied into the bundle")
}
