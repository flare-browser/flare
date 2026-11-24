import AppKit
import Foundation
import SwiftUI

// Kit conversions (Translate, Ask on Page, Link Summary, Portrait capture, capture card, Site Style editor, theme picker).
// Windowless: the pure rules they share. Window chrome and first-click were checked by reading only.

@MainActor
func runPanelCaptureTranslateTests() {
    // The active Space's theme is read fresh when a panel opens, not taken from an earlier key window.
    let saved = PanelSpaceTheme.provider
    let first = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#3B82F6")])
    let second = WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#8F61D9")])
    var current: WorkspaceTheme? = first
    PanelSpaceTheme.provider = { current }
    check(PanelSpaceTheme.active() == first, "a panel opening reads the active Space's theme")
    current = second
    check(PanelSpaceTheme.active() == second && PanelSpaceTheme.shared.theme == second, "a later panel reads the Space switched to since")
    check(PanelPalette.current == PanelPalette.accent(for: second), "reading the theme also moves the shared accent to it")
    current = nil
    check(PanelSpaceTheme.active() == nil, "no theme (private window, Monochrome) gives the neutral kit surface")
    PanelSpaceTheme.provider = saved

    // Ask on Page: where an answer came from, in one quiet line.
    check(ChromiumAssistantCopy.source(host: "example.com", url: "https://example.com/a", model: "llama3", truncated: false, limit: 20_000)
          == "example.com · llama3", "an answer's source names the host and the model")
    check(ChromiumAssistantCopy.source(host: nil, url: "file:///tmp/a.html", model: "m", truncated: false, limit: 10) == "file:///tmp/a.html · m",
          "a page without a host is named by its address")
    check(ChromiumAssistantCopy.source(host: "example.com", url: "https://example.com", model: "m", truncated: true, limit: 20_000)
          .hasSuffix(" · first \(20_000.formatted()) characters"), "a page cut to the model's limit says so")

    // Theme picker: its controls draw in the scheme that matches its ink on the previewed theme, not the system's.
    var pale = WorkspaceTheme(primary: "#FFF3B0", secondary: "#FFE98A", intensity: 0.85); pale.appearance = .dark
    var deep = WorkspaceTheme(primary: "#10203A", secondary: "#182848", intensity: 0.85); deep.appearance = .light
    check(ThemePickerMath.inkScheme(pale, systemDark: true) == .light, "a pale theme's picker draws its controls light even in dark mode")
    check(ThemePickerMath.inkScheme(deep, systemDark: false) == .dark, "a deep theme's picker draws its controls dark even in light mode")
    for theme in [pale, deep] {
        for dark in [false, true] {
            check((ThemePickerMath.inkScheme(theme, systemDark: dark) == .dark) == ThemePickerMath.inkIsLight(theme, systemDark: dark),
                  "the picker's control scheme and its glyph ink always agree")
        }
    }
}
