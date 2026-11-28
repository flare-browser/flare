import AppKit
import SwiftUI
import Foundation

// Light pastel Space themes. Text, icons and accent text are judged on the blended background wash (glow, scrim,
// grain), not on a flat white; and the Library entries (Downloads, Site Styles, Archive) open the one Library window.
// Windowless: nothing is opened. The Library routing lives in NativeShell.mm, so it is checked in source (a text check).

@MainActor
func runPastelThemeLibraryTests() {
    pastelContrastTests()
    pastelAccentTextTests()
    libraryRoutingSourceTests()
    libraryFrameTests()
}

private func libraryFrameTests() {
    // The toolbar band above the content layout area is covered whatever its height, so no glyph is cut along the edge.
    let content = NSRect(x: 0, y: 0, width: 900, height: 700)
    for band: CGFloat in [0, 28, 52, 80] {
        let window = NSRect(x: 0, y: 0, width: 900, height: 700 + band)
        let frame = LibraryGeometry.frame(content: content, window: window)
        check(frame.maxY == window.maxY && frame.minY == content.minY && frame.width == content.width, "the Library covers a \(band)pt toolbar band to the window's top")
    }
}

@MainActor private func pastels() -> [(String, WorkspaceTheme)] {
    let specs: [(String, String, String, Double, SidebarFinish)] = [
        ("pink and mint", "#F8C8DC", "#C8F0D8", 0.6, .glass),
        ("butter", "#FFF3B0", "#FFE08A", 0.9, .solid),
        ("lavender", "#D9C8F5", "#C8D8F8", 0.7, .glass),
        ("peach", "#FFD1B3", "#FFB3B3", 0.8, .solid),
    ]
    return specs.map { name, a, b, intensity, finish in
        var theme = WorkspaceTheme(primary: a, secondary: b, intensity: intensity, finish: finish)
        theme.appearance = .light
        return (name, theme)
    }
}

@MainActor private func pastelContrastTests() {
    typealias C = ChromiumThemeContrast
    for (name, theme) in pastels() {
        // Whatever the system says, a light-appearance pastel is drawn with dark ink that reads on the wash.
        for system in [ColorScheme.light, .dark] {
            let scheme = C.scheme(for: theme, inherited: system)
            check(scheme == .light, "\(name) keeps dark ink (inherited \(system))")
            let scrim = C.scrim(theme, scheme: scheme)
            check(C.rating(theme, scheme: scheme, scrim: scrim).isReadable, "\(name) text and icons read after the scrim")
        }
        // White ink on the same wash is not readable: the rule really measured the pastel, not a default.
        check(!C.rating(theme, scheme: .dark).isReadable, "\(name) fails with white ink, so the check is meaningful")
    }
}

@MainActor private func pastelAccentTextTests() {
    let flat = PanelRGB(0.97, 0.97, 0.97)
    let accents = [PanelRGB(hex: 0x5470D6), PanelRGB(hex: 0x4FA36B), PanelRGB(hex: 0xE0A030), PanelRGB(hex: 0xC060A0)]
    var darker = 0
    for (name, theme) in pastels() {
        let surface = PanelPalette.textSurface(scheme: .light, fallback: flat, theme: theme)
        check(surface.luminance <= flat.luminance + 1e-9, "\(name) text surface is never easier than the flat grey")
        if surface.luminance < flat.luminance - 0.01 { darker += 1 }
        for accent in accents {
            let text = PanelPalette.text(accent, on: surface)
            check(text.contrast(with: surface) >= 4.5, "\(name) accent text reads at 4.5:1 on its wash")
        }
    }
    check(darker > 0, "at least one pastel wash is measurably darker than the flat panel grey")
    check(PanelPalette.textSurface(scheme: .light, fallback: flat, theme: nil) == flat, "no theme keeps the flat surface")
    let dark = PanelPalette.textSurface(scheme: .dark, fallback: PanelRGB(0.17, 0.17, 0.18), theme: pastels()[0].1)
    check(dark.luminance >= PanelRGB(0.17, 0.17, 0.18).luminance, "a dark scheme judges on the lightest sample")
}

private func libraryRoutingSourceTests() {
    guard let source = try? String(contentsOfFile: "App/Host/NativeShell.mm", encoding: .utf8) else {
        check(false, "NativeShell.mm is readable"); return
    }
    for (entry, section) in [("FlareNativeShowArchive", "archive"), ("FlareNativeShowDownloads", "downloads"),
                             ("FlareNativeShowBoosts", "boosts")] {
        check(source.contains("\(entry)(") && source.contains("ShowLibraryFor(") && source.contains("\"\(section)\""),
              "\(entry) opens the Library on \(section)")
    }
    check(source.contains("fromLibrary") && source.contains("ShowDownloadsWindow("),
          "the Library's own rows reach the standalone panels without routing back")
    check(LibrarySection.allCases.map(\.rawValue).contains("downloads") && LibrarySection.allCases.map(\.rawValue).contains("archive"),
          "the section names used by the routing exist")
}
