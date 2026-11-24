import AppKit
import SwiftUI

// Find bar and capture card keyboard/accessibility fixes. Source checks for wiring a headless run cannot reach.

private func findBarSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

@MainActor
func runFindBarAccessibilityTests() {
    let find = findBarSource("Sources/App/FindBar.swift")
    check(find.contains("magnifyingglass") && find.contains(".accessibilityHidden(true)"), "the find bar's magnifier is hidden from VoiceOver")
    check(find.contains("Text(\"No matches\")") && find.contains(".accessibilityLabel(\"No matches\")"), "the no-matches status is spoken")
    check(find.contains("Button(\"Done\") { find.close() }.controlSize(.small).frame(minHeight: 28)"), "Done is a 28 pt target")
    check(find.contains("flareFocusRing") && find.contains("focus.wrappedValue == control"), "find bar controls show a focus ring in both apps")

    let card = findBarSource("shell/ChromiumCapture.swift")
    check(card.contains("override var canBecomeKey: Bool { true }"), "the capture card can take key focus")
    check(card.contains("isFullKeyboardAccessEnabled") && card.contains("if takesKeyFocus { created.makeKey() }"), "Full Keyboard Access moves focus onto the card")
    check(card.contains("panel?.isKeyWindow != true"), "the card does not time out while it holds key focus")
    check(card.contains(".keyboardShortcut(.defaultAction)"), "Return copies the capture")
    check(card.contains(".keyboardShortcut(.cancelAction)"), "Escape closes the card")
    check(card.contains(".buttonStyle(PanelIconButtonStyle(strong: true))\n                        .keyboardShortcut(\"c\"") && card.contains(".accessibilityLabel(\"Save capture as a file\")"),
          "Copy and Save have the focus-ring style and spoken labels")
    check(card.contains(".accessibilityLabel(\"Remove from the Media Library\")"), "Remove is labelled")
    check(ChromiumCaptureCard.takesKeyFocus == (ChromiumCaptureCard.staysForAssistiveUse || NSApplication.shared.isFullKeyboardAccessEnabled), "takesKeyFocus is VoiceOver or Full Keyboard Access")
}
