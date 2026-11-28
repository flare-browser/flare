import AppKit
import SwiftUI

/// Site Settings for one page in the Chromium preview (page menu ▸ Site Settings…): the camera, microphone and
/// notification choices the WebKit app keeps per site, over the page's profile (a private window's choices live only in
/// memory), and the list of every remembered site with Reset. The reference conversion to the themed panel kit
/// (PanelKit.swift): it draws the active Space's theme, has no separate title row and keeps red for Forget only.
@MainActor
enum ChromiumSiteSettingsPanel {
    private static var shown: ChromiumSiteSettingsWindow?

    /// `theme` is the Space theme of the window the request came from (nil for a private window or Monochrome).
    static func show(url: URL?, sites: SitePreferencesModel, set: @escaping (String, String) -> String?, forget: @escaping () -> String?,
                     clearCache: (() -> String?)? = nil, theme: WorkspaceTheme? = nil) {
        shown?.window.close()
        let panel = ChromiumSiteSettingsWindow(url: url, sites: sites, set: set, forget: forget, clearCache: clearCache, theme: theme)
        shown = panel
        panel.window.center()
        ChromiumPanelFocus.present(panel.window)
    }

    static func didClose(_ panel: ChromiumSiteSettingsWindow) { if shown === panel { shown = nil } }
    static func closeAll() { shown?.window.close() }

    /// Runtime checks: whether the window is open, the site it shows and its current choices.
    static func state() -> [String: Any] {
        guard let shown else { return ["open": false] }
        let values = shown.model.sites.values(for: shown.model.url)
        return ["open": true, "visible": shown.window.isVisible, "origin": WebOrigin(url: shown.model.url)?.description ?? NSNull(),
                "camera": values.camera.rawValue, "microphone": values.microphone.rawValue,
                "notifications": values.notifications?.rawValue ?? "ask", "problem": shown.model.problem ?? NSNull(),
                "themed": shown.model.theme != nil]
    }
}

/// Pure presentation rules of the Site Settings panel.
enum ChromiumSiteSettingsCopy {
    /// The host a person recognises ("example.com" for "https://example.com"), with a port when there is one. Nil without
    /// an origin.
    static func displayHost(_ origin: String?) -> String? {
        guard let origin, let components = URLComponents(string: origin), let host = components.host, !host.isEmpty else { return origin }
        return components.port.map { "\(host):\($0)" } ?? host
    }

    /// The header glyph: a lock for https, a globe otherwise.
    static func symbol(_ origin: String?) -> String { origin?.hasPrefix("https://") == true ? "lock.fill" : "globe" }

    /// Remembered sites, sorted by what is shown (the host), then by origin so http and https of a host stay in order.
    static func remembered(_ sites: [String: SitePreference]) -> [(origin: String, summary: String)] {
        sites.compactMap { origin, preference in preference.savedSummary.map { (origin, $0) } }
            .sorted { (displayHost($0.origin) ?? $0.origin, $0.origin) < (displayHost($1.origin) ?? $1.origin, $1.origin) }
    }

    static func forgetConfirmation(host: String?) -> PanelConfirmation {
        PanelConfirmation(title: "Forget saved choices?", message: "\(host ?? "This site") asks for camera, microphone and notifications again next time.", confirmTitle: "Forget")
    }
    static func resetConfirmation(host: String) -> PanelConfirmation {
        PanelConfirmation(title: "Reset \(host)?", message: "\(host) asks again for anything it was allowed or blocked.", confirmTitle: "Reset")
    }

    static let permissionsFooter = "Ask lets the site request access each time; Block refuses without asking. Location is always blocked in this preview, and a private window forgets these choices when Flare quits."
}

@MainActor
final class ChromiumSiteSettingsModel: ObservableObject {
    let url: URL?
    let sites: SitePreferencesModel
    let theme: WorkspaceTheme?
    let toasts = PanelToastCenter()
    @Published var problem: String?
    private let set: (String, String) -> String?
    private let forget: () -> String?
    private let clearCache: (() -> String?)?

    init(url: URL?, sites: SitePreferencesModel, set: @escaping (String, String) -> String?, forget: @escaping () -> String?,
         clearCache: (() -> String?)? = nil, theme: WorkspaceTheme? = nil) {
        self.url = url; self.sites = sites; self.set = set; self.forget = forget; self.clearCache = clearCache; self.theme = theme
    }
    /// "Clear Cache for This Site" is offered only when the native side registered the action.
    var canClearCache: Bool { clearCache != nil }
    var origin: String? { WebOrigin(url: url)?.description }
    var host: String? { ChromiumSiteSettingsCopy.displayHost(origin) }

    func choose(_ kind: String, _ value: String) { problem = set(kind, value) }

    func reset() {
        problem = forget()
        if problem == nil { toasts.show("Saved choices forgotten") }
    }

    func clearSiteCache() {
        problem = clearCache?()
        if problem == nil { toasts.show("Cache cleared; the page reloads") }
    }

    func reset(remembered origin: String) {
        let name = ChromiumSiteSettingsCopy.displayHost(origin) ?? origin
        // The toast follows the owner's result: a refused save is the panel's problem, never a "Reset".
        if sites.reset(for: URL(string: origin)) { problem = nil; toasts.show("Reset \(name)") }
        else { problem = sites.error ?? "Couldn't reset \(name)." }
    }
}

@MainActor
final class ChromiumSiteSettingsWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let model: ChromiumSiteSettingsModel

    init(url: URL?, sites: SitePreferencesModel, set: @escaping (String, String) -> String?, forget: @escaping () -> String?,
         clearCache: (() -> String?)? = nil, theme: WorkspaceTheme? = nil) {
        model = ChromiumSiteSettingsModel(url: url, sites: sites, set: set, forget: forget, clearCache: clearCache, theme: theme)
        window = PanelChrome.make(.form, theme: theme)
        super.init()
        window.title = model.host.map { "Site Settings – \($0)" } ?? "Site Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = PanelWindow.hosting(ChromiumSiteSettingsView(model: model))
        ChromiumKeyLoop.configure(window)
        // Size the window to its content (what the scroll view would otherwise hide), up to the screen's height.
        let probe = NSHostingView(rootView: ChromiumSiteSettingsView(model: model, measuring: true))
        let wanted = probe.fittingSize
        let limit = (NSScreen.main?.visibleFrame.height ?? 800) - 80
        if wanted.height > 0 { window.setContentSize(NSSize(width: PanelWindowKind.form.size.width, height: min(max(wanted.height, PanelWindowKind.form.minimum.height), limit))) }
    }

    func windowWillClose(_ notification: Notification) { ChromiumSiteSettingsPanel.didClose(self) }
}

private struct ChromiumSiteSettingsView: View {
    @ObservedObject var model: ChromiumSiteSettingsModel
    /// True only for the sizing probe: the content without its scroll view, at the window's width and natural height.
    var measuring = false

    var body: some View {
        if measuring { stack.frame(width: PanelWindowKind.form.size.width).fixedSize(horizontal: false, vertical: true).panelThemedRoot(theme: model.theme) }
        else { stack.panelThemedRoot(theme: model.theme).panelToast(model.toasts) }
    }

    private var stack: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: model.host ?? "Site Settings",
                          subtitle: model.origin == nil ? "Permissions and saved choices for sites" : "Permissions and saved choices for this site",
                          symbol: ChromiumSiteSettingsCopy.symbol(model.origin))
                .accessibilitySortPriority(4)
            if measuring { column } else { ScrollView { column }.scrollIndicators(.automatic) }
        }
        .panelAnimation(model.problem)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
            if model.origin != nil {
                SiteSettingsPermissions(model: model)
                SiteSettingsThisSite(model: model)
            } else {
                PanelEmptyBlock(symbol: "globe", title: "No site to show", message: "Open a web page (http or https) to choose its permissions.")
                    .panelSoftCard()
            }
            if let problem = model.problem { PanelNotice(kind: .warning, text: problem) }
            SiteSettingsRemembered(model: model, sites: model.sites)
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 2).padding(.bottom, PanelKitMetric.gutter + 8)
        .frame(maxWidth: PanelMetric.formMeasure, alignment: .leading)
        .frame(maxWidth: .infinity)
    }
}

private struct SiteSettingsPermissions: View {
    @ObservedObject var model: ChromiumSiteSettingsModel
    @ObservedObject private var sites: SitePreferencesModel
    init(model: ChromiumSiteSettingsModel) { self.model = model; sites = model.sites }

    private func binding(_ kind: String, _ read: @escaping (SitePreference) -> String) -> Binding<String> {
        Binding(get: { read(sites.values(for: model.url)) }, set: { model.choose(kind, $0) })
    }

    var body: some View {
        PanelGroup(title: "Permissions", footer: ChromiumSiteSettingsCopy.permissionsFooter) {
            PanelItemRow(title: "Camera", symbol: "camera") {
                PanelPillPicker(label: "Camera", options: [("Ask", "ask"), ("Block", "block")], selection: binding("camera") { $0.camera.rawValue })
            }
            PanelGroupDivider()
            PanelItemRow(title: "Microphone", symbol: "mic") {
                PanelPillPicker(label: "Microphone", options: [("Ask", "ask"), ("Block", "block")], selection: binding("microphone") { $0.microphone.rawValue })
            }
            PanelGroupDivider()
            PanelItemRow(title: "Notifications", symbol: "bell") {
                PanelPillPicker(label: "Notifications", options: [("Ask", "ask"), ("Allow", "allow"), ("Block", "block")],
                                selection: binding("notifications") { $0.notifications?.rawValue ?? "ask" })
            }
            PanelGroupDivider()
            PanelItemRow(title: "Location", symbol: "location.slash") { PanelTag(text: "Always blocked") }
                .accessibilityElement(children: .combine)
        }
    }
}

private struct SiteSettingsThisSite: View {
    @ObservedObject var model: ChromiumSiteSettingsModel
    var body: some View {
        PanelGroup(title: "This site") {
            PanelItemRow(title: "Forget saved choices", subtitle: "The site asks again next time.", symbol: "arrow.uturn.backward") {
                Button("Forget") { ChromiumSiteSettingsCopy.forgetConfirmation(host: model.host).ask { model.reset() } }.buttonStyle(PanelActionStyle(kind: .destructive))
                    .accessibilityLabel("Forget this site's saved choices")
            }
            if model.canClearCache {
                PanelGroupDivider()
                PanelItemRow(title: "Clear cache", subtitle: "Removes this site's cached files and reloads the page.", symbol: "internaldrive") {
                    Button("Clear Cache") { model.clearSiteCache() }.buttonStyle(PanelActionStyle(kind: .secondary))
                        .accessibilityLabel("Clear the cache for this site and reload")
                }
            }
        }
    }
}

private struct SiteSettingsRemembered: View {
    @ObservedObject var model: ChromiumSiteSettingsModel
    @ObservedObject var sites: SitePreferencesModel

    var body: some View {
        let list = ChromiumSiteSettingsCopy.remembered(sites.document.sites)
        PanelGroup(title: "Saved sites", footer: list.isEmpty ? nil : "Choices made here and in permission prompts. Reset forgets them; the site asks again.") {
            if !list.isEmpty { PanelTag(text: list.count == 1 ? "1 site" : "\(list.count) sites") }
        } content: {
            if list.isEmpty {
                PanelEmptyBlock(symbol: "checkmark.shield", title: "No saved choices yet",
                                message: "When you allow or block something for a site, it is listed here.", compact: true)
            }
            ForEach(Array(list.enumerated()), id: \.element.origin) { index, entry in
                if index > 0 { PanelGroupDivider(tiled: false) }
                PanelItemRow(title: ChromiumSiteSettingsCopy.displayHost(entry.origin) ?? entry.origin, subtitle: entry.summary) {
                    Button("Reset") {
                        ChromiumSiteSettingsCopy.resetConfirmation(host: ChromiumSiteSettingsCopy.displayHost(entry.origin) ?? entry.origin)
                            .ask { model.reset(remembered: entry.origin) }
                    }.buttonStyle(PanelActionStyle(kind: .destructive, compact: true))
                        .accessibilityLabel("Reset \(entry.origin)")
                }
                .help(entry.origin)
            }
        }
    }
}
