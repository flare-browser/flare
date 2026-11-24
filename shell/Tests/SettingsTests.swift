import AppKit
import Foundation
import SwiftUI

// UI tests. Windowless: never opens Chromium or a window.
// `root` is the run's temporary fixture directory; these tests need no layout bridge.
@MainActor
func runSettingsTests(root: URL) {
    // Pane list and ids.
    check(ChromiumSettingsPane.allCases.map(\.rawValue) == ["account", "general", "profiles", "powerups", "shortcuts", "advanced"],
          "settings panes keep the contract order")
    check(ChromiumSettingsPane.resolve("powerups") == .powerups && ChromiumSettingsPane.resolve("nope") == nil && ChromiumSettingsPane.resolve(nil) == nil,
          "an unknown or missing pane id resolves to nothing so the last pane stays")
    check(Set(ChromiumSettingsPane.allCases.map(\.title)).count == 6 && ChromiumSettingsPane.powerups.title == "Powerups", "pane titles are distinct and keep Flare's Powerups name")
    check(ChromiumSettingsPane.allCases.allSatisfy { !$0.symbol.isEmpty }, "every pane has a symbol")
    check(ChromiumSettingsPane.windowHeight(available: 500) == 440 && ChromiumSettingsPane.windowHeight(available: 2000) == ChromiumSettingsPane.standardHeight
          && ChromiumSettingsPane.windowHeight(available: 100) == ChromiumSettingsPane.minimumSize.height,
          "one window height for every pane, shortened for small screens but never below the minimum")
    check(ChromiumSettingsPane.allCases.map(\.shortcutKey) == ["1", "2", "3", "4", "5", "6"]
          && ChromiumSettingsPane.forShortcut("4") == .powerups && ChromiumSettingsPane.forShortcut("0") == nil && ChromiumSettingsPane.forShortcut("9") == nil && ChromiumSettingsPane.forShortcut("x") == nil,
          "Command-1 through Command-8 map to the panes in order")
    check(!ChromiumScrollFade.hasMore(content: 400, viewport: 500, offset: 0) && ChromiumScrollFade.hasMore(content: 900, viewport: 500, offset: 0)
          && !ChromiumScrollFade.hasMore(content: 900, viewport: 500, offset: 395), "the bottom fade shows only while content continues below")
    check(ChromiumRestorePrompt.confirmed(.alertSecondButtonReturn) && !ChromiumRestorePrompt.confirmed(.alertFirstButtonReturn) && !ChromiumRestorePrompt.confirmed(.cancel),
          "Restore Default Settings resets only on the explicit Restore button, never on the default Cancel")
    check(ChromiumSettingsTiming.nextLaunch.contains("next time Flare starts") && ChromiumSettingsTiming.nextPage.contains("load"), "delayed settings state when they apply")

    // First click: every panel window can be key and its content view takes the first mouse-down.
    let panel = PanelWindow.make(.form)
    let host = PanelWindow.hosting(Text("x"))
    check(panel is PanelNSWindow && panel.canBecomeKey && panel.canBecomeMain, "panel windows can always become key")
    check(host.acceptsFirstMouse(for: nil), "a panel's hosting view accepts the first mouse-down so no click is lost activating the window")

    // Browser engine settings: names are unique, every target is a chrome:// page, the main button opens Chrome Settings.
    let engine = ChromiumEnginePage.allCases
    check(Set(engine.map(\.rawValue)).count == engine.count && Set(engine.map(\.url)).count == engine.count && engine.allSatisfy { $0.url.hasPrefix("chrome://") && !$0.title.isEmpty },
          "engine page names and targets are distinct chrome:// addresses")
    check(ChromiumEnginePage.page(named: "chromeSettings")?.url == "chrome://settings/" && ChromiumEnginePage.page(named: "chromeExtensions")?.url == "chrome://extensions/"
          && ChromiumEnginePage.page(named: "profiles") == nil && !ChromiumEnginePage.rows.contains(.settings) && ChromiumEnginePage.rows.count == engine.count - 1,
          "engine open names map to their pages and never collide with Flare's panel names")

    // Adapter update semantics against a fake owner.
    var owner = AppSettings()
    var refusal: String?
    var saved: [AppSettings] = []
    var opened: [String] = []
    let model = ChromiumSettingsModel(load: { owner }, save: { next in
        if let refusal { return refusal }
        saved.append(next); owner = next.sanitized(); return nil
    }, open: { opened.append($0) })

    model.update { $0.showToolbar = false }
    check(!model.values.showToolbar && !owner.showToolbar && saved.count == 1 && model.error == nil, "an accepted edit saves once and shows the owner's copy")
    model.update { $0.showToolbar = false }
    check(saved.count == 1, "an edit that changes nothing does not save")
    refusal = "Not allowed."
    model.update { $0.showToolbar = true }
    check(!model.values.showToolbar && model.error == "Not allowed." && saved.count == 1, "a refused save leaves values unchanged and sets the error")
    refusal = nil
    model.update { $0.showToolbar = true }
    check(model.values.showToolbar && model.error == nil, "a later accepted edit clears the error")
    model.update { $0.displayName = "  Ada  " }
    check(model.values.displayName == "Ada", "values mirror the owner's sanitized copy")
    owner.reduceMotion = true
    model.reload()
    check(model.values.reduceMotion, "reload picks up changes made elsewhere")
    model.open("profiles")
    check(opened == ["profiles"], "open forwards the panel name")

    // Turn All On/Off keeps the model address, grouping choice and site list.
    model.update { $0.assistantEndpoint = "http://127.0.0.1:9999"; $0.assistantModel = "mini"; $0.tidyByTopic = true; $0.autoLinkSummarySites = ["wikipedia"] }
    model.update { $0.setAllPowerups(false) }
    check(ChromiumPowerupRules.masterTitle(model.values) == "Turn All On" && ChromiumPowerupRules.enabledCount(model.values) == 0, "master row offers Turn All On while nothing is on")
    model.update { $0.setAllPowerups(true) }
    check(model.values.allPowerupsEnabled && ChromiumPowerupRules.masterTitle(model.values) == "Turn All Off", "Turn All On enables every Powerup")
    model.update { $0.setAllPowerups(false) }
    check(!ChromiumPowerupRules.anyEnabled(model.values) && model.values.assistantEndpoint == "http://127.0.0.1:9999" && model.values.assistantModel == "mini"
          && model.values.tidyByTopic && model.values.autoLinkSummarySites == ["wikipedia"], "Turn All Off keeps the model address, grouping choice and site list")
    check(ChromiumPowerupRules.masterSubtitle(model.values) == "No Powerups are on.", "master subtitle with nothing on")
    check(ChromiumPowerupRules.toggling(site: "reddit", on: true, in: ["wikipedia"]) == ["reddit", "wikipedia"], "site toggles keep catalog order")
    check(ChromiumPowerupRules.toggling(site: "bogus", on: true, in: []) == [] && ChromiumPowerupRules.toggling(site: "wikipedia", on: false, in: ["wikipedia"]) == [], "unknown sites are dropped and sites can be removed")

    // Homepage text.
    check(ChromiumSettingsModel.homepageEdit("   ").address == nil && ChromiumSettingsModel.homepageEdit("   ").problem == nil, "an empty start page clears the homepage")
    check(ChromiumSettingsModel.homepageEdit("example.com").address != nil, "a plain host becomes a stored address")
    check(ChromiumSettingsModel.homepageEdit("javascript:alert(1)").problem != nil, "an unusable start page is refused with a message")
    check(model.setHomepage("example.com") == nil && model.values.homepage != nil, "a good start page saves through the owner")

    // Account and summaries.
    check(ChromiumAccountRules.committedName("  ") == "Flare Explorer" && ChromiumAccountRules.committedName(" Ada ") == "Ada", "the display name is trimmed with a default")
    check(!ChromiumAccountRules.canCommit(draft: " Ada ", current: "Ada") && ChromiumAccountRules.canCommit(draft: "Bo", current: "Ada"), "Save Name is enabled only for a different name")
    check(ChromiumIdentityCardController.fileName(for: "Ada/Lovelace: 1").hasSuffix("Ada-Lovelace--1.png"), "the card file name is made safe")
    check(ChromiumLinksSummary.siteSearches([]) == "No site searches" && ChromiumLinksSummary.siteSearches(["A", "B", "C", "D"]) == "4 site searches: A, B, C and more", "site search summaries")
    check(ChromiumLinksSummary.shortcutOverrides(0).contains("default") && ChromiumLinksSummary.shortcutOverrides(2) == "2 shortcuts have been changed.", "shortcut override summaries")
    check(ChromiumIconChoices.styles(monochrome: true) == [.monochrome] && ChromiumIconChoices.styles(monochrome: false) == FlareIconStyle.allCases, "icon choices follow the monochrome interface")
    check(ChromiumAdvancedSummary.zoomChoices(including: 1.33).contains(1.33) && ChromiumAdvancedSummary.assistant(endpoint: " ", model: "") == "No server set · no model", "advanced summaries")

    flareSettingsKitTests()
}

/// Kit conversion: Settings, Shortcuts and Site Search (pure rules only; nothing is drawn).
@MainActor
private func flareSettingsKitTests() {
    // New tabs: one menu over homepage and the start page's content switch.
    var settings = AppSettings()
    settings.homepage = nil
    check(ChromiumNewTabChoice.current(settings) == .startPage, "no address reads as Flare's start page")
    settings.homepage = "https://example.com/"
    check(ChromiumNewTabChoice.current(settings) == .webPage, "a stored address reads as a web page")
    ChromiumNewTabChoice.webPage.apply(to: &settings)
    check(settings.homepage == "https://example.com/", "choosing a web page alone keeps the stored address")
    ChromiumNewTabChoice.startPage.apply(to: &settings)
    check(settings.homepage == nil && ChromiumNewTabChoice.current(settings) == .startPage, "Flare start page drops the address")
    check(Set(ChromiumNewTabChoice.allCases.map(\.title)).count == 2 && !ChromiumNewTabChoice.allCases.map(\.title).contains("Blank page"), "new-tab choices have distinct titles")

    // Tabs sit in the transparent title bar beside the traffic lights.
    check(ChromiumSettingsPane.tabsClearTrafficLights(width: ChromiumSettingsPane.minimumSize.width)
          && ChromiumSettingsPane.tabsClearTrafficLights(width: ChromiumSettingsPane.width), "the centred tab row clears the traffic lights at every allowed width")
    check(!ChromiumSettingsPane.tabsClearTrafficLights(width: 300), "a window narrower than the minimum would put tabs under the traffic lights")

    // Powerups banner: from the Space accent, never red, white text readable.
    let reds: [WorkspaceTheme?] = [nil, WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#E0312B")]), WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#2F9E6B")])]
    for theme in reds {
        let colors = ChromiumPowerupBannerPalette.colors(accent: PanelPalette.accent(for: theme))
        check(colors.count == 2 && colors.allSatisfy { !PanelPalette.isRed($0) && $0.contrast(with: .white) >= 4.5 },
              "the Powerups banner follows the Space accent, is never red and keeps white text at 4.5:1")
    }

    // Shortcuts and Site Search words.
    check(ChromiumSiteSearchCopy.windowTitle != "Settings" && ChromiumSiteSearchCopy.windowTitle != ChromiumSettingsPane.general.title,
          "the Site Search window is not titled Settings")
    check(ChromiumSiteSearchCopy.editorTitle(editing: true) == "Edit site search" && ChromiumSiteSearchCopy.editorTitle(editing: false) == "Add a site search", "site search editor titles")
    check(ChromiumShortcutsCopy.extensionsNote(available: false, hasCommands: false, searching: false)?.contains("patched") == true
          && ChromiumShortcutsCopy.extensionsNote(available: true, hasCommands: false, searching: false) == "No installed extension has commands."
          && ChromiumShortcutsCopy.extensionsNote(available: true, hasCommands: true, searching: false) == nil
          && ChromiumShortcutsCopy.extensionsNote(available: false, hasCommands: false, searching: true) == nil,
          "the Extensions note explains an empty list only when not searching")
}
