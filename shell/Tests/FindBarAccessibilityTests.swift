import AppKit
import SwiftUI

// Find bar keyboard/accessibility fixes. Source checks for wiring a headless run cannot reach.

private func findBarSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

@MainActor
func runFindBarAccessibilityTests() {
    let find = findBarSource("Sources/App/FindBar.swift")
    check(find.contains("magnifyingglass") && find.contains(".accessibilityHidden(true)"), "the find bar's magnifier is hidden from VoiceOver")
    check(find.contains("Text(\"No matches\")") && find.contains(".accessibilityLabel(\"No matches\")"), "the no-matches status is spoken")
    check(find.contains("Button(\"Done\") { find.close() }.controlSize(.small).frame(minHeight: 28)"), "Done is a 28 pt target")
    check(find.contains("flareFocusRing") && find.contains("focus.wrappedValue == control"), "find bar controls show a focus ring in both apps")
}
