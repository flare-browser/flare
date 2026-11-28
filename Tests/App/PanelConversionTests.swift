import AppKit
import Foundation

// Panel conversions to the themed kit (Profile Settings, Import, Downloads, the neutral no-theme surface and the
// kit switch and slider). Windowless: pure copy, colour and slider rules, and the Delete Profile alert's buttons.

@MainActor
func runPanelConversionTests() {
    // Profile cards.
    check(ChromiumProfileCopy.initial("work") == "W", "a profile card shows its name's first letter, uppercased")
    check(ChromiumProfileCopy.initial("  élan") == "É", "leading spaces are skipped and accents kept")
    check(ChromiumProfileCopy.initial("   ") == "?", "a blank name shows a question mark")
    check(ChromiumProfileCopy.cardDetail(ownSettings: 0) == "Follows Flare", "a profile with no own settings follows Flare")
    check(ChromiumProfileCopy.cardDetail(ownSettings: 1) == "1 own setting", "one own setting is singular")
    check(ChromiumProfileCopy.cardDetail(ownSettings: 3) == "3 own settings", "several own settings are plural")

    // Delete Profile: Cancel is the default button, so Return never deletes.
    check(ChromiumProfileDeleteAlert.buttons.first?.title == "Cancel" && ChromiumProfileDeleteAlert.buttons.first?.keyEquivalent == "\r",
          "Cancel is the first button and answers Return")
    check(ChromiumProfileDeleteAlert.buttons.last?.keyEquivalent == "", "Delete Profile has no key equivalent")
    check(ChromiumProfileDeleteAlert.deleteResponse == .alertSecondButtonReturn, "only the second button deletes")
    let alert = ChromiumProfileDeleteAlert.make(name: "Work")
    check(alert.buttons.count == 2 && alert.buttons[0].title == "Cancel" && alert.buttons[0].keyEquivalent == "\r",
          "the alert's default (Return) button is Cancel")
    check(alert.buttons.count == 2 && alert.buttons[1].keyEquivalent.isEmpty && alert.buttons[1].hasDestructiveAction,
          "the alert's Delete Profile button is destructive and needs a click")
    check(alert.informativeText.contains("“Work”"), "the alert names the profile")

    // Import notices.
    check(ChromiumImportCopy.skipped(0) == nil, "no skipped pages, no notice")
    check(ChromiumImportCopy.skipped(1)?.hasPrefix("1 page can’t") == true, "one skipped page is singular")
    check(ChromiumImportCopy.skipped(4)?.hasPrefix("4 pages can’t") == true, "several skipped pages are plural")

    // Downloads footer: short, and different for a private window.
    let normal = ChromiumDownloadsCopy.footer(isPrivate: false), privately = ChromiumDownloadsCopy.footer(isPrivate: true)
    check(normal != privately && privately.contains("private"), "a private window's footer says so")
    check(normal.count <= 110 && privately.count <= 110, "the Downloads footer stays short")

    // The no-theme surface: calm neutral, not near-black, not pure white, and text reads on it.
    let windowDark = PanelRGB(hex: 0x1E1E1E)
    for dark in [true, false] {
        let surface = ChromiumNeutralSurface.colors(dark: dark)
        check(surface.top.hsb.s < 0.14 && surface.bottom.hsb.s < 0.14, "the neutral surface has no hue to speak of")
        let ink: PanelRGB = dark ? .white : .black
        check(surface.top.contrast(with: ink) >= 7 && surface.bottom.contrast(with: ink) >= 7, "primary text reads at 7:1 on the neutral surface (dark \(dark))")
    }
    let dark = ChromiumNeutralSurface.colors(dark: true)
    check(dark.top.luminance > windowDark.luminance && dark.bottom.luminance > windowDark.luminance, "the dark neutral surface is lighter than the near-black window background")
    let light = ChromiumNeutralSurface.colors(dark: false)
    check(light.top != .white && light.bottom.luminance < PanelRGB.white.luminance, "the light neutral surface is softer than pure white")

    // Kit slider maths.
    let range = 50.0...150.0
    check(PanelKitSliderMath.fraction(100, in: range) == 0.5, "the middle value sits at the middle of the track")
    check(PanelKitSliderMath.fraction(10, in: range) == 0 && PanelKitSliderMath.fraction(400, in: range) == 1, "positions are clamped to the track")
    check(PanelKitSliderMath.fraction(5, in: 5.0...5.0) == 0, "an empty range does not divide by zero")
    check(PanelKitSliderMath.value(at: 0.5, in: range, step: 1) == 100, "the track's middle picks the middle value")
    check(PanelKitSliderMath.value(at: 0.503, in: range, step: 1) == 100, "values snap to the step")
    check(PanelKitSliderMath.value(at: -2, in: range, step: 1) == 50 && PanelKitSliderMath.value(at: 9, in: range, step: 1) == 150, "dragging past the ends stops at them")
    check(PanelKitSliderMath.value(at: .nan, in: range, step: 1) == 50, "a non-finite position picks the lower bound")
    check(PanelKitSliderMath.nudge(100, up: true, in: range, step: 1) == 105, "an arrow key moves a twentieth of the range")
    check(PanelKitSliderMath.nudge(148, up: true, in: range, step: 1) == 150, "an arrow key stops at the top")
    check(PanelKitSliderMath.nudge(52, up: false, in: range, step: 1) == 50, "an arrow key stops at the bottom")
    check(PanelKitSliderMath.nudge(4, up: true, in: 0.0...10.0, step: 2) == 6, "a step larger than a twentieth is used as the nudge")
}
