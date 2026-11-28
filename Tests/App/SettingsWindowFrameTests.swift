import AppKit
import Foundation
import SwiftUI

// Resizable Settings window, one first-mouse hosting view, readable helper text. Windowless: pure rules.

@MainActor
func runSettingsWindowFrameTests() {
    // Settings frame: remembered, clamped to the minimum size and the screen.
    let screen = NSRect(x: 0, y: 25, width: 1440, height: 875)
    let minimum = ChromiumSettingsPane.minimumSize
    check(ChromiumSettingsFrame.restored(nil, visible: screen) == nil, "no saved frame uses the standard size")
    check(ChromiumSettingsFrame.restored("garbage", visible: screen) == nil, "an unreadable saved frame is ignored")
    check(ChromiumSettingsFrame.restored("{{10, 10}, {0, 0}}", visible: screen) == nil, "an empty saved frame is ignored")
    let kept = NSRect(x: 100, y: 100, width: 900, height: 700)
    check(ChromiumSettingsFrame.restored(NSStringFromRect(kept), visible: screen) == kept, "a frame inside the screen is restored as saved")
    let small = ChromiumSettingsFrame.restored(NSStringFromRect(NSRect(x: 100, y: 100, width: 200, height: 100)), visible: screen)
    check(small?.size == minimum, "a saved frame smaller than the minimum is raised to it")
    let huge = ChromiumSettingsFrame.restored(NSStringFromRect(NSRect(x: 0, y: 0, width: 5000, height: 4000)), visible: screen)
    check(huge.map { $0.width == screen.width && $0.height == screen.height } == true, "a frame larger than the screen is cut to it")
    let off = ChromiumSettingsFrame.restored(NSStringFromRect(NSRect(x: 3000, y: -900, width: 700, height: 600)), visible: screen)
    check(off.map { screen.contains($0) } == true, "a frame saved on a screen that is gone is moved onto the current one")
    check(ChromiumSettingsFrame.restored(NSStringFromRect(kept), visible: .zero) == nil, "no usable screen leaves the frame to the standard size")
    check(ChromiumSettingsPane.tabsClearTrafficLights(width: minimum.width), "the smallest allowed window still clears the traffic lights")

    // Long panes use the room; the others keep the form measure.
    check(ChromiumSettingsPane.profiles.contentMeasure > ChromiumSettingsPane.general.contentMeasure
          && ChromiumSettingsPane.shortcuts.contentMeasure == ChromiumSettingsPane.profiles.contentMeasure,
          "Profiles and Shortcuts get a wider column than the form panes")
    check(ChromiumSettingsPane.allCases.filter { $0 != .profiles && $0 != .shortcuts }.allSatisfy { $0.contentMeasure == ChromiumSettingsPane.formMeasure },
          "every other pane keeps the readable form measure")

    // One first-mouse hosting view.
    let popover = ChromiumFirstMouseHostingView(rootView: Text("x"))
    check(popover.acceptsFirstMouse(for: nil), "the legacy first-mouse name takes the first click")
    check(PanelWindow.hosting(Text("x")).acceptsFirstMouse(for: nil), "panel hosting takes the first click")

    // Helper text: 12 pt and contrast-safe on the kit surfaces.
    check(PanelType.caption == Font.system(size: 12), "caption text is 12 pt")
    func readable(ink: Double, alpha: Double, surface: Double) -> Bool {
        let fg = ink * alpha + surface * (1 - alpha)
        return ChromiumThemeContrast.ratio(ChromiumThemeContrast.luminance((surface, surface, surface)), ChromiumThemeContrast.luminance((fg, fg, fg)))
            >= ChromiumThemeContrast.textRatio
    }
    check(readable(ink: 0, alpha: 0.66, surface: 1) && readable(ink: 1, alpha: 0.68, surface: 0.17), "secondary ink reads at 4.5:1 on light and dark panel surfaces")
    check(!readable(ink: 1, alpha: 0.3, surface: 0.17), "the check does reject low-opacity ink")
}
