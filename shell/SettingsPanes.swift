import AppKit
import SwiftUI

// The shared Settings model and the General, Profiles, Links, Shortcuts, Icon and Advanced panes.
// No @State (Flag/@StateObject); macOS 13.
// Every write goes through `save` (the layout owner's path); this file never touches settings.json.

/// The owner-backed settings adapter. `values` always mirrors what the owner holds: a refused save leaves it unchanged and
/// sets `error`; an accepted one re-reads the owner's sanitized copy.
@MainActor
final class ChromiumSettingsModel: ObservableObject {
    @Published private(set) var values: AppSettings
    @Published var error: String?
    /// Short confirmations ("Default settings restored") at the bottom of the window.
    let toasts = PanelToastCenter()
    @Published private(set) var isDefaultBrowser = ChromiumSettingsModel.flareIsDefaultBrowser()
    private let load: () -> AppSettings
    private let save: (AppSettings) -> String?
    private let openPanel: (String) -> Void

    init(load: @escaping () -> AppSettings, save: @escaping (AppSettings) -> String?, open: @escaping (String) -> Void) {
        self.load = load; self.save = save; openPanel = open
        values = load()
    }

    /// Applies one edit. Nothing changes when the edit changes nothing or the owner refuses it.
    func update(_ change: (inout AppSettings) -> Void) {
        var next = values
        change(&next)
        guard next != values else { return }
        if let refusal = save(next) { error = refusal; return }
        error = nil
        values = load()
    }

    /// Re-reads the owner's settings (the menu or another panel may have changed them) and the default-browser state.
    func reload() {
        values = load()
        isDefaultBrowser = Self.flareIsDefaultBrowser()
    }

    func open(_ name: String) { openPanel(name) }

    func binding<T>(_ keyPath: WritableKeyPath<AppSettings, T>) -> Binding<T> {
        Binding(get: { self.values[keyPath: keyPath] }, set: { value in self.update { $0[keyPath: keyPath] = value } })
    }

    /// The homepage text as a stored address: nil text clears it; an unusable text returns the message to show.
    static func homepageEdit(_ text: String) -> (address: String?, problem: String?) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return (nil, nil) }
        guard let url = AddressResolver.address(trimmed), let stored = SessionSanitizer.persistableURL(url) else {
            return (nil, "Enter a web address such as example.com or https://example.com.")
        }
        return (stored, nil)
    }

    func setHomepage(_ text: String) -> String? {
        let edit = Self.homepageEdit(text)
        if let problem = edit.problem { return problem }
        update { $0.homepage = edit.address }
        return error
    }

    /// Read-only: whether the system opens web links with this app. Never changes the setting.
    static func flareIsDefaultBrowser() -> Bool {
        guard let probe = URL(string: "https://example.com"), let handler = NSWorkspace.shared.urlForApplication(toOpen: probe),
              let own = Bundle.main.bundleIdentifier else { return false }
        return Bundle(url: handler)?.bundleIdentifier == own
    }
}

// MARK: Shared layout

/// Scroll position of one pane, kept outside the view so reading it never publishes during a layout pass.
@MainActor
final class ChromiumScrollState: ObservableObject {
    @Published private(set) var hasMore = false
    @Published private(set) var scrolled = false
    private var content: CGFloat = 0, viewport: CGFloat = 0, offset: CGFloat = 0

    func set(content: CGFloat? = nil, viewport: CGFloat? = nil, offset: CGFloat? = nil) {
        if let content { self.content = content }
        if let viewport { self.viewport = viewport }
        if let offset { self.offset = offset }
        let more = ChromiumScrollFade.hasMore(content: self.content, viewport: self.viewport, offset: self.offset)
        if more != hasMore { hasMore = more }
        let moved = self.offset > 2
        if moved != scrolled { scrolled = moved }
    }
}

private struct ChromiumScrollMetrics: Equatable { var height: CGFloat; var minY: CGFloat }

private struct ChromiumScrollMetricsKey: PreferenceKey {
    static let defaultValue = ChromiumScrollMetrics(height: 0, minY: 0)
    static func reduce(value: inout ChromiumScrollMetrics, nextValue: () -> ChromiumScrollMetrics) { value = nextValue() }
}

/// A heading that opens a group of sections inside a long pane, with a short line saying what the group covers.
struct ChromiumSettingsGroupTitle: View {
    let title: String
    var detail: String?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.system(size: 14, weight: .semibold)).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(PanelKitType.help).foregroundStyle(PanelInk.secondary(scheme)) }
        }
        .padding(.horizontal, 4).padding(.top, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A scrolling pane body with the kit's margins. Content scrolled under the tab bar, and content still waiting below, fade
/// out through a mask, so the edges match any Space theme (no painted band); a chevron marks more below.
struct ChromiumSettingsScroll<Content: View>: View {
    @ObservedObject var model: ChromiumSettingsModel
    /// The widest the content column grows (a pane's `contentMeasure`).
    var measure: CGFloat = ChromiumSettingsPane.formMeasure
    @ViewBuilder let content: Content
    @StateObject private var scroll = ChromiumScrollState()
    @Environment(\.colorScheme) private var scheme
    private static var space: String { "flare.settings.scroll" }

    var body: some View {
        GeometryReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
                    if let error = model.error { PanelNotice(kind: .error, text: error) { model.error = nil } }
                    content
                }
                .padding(.horizontal, PanelKitMetric.gutter + 8).padding(.top, 6).padding(.bottom, PanelKitMetric.gutter + 12)
                .frame(maxWidth: measure, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(GeometryReader { inner in
                    Color.clear.preference(key: ChromiumScrollMetricsKey.self,
                                           value: ChromiumScrollMetrics(height: inner.size.height, minY: inner.frame(in: .named(Self.space)).minY))
                })
            }
            .coordinateSpace(name: Self.space)
            .onPreferenceChange(ChromiumScrollMetricsKey.self) { metrics in
                let height = proxy.size.height
                DispatchQueue.main.async { scroll.set(content: metrics.height, viewport: height, offset: -metrics.minY) }
            }
            .onChange(of: proxy.size.height) { height in scroll.set(viewport: height) }
            .mask(edgeMask)
            .overlay(alignment: .bottom) { more }
        }
        .panelAnimation(model.error)
    }

    private var edgeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Color.black.opacity(scroll.scrolled ? 0 : 1), .black], startPoint: .top, endPoint: .bottom).frame(height: 16)
            Color.black
            LinearGradient(colors: [.black, Color.black.opacity(scroll.hasMore ? 0 : 1)], startPoint: .top, endPoint: .bottom).frame(height: 36)
        }
    }

    @ViewBuilder private var more: some View {
        if scroll.hasMore {
            Image(systemName: "chevron.compact.down").font(.system(size: 14, weight: .semibold))
                .foregroundStyle(PanelInk.tertiary(scheme)).padding(.bottom, 4)
                .allowsHitTesting(false).accessibilityHidden(true).transition(.opacity)
        }
    }
}

/// A switch row of a Settings group. The switch takes the kit root's tint (the Space accent, never the system accent).
struct ChromiumSettingsToggle: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @Binding var isOn: Bool
    var body: some View {
        PanelItemRow(title: title, subtitle: subtitle, symbol: symbol) {
            Toggle(title, isOn: $isOn).toggleStyle(PanelKitSwitchStyle()).labelsHidden().accessibilityLabel(title)
        }
    }
}

/// A row of a Settings group whose trailing control is a pop-up menu.
struct ChromiumSettingsPicker<Value: Hashable, Options: View>: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @Binding var selection: Value
    @ViewBuilder let options: Options
    var body: some View {
        PanelItemRow(title: title, subtitle: subtitle, symbol: symbol) {
            Picker(title, selection: $selection) { options }
                .labelsHidden().fixedSize().frame(minWidth: 0, maxWidth: 220, alignment: .trailing)
        }
    }
}

/// A button showing the chosen font that opens a searchable list: SF Pro (default) first, then every installed family, each in its own face.
struct ChromiumFontPicker: View {
    @Binding var family: String
    @StateObject private var open = Flag()
    @StateObject private var search = ChromiumFontSearch()
    private static let families = NSFontManager.shared.availableFontFamilies.sorted()
    var body: some View {
        Button { open.on = true } label: {
            HStack(spacing: 4) { Text(family.isEmpty ? "SF Pro" : family).lineLimit(1); Image(systemName: "chevron.up.chevron.down").font(.system(size: 9)) }
        }
        .buttonStyle(PanelActionStyle(kind: .secondary)).frame(maxWidth: 180)
        .popover(isPresented: Binding(get: { open.on }, set: { open.on = $0 }), arrowEdge: .bottom) {
            let matches = Self.families.filter { search.text.isEmpty || $0.localizedCaseInsensitiveContains(search.text) }
            VStack(spacing: 6) {
                TextField("Search fonts…", text: $search.text).textFieldStyle(.roundedBorder)
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        if search.text.isEmpty { row("SF Pro", value: "", note: "default") }
                        ForEach(matches, id: \.self) { row($0, value: $0) }
                        if matches.isEmpty { Text("No fonts found").font(.system(size: 12)).foregroundStyle(.secondary).padding(6) }
                    }
                }.frame(height: min(280, CGFloat(max(matches.count + (search.text.isEmpty ? 1 : 0), 1)) * 26))
            }.padding(10).frame(width: 260)
        }
    }
    private func row(_ name: String, value: String, note: String? = nil) -> some View {
        Button { family = value; open.on = false } label: {
            HStack {
                Text(name).font(value.isEmpty ? .system(size: 13) : .custom(value, size: 13))
                if let note { Text(note).font(.caption).foregroundStyle(.secondary) }
                Spacer()
                if family == value { Image(systemName: "checkmark").font(.system(size: 11)) }
            }.padding(.vertical, 4).padding(.horizontal, 6).contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
}
final class ChromiumFontSearch: ObservableObject { @Published var text = "" }

/// A row that hands off to another panel or page, with one button. Red text only for a destructive hand-off.
struct ChromiumSettingsAction: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    let button: String
    var kind: PanelButtonKind = .secondary
    let action: () -> Void
    var body: some View {
        PanelItemRow(title: title, subtitle: subtitle, symbol: symbol) {
            Button(button, action: action).buttonStyle(PanelActionStyle(kind: kind))
        }
    }
}

// MARK: General

/// What a new tab shows: a blank tab in the Space colour, or a web address. Pure over AppSettings. Chromium's own landing page is never an
/// option; an older stored "blank page" choice (`showStartPageContent: false`) is no longer read, so it reads as a blank tab.
enum ChromiumNewTabChoice: String, CaseIterable {
    case startPage, webPage

    var title: String {
        switch self {
        case .startPage: return "Blank tab"
        case .webPage: return "A web page"
        }
    }

    static func current(_ settings: AppSettings) -> ChromiumNewTabChoice {
        settings.homepage != nil ? .webPage : .startPage
    }

    /// The edit choosing this makes. A web page needs an address first, which the address row sets; choosing it alone
    /// changes nothing.
    func apply(to settings: inout AppSettings) {
        switch self {
        case .startPage: settings.homepage = nil
        case .webPage: break
        }
    }
}

struct ChromiumGeneralPane: View {
    @ObservedObject var model: ChromiumSettingsModel
    @StateObject private var homepage = ChromiumTextDraft()

    var body: some View {
        ChromiumSettingsScroll(model: model) {
            defaultBrowser
            PanelGroup(title: "Window") { windowRows }
            PanelGroup(title: "Everyday browsing") { everydayRows }
            ChromiumLinksPane(model: model)
            ChromiumIconPane(model: model)
        }
        .onAppear { homepage.text = model.values.homepage ?? "" }
        .onChange(of: homepage.text) { _ in homepage.error = nil }
    }

    private var defaultBrowser: some View {
        PanelGroup {
            if model.isDefaultBrowser {
                PanelItemRow(title: "Flare is your default browser.", symbol: "checkmark.seal") {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(PanelColor.success).accessibilityLabel("Default browser")
                }
            } else {
                PanelItemRow(title: "Flare isn’t your default browser.", subtitle: "Links from other apps open in your current browser.", symbol: "safari") {
                    Button("Set as Default Browser") { model.open("defaultBrowser") }.buttonStyle(PanelActionStyle(kind: .primary))
                }
            }
        }
    }

    @ViewBuilder private var windowRows: some View {
        ChromiumSettingsToggle(title: "Show the toolbar above pages", subtitle: "With it hidden, Open Location still opens the address.", symbol: "rectangle.topthird.inset.filled", isOn: model.binding(\.showToolbar))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Show full URL in the toolbar", symbol: "link", isOn: model.binding(\.showFullAddress))
        PanelGroupDivider()
        PanelItemRow(title: "Color mode", symbol: "circle.lefthalf.filled") {
            PanelPillPicker(label: "Color mode", options: Appearance.allCases.map { ($0.displayName, $0) }, selection: model.binding(\.appearance))
        }
        PanelGroupDivider()
        PanelItemRow(title: "Interface font", symbol: "textformat") {
            HStack(spacing: 8) {
                ChromiumFontPicker(family: model.binding(\.uiFontFamily))
                Picker("Font size", selection: model.binding(\.uiFontSize)) {
                    ForEach(11...18, id: \.self) { Text("\($0) pt").tag(Double($0)) }
                }.labelsHidden().fixedSize()
            }
        }
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Reduce interface motion", symbol: "wind", isOn: model.binding(\.reduceMotion))
    }

    /// The choice in the menu: a web page while its address is being typed, else what the settings say.
    private var newTab: Binding<ChromiumNewTabChoice> {
        Binding(get: { homepage.expanded ? .webPage : ChromiumNewTabChoice.current(model.values) }, set: { choice in
            homepage.error = nil
            homepage.expanded = choice == .webPage && model.values.homepage == nil
            model.update { choice.apply(to: &$0) }
        })
    }

    @ViewBuilder private var everydayRows: some View {
        ChromiumSettingsPicker(title: "New tabs open", symbol: "plus.square.on.square", selection: newTab) {
            ForEach(ChromiumNewTabChoice.allCases, id: \.self) { Text($0.title).tag($0) }
        }
        if newTab.wrappedValue == .webPage {
            PanelGroupDivider()
            PanelItemRow(title: "Page address", subtitle: "The page every new tab opens.", symbol: "house", problem: homepage.error) {
                HStack(spacing: 8) {
                    PanelTextField(placeholder: "example.com", text: $homepage.text, label: "Address new tabs open").frame(width: 190)
                        .onSubmit { commitHomepage() }
                    Button("Use Page") { commitHomepage() }.buttonStyle(PanelActionStyle(kind: .secondary))
                        .accessibilityLabel("Use this address for new tabs")
                }
            }
        }
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Preview folders on hover", subtitle: "Hover a collapsed pinned folder to see its pages.", symbol: "folder", isOn: model.binding(\.folderPreviews))
    }

    private func commitHomepage() {
        homepage.error = model.setHomepage(homepage.text)
        if homepage.error == nil { homepage.expanded = false; homepage.text = model.values.homepage ?? "" }
    }
}

/// A text field's draft and its inline problem, kept outside the view so an edit survives a redraw. `expanded` keeps an
/// optional field open before it has a value (the new-tab address).
@MainActor
final class ChromiumTextDraft: ObservableObject {
    @Published var text = ""
    @Published var error: String?
    @Published var expanded = false
}

// MARK: Profiles

struct ChromiumProfilesPane: View {
    @ObservedObject var model: ChromiumSettingsModel

    var body: some View {
        ChromiumSettingsScroll(model: model, measure: ChromiumSettingsPane.profiles.contentMeasure) {
            PanelGroup(title: "Profiles", footer: "Each Profile can change these; the values below are the defaults.") {
                ChromiumSettingsAction(title: "Profile Settings", subtitle: "Create, rename and customise Profiles.", symbol: "person.crop.circle", button: "Open…") { model.open("profiles") }
            }
            PanelGroup(title: "Search") { searchRows }
            PanelGroup(title: "Auto-Archive", footer: "Pinned tabs, Favorites, visible split panes and loading pages are never archived.") {
                ChromiumSettingsPicker(title: "Archive tabs after", symbol: "archivebox", selection: model.binding(\.autoArchive)) {
                    ForEach(AutoArchiveInterval.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            PanelGroup(title: "Documents and downloads") { downloadRows }
            PanelGroup(title: "Privacy") {
                ChromiumSettingsToggle(title: "Remember browsing history", subtitle: "Off stops new visits being recorded. Existing history remains.", symbol: "clock", isOn: model.binding(\.rememberHistory))
            }
        }
    }

    @ViewBuilder private var searchRows: some View {
        ChromiumSettingsPicker(title: "Default search engine", symbol: "magnifyingglass", selection: model.binding(\.searchEngine)) {
            ForEach(SearchEngine.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Show search suggestions", subtitle: "What you type in the command bar is sent to \(model.values.searchEngine.displayName). Never in private windows.", symbol: "text.magnifyingglass", isOn: model.binding(\.searchSuggestions))
    }

    @ViewBuilder private var downloadRows: some View {
        PanelItemRow(title: "Download location", subtitle: ChromiumSettingsPaths.downloadsLabel(model.values), symbol: "arrow.down.circle") {
            HStack(spacing: 8) {
                Button("Change…") { chooseFolder() }.buttonStyle(PanelActionStyle(kind: .secondary))
                    .accessibilityLabel("Change download location")
                if model.values.downloadFolder != nil { Button("Use Downloads") { model.update { $0.downloadFolder = nil } }.buttonStyle(PanelActionStyle(kind: .plain)) }
            }
        }
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Ask where to save each file", symbol: "questionmark.folder", isOn: model.binding(\.askWhereToSave))
        PanelGroupDivider()
        ChromiumSettingsAction(title: "Downloads", subtitle: "Open the Downloads panel.", symbol: "tray.and.arrow.down", button: "Show Downloads") { model.open("downloads") }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.directoryURL = ChromiumSettingsPaths.downloadsURL(model.values)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        model.update { $0.downloadFolder = url.path }
    }
}

enum ChromiumSettingsPaths {
    static func downloadsURL(_ settings: AppSettings) -> URL? {
        settings.downloadFolderURL ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    }
    static func downloadsLabel(_ settings: AppSettings) -> String {
        downloadsURL(settings).map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Unavailable"
    }
}

// MARK: Links

struct ChromiumLinksPane: View {
    @ObservedObject var model: ChromiumSettingsModel

    var body: some View {
        Group {
            PanelGroup(title: "Site searches", footer: "Type a keyword and a space in the command bar to search a site directly.") {
                ChromiumSettingsAction(title: ChromiumLinksSummary.siteSearches(model.values.siteSearches.map(\.name)),
                                       symbol: "magnifyingglass.circle", button: "Edit…") { model.open("siteSearch") }
            }
            PanelGroup(title: "Quick Window") {
                ChromiumSettingsToggle(title: "Open Quick Window when clicking links with ⌥⌘", symbol: "macwindow.on.rectangle", isOn: model.binding(\.optionCommandClickQuickWindow))
                PanelGroupDivider()
                ChromiumSettingsToggle(title: "Links from other apps open in Quick Window", symbol: "arrow.down.right.square", isOn: model.binding(\.externalLinksInQuickWindow))
                PanelGroupDivider()
                ChromiumSettingsPicker(title: "Archive Quick Windows after", subtitle: "Unused windows close; their pages stay in the Archive.", symbol: "archivebox", selection: model.binding(\.quickWindowArchive)) {
                    ForEach(QuickWindowArchiveInterval.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            PanelGroup(title: "Peek", footer: "Peek previews a link over the page without opening a tab. Press Esc to close it.") {
                ChromiumSettingsToggle(title: "Peek when clicking links with Shift held", symbol: "rectangle.on.rectangle", isOn: model.binding(\.shiftClickPeek))
                PanelGroupDivider()
                ChromiumSettingsToggle(title: "Peek links to other sites from pinned tabs", symbol: "pin", isOn: model.binding(\.peekOutgoingLinks))
            }
            PanelGroup(title: "Links and popups", footer: "Only mailto: and tel: links can launch other apps.") { popupRows }
        }
    }

    @ViewBuilder private var popupRows: some View {
        ChromiumSettingsToggle(title: "Allow new-tab popups", symbol: "plus.rectangle.on.rectangle", isOn: model.binding(\.allowPopups))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Open popup tabs in the background",
                               subtitle: model.values.allowPopups ? nil : PanelReason.turnOn("Allow new-tab popups"),
                               symbol: "square.stack", isOn: model.binding(\.openPopupsInBackground))
            .disabled(!model.values.allowPopups)
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Allow mail and telephone links to open other apps", symbol: "envelope", isOn: model.binding(\.allowExternalApps))
    }
}

/// Plain-text summaries, pure so they can be tested.
enum ChromiumLinksSummary {
    static func siteSearches(_ names: [String]) -> String {
        switch names.count {
        case 0: return "No site searches"
        case 1: return "1 site search: \(names[0])"
        case 2...3: return "\(names.count) site searches: " + names.joined(separator: ", ")
        default: return "\(names.count) site searches: " + names.prefix(3).joined(separator: ", ") + " and more"
        }
    }

    static func shortcutOverrides(_ count: Int) -> String {
        switch count {
        case 0: return "Every shortcut uses its default."
        case 1: return "1 shortcut has been changed."
        default: return "\(count) shortcuts have been changed."
        }
    }
}

// MARK: Shortcuts

/// The Shortcuts pane's editor: the shortcut model whose saves go through the Settings model (the owner's `saveShortcuts` path
/// posts the change that applies them to the menu), so the list lives in the pane instead of a second window.
@MainActor
final class ChromiumInlineShortcuts: ObservableObject {
    struct Refused: LocalizedError { let errorDescription: String? }
    let editor: ChromiumShortcutModel
    init(settings: ChromiumSettingsModel) {
        editor = ChromiumShortcutModel(registry: ChromiumShortcuts.registry, overrides: settings.values.shortcutOverrides, save: { [weak settings] next in
            guard let settings else { return next }
            settings.update { $0.shortcutOverrides = next }
            if let refusal = settings.error { throw Refused(errorDescription: refusal) }
            return settings.values.shortcutOverrides
        })
    }
}

struct ChromiumShortcutsPane: View {
    @ObservedObject var model: ChromiumSettingsModel
    @StateObject private var inline: ChromiumInlineShortcuts

    init(model: ChromiumSettingsModel) {
        self.model = model
        _inline = StateObject(wrappedValue: ChromiumInlineShortcuts(settings: model))
    }

    var body: some View {
        ChromiumSettingsScroll(model: model, measure: ChromiumSettingsPane.shortcuts.contentMeasure) {
            ChromiumShortcutEditor(model: inline.editor).inlineContent
            PanelGroup(title: "Extensions") {
                ChromiumSettingsAction(title: "Extension shortcuts", symbol: "puzzlepiece.extension", button: "Open Keyboard Shortcuts…") { model.open("shortcuts") }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: Notification.Name("FlareChromiumShortcutsDidChange"))) { note in
            if let stored = note.userInfo?["overrides"] as? [String: KeyBinding], stored != inline.editor.overrides { inline.editor.reload(stored) }
        }
        .onDisappear { inline.editor.stop() }
    }
}

// MARK: Icon

/// The Dock icon choices: one card sized to its icons (no empty band below them), the chosen icon ringed in the Space accent.
struct ChromiumIconPane: View {
    @ObservedObject var model: ChromiumSettingsModel

    var body: some View {
        Group {
            PanelGroup(title: "App Icon", footer: "Changes Flare’s Dock icon while it runs. Finder shows the bundled icon.") {
                HStack(spacing: 24) {
                    ForEach(ChromiumIconChoices.styles(monochrome: model.values.monochromeInterface), id: \.self) { style in
                        ChromiumIconChoice(style: style, selected: model.values.effectiveIconStyle == style) { model.update { $0.iconStyle = style } }
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 18).padding(.vertical, 16)
            }
        }
    }
}

private struct ChromiumIconChoice: View {
    let style: FlareIconStyle
    let selected: Bool
    let action: () -> Void
    @Environment(\.panelAccent) private var accent
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)
        Button(action: action) {
            VStack(spacing: 8) {
                Image(nsImage: ChromiumIconChoices.image(style)).resizable().interpolation(.high).frame(width: 72, height: 72)
                    .overlay(shape.strokeBorder(selected ? PanelInk.accentText(accent, scheme) : Color.clear, lineWidth: 2.5).padding(-5))
                Text(style.title).font(PanelKitType.rowDetail.weight(selected ? .semibold : .regular))
            }
            .padding(5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(PanelFocusRing(radius: 18))
        .accessibilityLabel("\(style.title) icon")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

enum ChromiumIconChoices {
    /// Monochrome interface offers only the monochrome icon, as the Tools ▸ App Icon menu does.
    static func styles(monochrome: Bool) -> [FlareIconStyle] { monochrome ? [.monochrome] : FlareIconStyle.allCases }

    static func image(_ style: FlareIconStyle) -> NSImage {
        ChromiumAppIcon.image(style) ?? NSImage(size: NSSize(width: 84, height: 84))
    }
}

// MARK: Advanced

/// The `open` names for Chrome's own pages (the engine's real settings UI, which Flare's chrome hides). The layout owner opens
/// each target in a new Flare tab of the current Space.
enum ChromiumEnginePage: String, CaseIterable {
    case settings = "chromeSettings", passwords = "chromePasswords", autofill = "chromeAutofill", privacy = "chromePrivacy",
         content = "chromeSiteSettings", cookies = "chromeCookies", downloads = "chromeDownloads", languages = "chromeLanguages",
         system = "chromeSystem", extensions = "chromeExtensions", flags = "chromeFlags"

    var url: String {
        switch self {
        case .settings: return "chrome://settings/"
        case .passwords: return "chrome://password-manager/passwords"
        case .autofill: return "chrome://settings/autofill"
        case .privacy: return "chrome://settings/privacy"
        case .content: return "chrome://settings/content"
        case .cookies: return "chrome://settings/cookies"
        case .downloads: return "chrome://settings/downloads"
        case .languages: return "chrome://settings/languages"
        case .system: return "chrome://settings/system"
        case .extensions: return "chrome://extensions/"
        case .flags: return "chrome://flags/"
        }
    }

    var title: String {
        switch self {
        case .settings: return "Chrome Settings"
        case .passwords: return "Passwords"
        case .autofill: return "Addresses and more"
        case .privacy: return "Privacy and security"
        case .content: return "Site settings"
        case .cookies: return "Cookies and site data"
        case .downloads: return "Download settings"
        case .languages: return "Languages"
        case .system: return "System"
        case .extensions: return "Extensions"
        case .flags: return "Experimental features"
        }
    }

    var symbol: String {
        switch self {
        case .settings: return "gearshape.2"
        case .passwords: return "key"
        case .autofill: return "text.badge.checkmark"
        case .privacy: return "hand.raised"
        case .content: return "switch.2"
        case .cookies: return "circle.grid.2x2"
        case .downloads: return "arrow.down.circle"
        case .languages: return "globe"
        case .system: return "cpu"
        case .extensions: return "puzzlepiece.extension"
        case .flags: return "flask"
        }
    }

    /// The rows under the main button, in order.
    static let rows: [ChromiumEnginePage] = [.passwords, .autofill, .privacy, .content, .cookies, .downloads, .languages, .system, .extensions, .flags]
    static func page(named name: String) -> ChromiumEnginePage? { ChromiumEnginePage(rawValue: name) }
}

struct ChromiumAdvancedPane: View {
    @ObservedObject var model: ChromiumSettingsModel
    var showPane: (ChromiumSettingsPane) -> Void

    var body: some View {
        ChromiumSettingsScroll(model: model) {
            ChromiumSettingsGroupTitle(title: "Behavior", detail: "How windows, tabs and Flare itself act.")
            PanelGroup(title: "Windows and navigation") { navigationRows }
            PanelGroup(title: "Memory", footer: "A sleeping Space keeps its tabs; each page loads again when you choose it. Spaces on screen, tabs playing audio and split panes never sleep.") {
                ChromiumSettingsPicker(title: "Sleep inactive Spaces after", symbol: "moon.zzz", selection: model.binding(\.spaceSleep)) {
                    ForEach(SpaceSleepInterval.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
            }
            PanelGroup(title: "Extras") { extrasRows }
            PanelGroup(title: "Library recent files", footer: "Hover Library to preview recent Media Library items and completed downloads. Files stay on this Mac.") { recentRows }
            ChromiumSettingsGroupTitle(title: "Websites", detail: "What pages can do and how they are shown.")
            PanelGroup(title: "Page features", footer: "Copied links leave out tracking parameters such as utm_source and fbclid.") { websiteRows }
            PanelGroup(title: "Web content", footer: "JavaScript, zoom and font changes: " + ChromiumSettingsTiming.nextPage.lowercased()) { contentRows }
            ChromiumSettingsGroupTitle(title: "Model and data", detail: "Your local model, imports and a way back to defaults.")
            PanelGroup(title: "Local model") {
                ChromiumSettingsAction(title: ChromiumAdvancedSummary.assistant(endpoint: model.values.assistantEndpoint, model: model.values.assistantModel),
                                       symbol: "cpu", button: "Edit…") { showPane(.powerups) }
            }
            PanelGroup(title: "Your data") { dataRows }
            ChromiumSettingsGroupTitle(title: "Browser engine settings", detail: "Chrome's own settings pages, which Flare does not replace. Each opens in a new tab.")
            PanelGroup(title: "Chrome pages", footer: "Pages such as Passwords and Extensions are Chrome's own; their look and wording are not Flare's.") { engineRows }
        }
    }

    @ViewBuilder private var extrasRows: some View {
        ChromiumSettingsToggle(title: "Play Flare sound effects", symbol: "speaker.wave.2", isOn: model.binding(\.soundEffects))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Haptics while dragging tabs", subtitle: "Needs a Force Touch trackpad.", symbol: "hand.tap", isOn: model.binding(\.reorderHaptics))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Hold ⌘Q to quit", subtitle: "Off: ⌘Q quits immediately.", symbol: "power", isOn: model.binding(\.warnBeforeQuitting))
    }

    @ViewBuilder private var recentRows: some View {
        ChromiumSettingsToggle(title: "Show recent files on Library hover", isOn: model.binding(\.libraryRecentFiles))
        PanelGroupDivider(tiled: false)
        ChromiumSettingsToggle(title: "Images", isOn: model.binding(\.libraryRecentImages))
        PanelGroupDivider(tiled: false)
        ChromiumSettingsToggle(title: "PDF documents", isOn: model.binding(\.libraryRecentPDFs))
        PanelGroupDivider(tiled: false)
        ChromiumSettingsToggle(title: "Videos", isOn: model.binding(\.libraryRecentVideos))
        PanelGroupDivider(tiled: false)
        ChromiumSettingsToggle(title: "Other downloaded files", isOn: model.binding(\.libraryRecentOtherFiles))
    }

    @ViewBuilder private var navigationRows: some View {
        ChromiumSettingsToggle(title: "Keep videos playing in Picture in Picture when you switch tabs", symbol: "pip", isOn: model.binding(\.automaticPictureInPicture))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Restore tabs from the previous session", subtitle: "When off, ordinary tabs move to the Archive at launch. " + ChromiumSettingsTiming.nextLaunch, symbol: "arrow.counterclockwise", isOn: model.binding(\.restorePreviousSession))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Swipe to go back and forward", symbol: "hand.point.left", isOn: model.binding(\.navigationGestures))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Drag the window from the top of webpages", symbol: "macwindow", isOn: model.binding(\.dragWindowFromPageTop))
    }

    @ViewBuilder private var websiteRows: some View {
        ChromiumSettingsToggle(title: "Link to highlighted text when copying", subtitle: "Copy URL (⇧⌘C) copies a link that scrolls to the highlight.", symbol: "quote.bubble", isOn: model.binding(\.sharedQuotes))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Apply Site Styles to websites", symbol: "wand.and.stars", isOn: model.binding(\.boostsEnabled))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Allow websites to read your theme colors", subtitle: "Pages see your Space’s colors as CSS variables. Never in private windows.", symbol: "paintpalette", isOn: model.binding(\.shareThemeWithWebsites))
    }

    @ViewBuilder private var contentRows: some View {
        ChromiumSettingsToggle(title: "Enable JavaScript on websites", symbol: "curlybraces", isOn: model.binding(\.javaScriptEnabled))
        PanelGroupDivider()
        ChromiumSettingsPicker(title: "Default zoom", symbol: "plus.magnifyingglass", selection: model.binding(\.defaultZoom)) {
            ForEach(ChromiumAdvancedSummary.zoomChoices(including: model.values.defaultZoom), id: \.self) { Text("\(Int(($0 * 100).rounded()))%").tag($0) }
        }
        PanelGroupDivider()
        ChromiumSettingsPicker(title: "Minimum font size", symbol: "textformat.size", selection: model.binding(\.minimumFontSize)) {
            ForEach([0.0, 9, 12, 14, 16, 18, 24, 32], id: \.self) { Text($0 == 0 ? "Website default" : "\(Int($0)) points").tag($0) }
        }
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Allow Web Inspector", symbol: "hammer", isOn: model.binding(\.developerTools))
        PanelGroupDivider()
        ChromiumSettingsToggle(title: "Developer Mode bar", subtitle: "Shortcuts for reloading and inspecting pages on localhost and .local sites.", symbol: "hammer.circle", isOn: model.binding(\.developerModeBar))
    }

    @ViewBuilder private var dataRows: some View {
        ChromiumSettingsAction(title: "Import", subtitle: "Bring bookmarks and tabs from another browser.", symbol: "square.and.arrow.down", button: "Import…") { model.open("import") }
        PanelGroupDivider()
        ChromiumSettingsAction(title: "Downloads", subtitle: "Resume or reveal downloaded files.", symbol: "arrow.down.circle", button: "Show Downloads") { model.open("downloads") }
        PanelGroupDivider()
        ChromiumSettingsAction(title: "Restore Default Settings", subtitle: "Resets preferences and themes. Tabs, Spaces and saved pages remain.", symbol: "arrow.uturn.backward", button: "Restore…", kind: .destructive) { restoreDefaults() }
    }

    @ViewBuilder private var engineRows: some View {
        PanelItemRow(title: "Open Chrome Settings", subtitle: "The full settings page of the browser engine inside Flare.", symbol: ChromiumEnginePage.settings.symbol) {
            Button("Open Chrome Settings") { model.open(ChromiumEnginePage.settings.rawValue) }.buttonStyle(PanelActionStyle(kind: .primary))
        }
        ForEach(ChromiumEnginePage.rows, id: \.self) { page in
            PanelGroupDivider()
            ChromiumSettingsAction(title: page.title, symbol: page.symbol, button: "Open") { model.open(page.rawValue) }
        }
    }

    private func restoreDefaults() {
        let alert = NSAlert()
        alert.messageText = "Restore default settings?"
        alert.informativeText = "Resets preferences and themes. Tabs, Spaces and saved pages remain."
        alert.alertStyle = .warning
        alert.addButton(withTitle: "Cancel")
        alert.addButton(withTitle: "Restore").hasDestructiveAction = true
        guard ChromiumRestorePrompt.confirmed(alert.runModal()) else { return }
        model.update { $0 = AppSettings() }
        if model.error == nil { model.toasts.show("Default settings restored") }
    }
}

/// Cancel is the default button of the Restore Default Settings alert, so Return never resets by accident.
enum ChromiumRestorePrompt {
    static func confirmed(_ response: NSApplication.ModalResponse) -> Bool { response == .alertSecondButtonReturn }
}

enum ChromiumAdvancedSummary {
    static func assistant(endpoint: String, model: String) -> String {
        let host = endpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        return (host.isEmpty ? "No server set" : host) + " · " + (model.isEmpty ? "no model" : model)
    }

    static func zoomChoices(including current: Double) -> [Double] { Array(Set(AppSettings.zoomPresets + [current])).sorted() }
}
