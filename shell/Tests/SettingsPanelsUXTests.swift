import AppKit
import SwiftUI

// Settings and panels UX fixes. Windowless: the pure rules the fixes
// moved to their owners (confirmations, disabled-control reasons, tab-row placement) and source checks for wiring a headless
// run cannot reach (focus rings, motion tokens, key handling).

private func settingsPanelsSource(_ path: String) -> String { (try? String(contentsOfFile: path, encoding: .utf8)) ?? "" }

@MainActor
func runSettingsPanelsUXTests() {
    settingsPanelsSettingsWindowTests()
    settingsPanelsConfirmationTests()
    settingsPanelsReasonTests()
    settingsPanelsControlTests()
    settingsPanelsWiringTests()
}

@MainActor private func settingsPanelsSettingsWindowTests() {
    // one space between the title and its shortcut.
    for pane in ChromiumSettingsPane.allCases {
        let tip = ChromiumSettingsPane.tooltip(pane)
        check(tip == "\(pane.title) ⌘\(pane.shortcutKey)" && !tip.contains("  "), "\(pane.title) tab tooltip has a single space")
    }
    // the tab bar places the row with the same rule the predicate states, so it never starts under the traffic lights.
    var clear = true
    for width in stride(from: ChromiumSettingsPane.minimumSize.width, through: 1200, by: 20) {
        clear = clear && ChromiumSettingsPane.tabRowLeading(width: width) >= ChromiumSettingsPane.trafficLightsEnd
    }
    check(clear, "the tab row starts right of the traffic lights at every allowed width")
    check(ChromiumSettingsPane.tabRowLeading(width: 400) == ChromiumSettingsPane.trafficLightsEnd, "a window too narrow to centre the row pins it to the traffic lights' edge")
    let wide = ChromiumSettingsPane.width
    check(abs(ChromiumSettingsPane.tabRowLeading(width: wide) - (wide - ChromiumSettingsPane.tabRowWidth) / 2) < 0.001, "at the standard width the row is centred")
}

@MainActor private func settingsPanelsConfirmationTests() {
    let confirmation = PanelConfirmation(title: "Delete?", message: "Gone.", confirmTitle: "Delete")
    let alert = confirmation.makeAlert()
    check(alert.buttons.map(\.title) == ["Cancel", "Delete"], "a confirmation offers Cancel then the action")
    check(alert.buttons[0].keyEquivalent == "\r" && alert.buttons[1].keyEquivalent.isEmpty, "Return is Cancel; the destructive button has no key equivalent")
    check(alert.buttons[1].hasDestructiveAction && !alert.buttons[0].hasDestructiveAction, "only the action is destructive")
    check(!PanelConfirmation.confirmed(.alertFirstButtonReturn) && PanelConfirmation.confirmed(.alertSecondButtonReturn) && !PanelConfirmation.confirmed(.cancel),
          "only a click on the action confirms (Cancel and Escape do not)")
    // every destructive action asks.
    check(ChromiumShortcutsCopy.restoreMessage(count: 1).contains("1 custom shortcut") && ChromiumShortcutsCopy.restoreMessage(count: 3).contains("3 custom shortcuts"), "the restore message counts the overrides")
    check(ChromiumSiteSearchCopy.deleteTitle("Docs") == "Delete “Docs”?", "deleting a site search names it")
    check(ChromiumSiteSettingsCopy.forgetConfirmation(host: "example.com").message.hasPrefix("example.com"), "Forget names the site")
    check(ChromiumSiteSettingsCopy.forgetConfirmation(host: nil).message.hasPrefix("This site"), "Forget without a host says this site")
    check(ChromiumProfileCopy.resetMessage(name: "Work", count: 2).contains("2 own settings"), "resetting a profile counts what it drops")
    let boost = ChromiumBoostCopy.deleteConfirmation(ChromiumBoostInfo(Boost(id: UUID(), name: "Dark", origin: "example.com", css: "body{}", enabled: true, js: "1", runsScript: false)))
    check(boost.title == "Delete “Dark”?" && boost.message.contains("JavaScript") && boost.confirmTitle == "Delete Site Style", "deleting a Site Style names it and its script")

    // a reset the owner refuses is not a success.
    let sites = SitePreferencesModel(store: nil)
    let url = URL(string: "https://example.com/")
    sites.update(for: url) { $0.camera = .block }
    let resetSaved = sites.reset(for: url), resetUnusable = sites.reset(for: nil)
    check(resetSaved, "resetting a saved site reports success")
    check(!resetUnusable, "resetting without a usable origin reports failure")
}

@MainActor private func settingsPanelsReasonTests() {
    // a dependent control says what to turn on.
    var settings = AppSettings()
    settings.linkSummaries = false
    check(ChromiumPowerupRules.dependentSubtitle("Own line.", requires: .linkPreviews, in: settings) == "Turn on “Link Previews” to use this. Own line.", "a disabled refinement names its Powerup and keeps its own line")
    check(ChromiumPowerupRules.dependentSubtitle(nil, requires: .linkPreviews, in: settings) == "Turn on “Link Previews” to use this.", "a disabled refinement without its own line shows the reason alone")
    settings.linkSummaries = true
    check(ChromiumPowerupRules.dependentSubtitle("Own line.", requires: .linkPreviews, in: settings) == "Own line.", "an available refinement keeps its own line")
    // Set applies only to a valid, changed draft; a refusal is shown as a problem.
    check(ChromiumLocalModelRules.canSet(ChromiumAssistantRules.model("llama3.2"), committed: "llama3.2") == false, "Set is off while the draft equals the stored value")
    check(ChromiumLocalModelRules.canSet(ChromiumAssistantRules.model("qwen2.5:3b"), committed: "llama3.2"), "Set is on for a changed valid model")
    check(ChromiumLocalModelRules.canSet(ChromiumAssistantRules.model("  "), committed: "llama3.2") == false, "Set is off for an empty model")
    check(ChromiumLocalModelRules.problem(ChromiumAssistantRules.model("")) != nil, "an empty model name is a problem")
    check(ChromiumLocalModelRules.problem(ChromiumAssistantRules.endpoint("http://example.com:11434")) != nil, "a non-loopback endpoint is a problem")
    check(ChromiumLocalModelRules.problem(ChromiumAssistantRules.endpoint("http://127.0.0.1:11434")) == nil, "a loopback endpoint is not")
    // Import says what is missing.
    func blocker(_ preview: Bool, loading: Bool = false, reported: Bool = false, spaces: Bool = true, empty: Bool = false) -> String? {
        ChromiumImportCopy.importBlocker(hasPreview: preview, loading: loading, reported: reported, includeSpaces: spaces, spacesEmpty: empty)
    }
    check(blocker(false) == "Choose a browser or a bookmark file to preview first.", "Import without a source says to choose one")
    check(blocker(true, empty: true) == "This source has no Spaces to import.", "Import from a source without Spaces says so")
    check(blocker(true, spaces: false)?.contains("switch") == true, "Import with Spaces switched off says to turn it on")
    check(blocker(true, reported: true) == "Imported. Choose Done to close.", "after Import the footer points to Done")
    check(blocker(false, loading: true) == nil && blocker(true) == nil, "no reason while reading or when Import can run")
    // .
    check(ChromiumTranslationRules.blocker(languagesLoaded: true, source: "fr", target: "fr") == PanelReason.chooseTwoLanguages, "equal languages say to choose two")
    check(ChromiumTranslationRules.blocker(languagesLoaded: false, source: "auto", target: "en") != nil, "no language list yet says to wait")
    check(ChromiumTranslationRules.blocker(languagesLoaded: true, source: "auto", target: "en") == nil, "Translate has no reason when it can run")
    check(ChromiumAssistantCopy.askBlocker(question: "  ", loading: false) == "Type a question to ask.", "Ask without a question says to type one")
    check(ChromiumAssistantCopy.askBlocker(question: "", loading: true) == nil && ChromiumAssistantCopy.askBlocker(question: "Why?", loading: false) == nil, "Ask has no reason while asking or with a question")
}

@MainActor private func settingsPanelsControlTests() {
    // the kit switch keeps its drawn track and reaches the 24 pt target.
    check(PanelKitSwitchMetrics.minTarget >= 24, "the switch's hit area is at least 24 pt")
    check(PanelKitSwitchMetrics.track(compact: true) == CGSize(width: 26, height: 15) && PanelKitSwitchMetrics.track(compact: false) == CGSize(width: 32, height: 18), "the drawn track keeps its size")
    check(ChromiumAccountLayout.minTarget >= 24, "Account buttons reach 24 pt")
}

@MainActor private func settingsPanelsWiringTests() {
    let window = settingsPanelsSource("shell/SettingsWindow.swift")
    check(!window.contains("duration: 0.22") && window.contains("PanelMotion.reveal(reduced)"), "the pane change uses the motion token")
    check(window.contains("tabRowLeading(width: proxy.size.width)"), "the tab bar lays out with the traffic-light rule")

    let powerupsPane = settingsPanelsSource("shell/SettingsPowerupsPane.swift")
    check(!powerupsPane.contains("onTapGesture") && powerupsPane.contains("PanelKitSwitchStyle(fillsRow: true)"), "the Powerup row is one Toggle, not a gesture over a switch")
    check(!powerupsPane.contains(".toggleStyle(.switch)"), "no system switch in the Powerups pane")

    for name in ["SettingsPanes", "ChromiumTranslation", "PanelStyle"] {
        check(!settingsPanelsSource("shell/\(name).swift").contains(".toggleStyle(.switch)"), "no system switch in \(name)")
    }
    check(settingsPanelsSource("shell/SettingsPanes.swift").contains("Button(\"Change…\") { chooseFolder() }.buttonStyle(PanelActionStyle(kind: .secondary))"), "Change… takes the kit style")
    let account = settingsPanelsSource("shell/SettingsAccountPane.swift")
    check(!account.contains("        }\n        .buttonStyle(PanelActionStyle(kind: .secondary))\n    }"), "the style is not set on the ViewThatFits container")
    check(account.contains("dismissStatus()") && account.contains("PanelToastCenter.duration"), "the Account status clears itself and can be dismissed")
    check(settingsPanelsSource("shell/SettingsPanes.swift").contains("PanelNotice(kind: .error, text: error) { model.error = nil }"), "the settings error can be dismissed")

    let shortcuts = settingsPanelsSource("shell/ShortcutsPanel.swift")
    check(shortcuts.contains(".keyboardShortcut(.cancelAction)") && shortcuts.contains(".onExitCommand { model.pending = nil }"), "Escape cancels a pending replacement")
    check(shortcuts.contains("PanelConfirmation(title: ChromiumShortcutsCopy.restoreTitle"), "restoring shortcuts asks first")
    check(!shortcuts.contains("Button(\"Restore Default Shortcuts\") { model.restoreDefaults() }"), "no unconfirmed restore button remains")

    let search = settingsPanelsSource("shell/SiteSearchPanel.swift")
    check(search.contains("assistant.modelProblem") && search.contains("kind: .destructive, compact: true)).help(\"Delete"), "/the model problem shows and Delete is destructive and confirmed")
    let profile = settingsPanelsSource("shell/ProfileSettingsPanel.swift")
    check(profile.contains("showsIndicators: true") && profile.contains("ChromiumProfileCopy.nameNeeded"), "/the name hint and the profile strip's scrollbar")
    let transfer = settingsPanelsSource("shell/BrowserTransfer.swift")
    check(!transfer.contains("withAnimation {") && transfer.contains("accessibilityReduceMotion"), "auto-scroll respects Reduce Motion")
    check(!transfer.contains("\"Selected\""), "the source button is not a disabled 'Selected' label")

    let capture = settingsPanelsSource("shell/ChromiumCapture.swift")
    check(capture.contains("override var canBecomeKey: Bool { true }") && capture.contains("didBecomeKeyNotification"), "the capture card can take focus and pauses while it has it")
    check(capture.contains("isVoiceOverEnabled"), "the card does not time out under VoiceOver")
    check(!capture.contains(".checkbox") && !capture.contains(".controlSize(.small)") && !capture.contains(".menuStyle(.borderlessButton)"), "/the card uses kit controls at kit sizes")
    check(capture.contains("model.inform(") && capture.contains("model.toasts.show(\"Saved\")"), "Copy and Save say what they did")

    let little = settingsPanelsSource("shell/QuickWindow.mm")
    check(!little.contains("NSFocusRingTypeNone") && little.contains("addressProblem"), "/the launcher keeps its focus ring and explains a bad address")
    check(little.contains("self.titleLabel.toolTip") && little.contains("self.hostLabel.toolTip"), "the truncated labels carry tooltips")
    let peek = settingsPanelsSource("shell/Peek.mm")
    check(peek.contains("drawFocusRingMask") && peek.contains("ShowPeekLoading"), "/Peek's round buttons draw a focus ring and the card shows a loading state")
}
