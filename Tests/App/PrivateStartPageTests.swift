import AppKit
import SwiftUI
import Foundation

// The private window's start page, the inline Shortcuts pane, and the find bar's backing. Windowless.

@MainActor
func runPrivateStartPageTests() {
    incognitoStartTests()
    inlineShortcutTests()
    findBarContrastTests()
}

@MainActor private func incognitoStartTests() {
    typealias P = FlareIncognitoStartPage
    check(P.newTabAddress(isPrivate: false) == "chrome://new-tab-page/", "a normal profile keeps Chromium's new tab page")
    let address = P.newTabAddress(isPrivate: true)
    check(address.hasPrefix("data:text/html;charset=utf-8;base64,") && !address.contains("chrome://"), "a private window starts on a Flare-owned data page, never a chrome:// page")
    let payload = String(address.dropFirst("data:text/html;charset=utf-8;base64,".count))
    let html = Data(base64Encoded: payload).flatMap { String(data: $0, encoding: .utf8) }
    check(html == P.html, "the address carries the page")
    check(P.html.contains("<h1>Incognito</h1>") && P.html.contains(P.explanation), "the page says it is Incognito and explains it")
    check(P.html.contains("prefers-color-scheme:dark") && !P.html.contains("http://") && !P.html.contains("https://") && !P.html.contains("<script"), "it follows the appearance, loads nothing and runs nothing")
    if let raw = flareLayoutNewTabAddress(true) { check(String(cString: raw) == address, "the native shell's address is the same"); free(raw) } else { check(false, "the native address exists") }
    if let raw = flareLayoutNewTabAddress(false) { check(String(cString: raw) == "chrome://new-tab-page/", "the native address for a normal window is Chromium's"); free(raw) } else { check(false, "the native address exists") }
}

@MainActor private func inlineShortcutTests() {
    final class Box { var settings = AppSettings() }
    let box = Box()
    let store = ChromiumSettingsModel(load: { box.settings }, save: { box.settings = $0; return nil }, open: { _ in })
    let inline = ChromiumInlineShortcuts(settings: store)
    check(inline.editor.registry === ChromiumShortcuts.registry && inline.editor.overrides.isEmpty, "the pane edits the shared registry from the stored overrides")
    _ = ChromiumShortcutEditor(model: inline.editor).inlineContent
    inline.editor.query = "zzzz-nothing"
    check(inline.editor.query == "zzzz-nothing", "the search text lives in the pane's model")
    let chosen = KeyBinding(key: "j", command: true, option: true, control: true)
    inline.editor.commit(chosen, to: "IDC_NEW_TAB")
    check(box.settings.shortcutOverrides["IDC_NEW_TAB"] == chosen && inline.editor.overrides["IDC_NEW_TAB"] == chosen && inline.editor.problem == nil,
          "a recorded shortcut is saved through the Settings model, the owner of the table")
    let refusing = ChromiumSettingsModel(load: { AppSettings() }, save: { _ in "No." }, open: { _ in })
    let refused = ChromiumInlineShortcuts(settings: refusing)
    refused.editor.commit(chosen, to: "IDC_NEW_TAB")
    check(refused.editor.problem == "No." && refused.editor.overrides.isEmpty, "a refused save shows the owner's reason and keeps the stored table")
    check(ChromiumShortcutsCopy.inlineExtensionsNote.contains("Keyboard Shortcuts window"), "extension shortcuts point at the window that owns them")
}

@MainActor private func findBarContrastTests() {
    typealias C = ChromiumThemeContrast
    for scheme in [ColorScheme.light, .dark] {
        let fill = FindBarInk.surface(scheme)
        let ink = scheme == .dark ? 1.0 : 0.0
        // Worst case: the page behind the translucent fill is pure black or pure white.
        for page in [0.0, 1.0] {
            let backing = fill * FindBarInk.fillOpacity + page * (1 - FindBarInk.fillOpacity)
            let rgb: C.RGB = (backing, backing, backing)
            let background = C.luminance(rgb)
            func ratio(_ alpha: Double) -> Double {
                let mixed = ink * alpha + backing * (1 - alpha)
                return C.ratio(background, C.luminance((mixed, mixed, mixed)))
            }
            check(ratio(FindBarInk.labelAlpha) >= C.textRatio, "\(scheme) find bar: counts and statuses hold 4.5:1 over a \(page == 0 ? "black" : "white") page")
            check(ratio(FindBarInk.hintAlpha) >= C.iconRatio, "\(scheme) find bar: the search glyph holds 3:1 over a \(page == 0 ? "black" : "white") page")
        }
    }
}
