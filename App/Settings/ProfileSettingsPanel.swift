import AppKit
import Combine
import SwiftUI

/// What the Profile Settings window shows: the profiles, each one's own choices, and Flare's settings they fall back to.
struct ChromiumProfileSettingsData {
    var profiles: [BrowserProfile]
    var flare: AppSettings
    var problem: String? = nil
}

/// Profile changes the window can ask for. Each returns a refusal to show, or nil once the change is saved. Absent while the
/// owner has not connected them, in which case the window only edits settings.
struct ChromiumProfileEditing {
    var create: (String) -> String?
    var rename: (UUID, String) -> String?
    var delete: (UUID) -> String?
}

/// Profile Settings for the Chromium preview (Tools ▸ Profile Settings…): the WebKit app's per-profile form, over the layout
/// owner's profiles. Every change goes back through `set`, which validates it and saves the shared profiles document, so the
/// profile's windows use it for their next download, search and New Document.
@MainActor
enum ChromiumProfileSettingsPanel {
    private static var shown: ChromiumProfileSettingsWindow?

    static func show(load: @escaping () -> ChromiumProfileSettingsData, set: @escaping (UUID, String, String?) -> String?,
                     editing: ChromiumProfileEditing? = nil) {
        if let shown { shown.model.reload(); shown.window.makeKeyAndOrderFront(nil); return }
        let panel = ChromiumProfileSettingsWindow(load: load, set: set, editing: editing)
        shown = panel
        panel.window.center()
        panel.window.makeKeyAndOrderFront(nil)
    }

    static func didClose(_ panel: ChromiumProfileSettingsWindow) { if shown === panel { shown = nil } }
    static func closeAll() { shown?.window.close() }

    /// Runtime checks: whether the window is open and what it shows.
    static func state() -> [String: Any] {
        guard let shown else { return ["open": false] }
        return ["open": true, "visible": shown.window.isVisible, "profiles": shown.model.profiles.map(\.name),
                "selected": shown.model.selected?.uuidString ?? NSNull(), "problem": shown.model.problem ?? NSNull()]
    }
}

/// A name being typed for a new profile (`id` nil) or for an existing one.
struct ChromiumProfileNameDraft: Equatable {
    var id: UUID?
    var name: String
}

@MainActor
final class ChromiumProfileSettingsModel: ObservableObject {
    @Published private(set) var profiles: [BrowserProfile] = []
    @Published private(set) var flare = AppSettings()
    @Published var selected: UUID?
    @Published var problem: String?
    @Published var draft: ChromiumProfileNameDraft?
    /// The profile whose deletion is being confirmed (the alert sheet is up).
    @Published var confirmingDelete: UUID?
    /// Shows the Delete Profile confirmation; the window installs it.
    var confirmDelete: ((BrowserProfile) -> Void)?
    private let load: () -> ChromiumProfileSettingsData
    private let set: (UUID, String, String?) -> String?
    let editing: ChromiumProfileEditing?

    init(load: @escaping () -> ChromiumProfileSettingsData, set: @escaping (UUID, String, String?) -> String?, editing: ChromiumProfileEditing? = nil) {
        self.load = load; self.set = set; self.editing = editing
        reload()
    }

    func beginNew() { problem = nil; draft = ChromiumProfileNameDraft(id: nil, name: "") }
    func beginRename(_ profile: BrowserProfile) { problem = nil; draft = ChromiumProfileNameDraft(id: profile.id, name: profile.name) }

    /// Saves the typed name; the draft stays open with the refusal shown when the owner refuses it.
    func commitDraft() {
        guard let draft, let editing else { return }
        let name = draft.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { problem = "Give the profile a name."; return }
        let known = Set(profiles.map(\.id))
        problem = draft.id.map { editing.rename($0, name) } ?? editing.create(name)
        if problem != nil { return }
        self.draft = nil
        reload()
        if draft.id == nil, let made = profiles.last(where: { !known.contains($0.id) }) { selected = made.id }
    }

    func askDelete(_ profile: BrowserProfile) {
        guard editing != nil else { return }
        confirmDelete?(profile)
    }

    func delete(_ id: UUID) {
        confirmingDelete = nil
        guard let editing else { return }
        problem = editing.delete(id)
        if draft?.id == id { draft = nil }
        reload()
    }

    var current: BrowserProfile? { profiles.first { $0.id == selected } }

    func reload() {
        let data = load()
        profiles = data.profiles; flare = data.flare
        if let problem = data.problem { self.problem = problem }
        if !profiles.contains(where: { $0.id == selected }) { selected = profiles.first?.id }
    }

    /// Applies a form edit to the selected profile, one setting at a time; the first refusal stops and is shown.
    func apply(_ change: (inout ProfileSettings) -> Void) {
        guard let profile = current else { return }
        let before = profile.settings ?? ProfileSettings()
        var next = before
        change(&next)
        problem = nil
        for (key, value) in before.changes(to: next) {
            if let refusal = set(profile.id, key.rawValue, value) { problem = refusal; break }
        }
        reload()
    }
}

@MainActor
final class ChromiumProfileSettingsWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let model: ChromiumProfileSettingsModel
    private var themeWatch: AnyCancellable?

    init(load: @escaping () -> ChromiumProfileSettingsData, set: @escaping (UUID, String, String?) -> String?, editing: ChromiumProfileEditing?) {
        model = ChromiumProfileSettingsModel(load: load, set: set, editing: editing)
        PanelSpaceTheme.shared.refresh()
        window = PanelChrome.make(.form, theme: PanelSpaceTheme.shared.theme)
        super.init()
        themeWatch = PanelChrome.followSpaceTheme(window)
        window.title = "Profile Settings"
        window.isReleasedWhenClosed = false
        window.delegate = self
        model.confirmDelete = { [weak self] profile in self?.confirmDelete(profile) }
        window.contentView = PanelWindow.hosting(ChromiumProfileSettingsView(model: model) { [weak self] in self?.window.close() })
        ChromiumKeyLoop.configure(window)
    }

    /// An alert sheet whose default button is Cancel: Return never deletes a profile; Delete Profile must be clicked.
    private func confirmDelete(_ profile: BrowserProfile) {
        guard window.attachedSheet == nil else { return }
        model.confirmingDelete = profile.id
        let alert = ChromiumProfileDeleteAlert.make(name: profile.name)
        alert.window.appearance = window.appearance
        alert.beginSheetModal(for: window) { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                if response == ChromiumProfileDeleteAlert.deleteResponse, self.model.confirmingDelete == profile.id { self.model.delete(profile.id) }
                else { self.model.confirmingDelete = nil }
            }
        }
    }

    func windowWillClose(_ notification: Notification) { ChromiumProfileSettingsPanel.didClose(self) }
}

/// Pure presentation rules of the Profile Settings panel.
enum ChromiumProfileCopy {
    /// The letter on a profile's card: its first character, uppercased; "?" for a blank name.
    static func initial(_ name: String) -> String {
        name.trimmingCharacters(in: .whitespacesAndNewlines).first.map { String($0).uppercased() } ?? "?"
    }

    /// The line under a profile's name on its card.
    static func cardDetail(ownSettings count: Int) -> String {
        count == 0 ? "Follows Flare" : "\(count) own setting\(count == 1 ? "" : "s")"
    }

    static let nameNeeded = "Enter a name to continue."
    static let resetTitle = "Use Flare's settings?"
    static func resetMessage(name: String, count: Int) -> String {
        "“\(name)” drops its \(count == 1 ? "1 own setting" : "\(count) own settings") and follows Flare's settings again."
    }

    static let footnote = "Search, suggestions, downloads and New Document apply to this profile's windows; archiving applies to its Spaces."
}

/// The Delete Profile confirmation. Cancel is the first button, so it is the default one (Return); Delete Profile has no
/// key equivalent and is marked destructive, so only a click deletes.
enum ChromiumProfileDeleteAlert {
    static let title = "Delete this profile?"
    static let buttons: [(title: String, keyEquivalent: String)] = [("Cancel", "\r"), ("Delete Profile", "")]
    /// The button Escape triggers: Cancel (the first). Neither Return nor Escape ever reaches Delete Profile.
    static let escapeIndex = 0
    /// Delete Profile is the second button.
    static let deleteResponse = NSApplication.ModalResponse.alertSecondButtonReturn

    static func message(_ name: String) -> String {
        "“\(name)” goes away and its Spaces return to Default. Its cookies, sign-ins and site data are removed now, or the next time Flare starts if a window used it."
    }

    @MainActor
    static func make(name: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message(name)
        for spec in buttons {
            let button = alert.addButton(withTitle: spec.title)
            button.keyEquivalent = spec.keyEquivalent
        }
        alert.buttons.last?.hasDestructiveAction = true
        return alert
    }
}

/// The one Delete Profile confirmation for every caller: Profile Settings builds it in Swift, the sidebar's native shell
/// (Profile menu ▸ Delete…) takes it from here. Cancel is the default (Return), Escape cancels, only a click on Delete
/// Profile deletes. The caller owns the returned alert (a +1 reference).
@_cdecl("FlareMakeProfileDeleteAlert")
public func flareMakeProfileDeleteAlert(_ name: UnsafePointer<CChar>?) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread else { return nil }
    let shown = name.map { String(cString: $0) } ?? "this profile"
    var alert: UnsafeMutableRawPointer?
    MainActor.assumeIsolated { alert = Unmanaged.passRetained(ChromiumProfileDeleteAlert.make(name: shown)).toOpaque() }
    return alert
}

private struct ChromiumProfileSettingsView: View {
    @ObservedObject var model: ChromiumProfileSettingsModel
    let close: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: "Profile Settings", subtitle: "Each profile follows Flare's settings unless you choose otherwise.", symbol: "person.crop.circle") {
                if model.editing != nil && !model.profiles.isEmpty {
                    Button("New Profile") { model.beginNew() }.buttonStyle(PanelActionStyle(kind: .secondary)).disabled(model.draft != nil)
                }
            }
            .accessibilitySortPriority(3)
            if model.profiles.isEmpty && model.draft == nil { empty } else { ScrollView { column }.scrollIndicators(.automatic) }
        }
        .panelSpaceThemedRoot()
        .panelAnimation(model.problem)
        .onExitCommand { if model.draft != nil { model.draft = nil; model.problem = nil } else { close() } }
    }

    private var empty: some View {
        PanelEmptyBlock(symbol: "person.2", title: "No profiles yet",
                        message: model.editing != nil
                            ? "A profile keeps its own sign-ins, history and settings. The Default profile follows Flare's settings."
                            : "Right-click a Space and choose Profile ▸ New Profile. The Default profile follows Flare's settings.",
                        actionTitle: model.editing != nil ? "New Profile" : nil, action: { model.beginNew() })
            .frame(maxHeight: .infinity)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
            if let draft = model.draft { ChromiumProfileNameEditor(model: model, draft: draft) }
            // Scrollbar shown: with many profiles the row runs past the window, and nothing else says so.
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(spacing: 10) { ForEach(model.profiles) { ChromiumProfileCard(model: model, profile: $0) } }.padding(2).padding(.bottom, 8)
            }
            if let problem = model.problem { PanelNotice(kind: .warning, text: problem) }
            if let profile = model.current {
                if model.editing != nil && model.draft == nil { manage(profile) }
                ChromiumProfileSettingsForm(name: profile.name, own: profile.settings ?? ProfileSettings(), flare: model.flare,
                                            update: { change in model.apply(change) }, close: close)
            }
            PanelHelpText(ChromiumProfileCopy.footnote).padding(.horizontal, 4)
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 2).padding(.bottom, PanelKitMetric.gutter + 8)
        .frame(maxWidth: PanelMetric.formMeasure, alignment: .leading)
        .frame(maxWidth: .infinity)
    }

    /// Rename and delete for the profile being edited. Delete asks first, with Cancel as the default button.
    private func manage(_ profile: BrowserProfile) -> some View {
        PanelGroup(title: "Manage") {
            PanelItemRow(title: "“\(profile.name)”", subtitle: "Deleting returns its Spaces to Default and removes its saved data.", symbol: "person.crop.circle") {
                HStack(spacing: 8) {
                    Button("Rename…") { model.beginRename(profile) }.buttonStyle(PanelActionStyle(kind: .secondary))
                    Button("Delete…") { model.askDelete(profile) }.buttonStyle(PanelActionStyle(kind: .destructive))
                        .accessibilityLabel("Delete \(profile.name)")
                }
            }
        }
    }
}

/// One card per profile: an initial, its name and how far it departs from Flare's settings. The selected card is raised with a
/// neutral border (no accent, no red); selecting one edits it below.
private struct ChromiumProfileCard: View {
    @ObservedObject var model: ChromiumProfileSettingsModel
    let profile: BrowserProfile
    @Environment(\.colorScheme) private var scheme
    @StateObject private var hovering = Flag()

    private var count: Int {
        guard let own = profile.settings else { return 0 }
        return ChromiumProfileSettingKey.allCases.filter { own.chosenValue($0) != nil }.count
    }

    var body: some View {
        let selected = profile.id == model.selected
        let shape = RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous)
        Button { model.selected = profile.id } label: {
            HStack(spacing: 10) {
                Text(ChromiumProfileCopy.initial(profile.name)).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Color.primary.opacity(0.8))
                    .frame(width: 30, height: 30).background(Circle().fill(PanelInk.wash(scheme)))
                VStack(alignment: .leading, spacing: 2) {
                    Text(profile.name).font(PanelKitType.rowTitle).lineLimit(1)
                    Text(ChromiumProfileCopy.cardDetail(ownSettings: count)).font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12).padding(.vertical, 10).frame(width: 190, alignment: .leading)
            .background(shape.fill(fill(selected)))
            .overlay(shape.strokeBorder(selected ? Color.primary.opacity(scheme == .dark ? 0.34 : 0.24) : PanelInk.cardStroke(scheme),
                                        lineWidth: selected ? 1.5 : 0.5))
            .shadow(color: .black.opacity(selected ? (scheme == .dark ? 0.25 : 0.08) : 0), radius: 3, y: 1)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .modifier(PanelFocusRing(radius: PanelKitMetric.cardRadius))
        .onHover { hovering.on = $0 }
        .accessibilityLabel("Profile \(profile.name)")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            if model.editing != nil {
                Button("Rename…") { model.beginRename(profile) }
                Button("Delete…") { model.selected = profile.id; model.askDelete(profile) }
            }
        }
    }

    private func fill(_ selected: Bool) -> Color {
        if selected { return scheme == .dark ? Color.white.opacity(0.14) : Color.white }
        return hovering.on ? PanelInk.wash(scheme) : PanelInk.card(scheme)
    }
}

/// The name field shown while creating or renaming: Return saves, Escape cancels.
private struct ChromiumProfileNameEditor: View {
    @ObservedObject var model: ChromiumProfileSettingsModel
    let draft: ChromiumProfileNameDraft

    var body: some View {
        let binding = Binding(get: { model.draft?.name ?? "" }, set: { model.draft?.name = $0 })
        PanelGroup(title: draft.id == nil ? "New Profile" : "Rename Profile") {
            HStack(spacing: 8) {
                PanelTextField(placeholder: "Profile name", text: binding, label: "Profile name")
                    .onSubmit { model.commitDraft() }
                Button("Cancel") { model.draft = nil; model.problem = nil }.buttonStyle(PanelActionStyle(kind: .secondary))
                Button(draft.id == nil ? "Create" : "Save") { model.commitDraft() }
                    .buttonStyle(PanelActionStyle(kind: .primary))
                    .disabled(binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 10)
            if binding.wrappedValue.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.problem == nil {
                PanelHelpText(ChromiumProfileCopy.nameNeeded).padding(.horizontal, PanelKitMetric.rowPadding).padding(.bottom, 10)
            }
        }
    }
}

/// A profile's own settings in the panel's design: the WebKit Settings pane's `ProfileSettingsForm`, over the same
/// `ProfileSettings` values. Each choice starts at "Same as Flare" and follows Flare's setting as it changes.
private struct ChromiumProfileSettingsForm: View {
    let name: String
    let own: ProfileSettings
    let flare: AppSettings
    let update: (_ change: (inout ProfileSettings) -> Void) -> Void
    let close: () -> Void

    private func binding<Value>(_ key: WritableKeyPath<ProfileSettings, Value?>) -> Binding<Value?> {
        Binding(get: { own[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } })
    }

    private func onOff(_ value: Bool) -> String { value ? "On" : "Off" }

    private var ownCount: Int {
        [own.searchEngine != nil, own.searchSuggestions != nil, own.autoArchive != nil, own.downloadFolder != nil,
         own.askWhereToSave != nil, own.documentApp != nil].filter { $0 }.count
    }

    private var summary: String {
        let count = ownCount
        return count == 0 ? "Follows all of Flare's settings." : "\(count) setting\(count == 1 ? "" : "s") chosen for this profile."
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
            PanelGroup(title: "“\(name)” settings", footer: "These apply in Spaces that use this profile. Private windows always use Flare's settings.") {
                ChromiumProfileChoiceRow(title: "Search engine", symbol: "magnifyingglass", selection: binding(\.searchEngine)) {
                    Text("Same as Flare (\(flare.searchEngine.displayName))").tag(SearchEngine?.none)
                    ForEach(SearchEngine.allCases, id: \.self) { Text($0.displayName).tag(SearchEngine?.some($0)) }
                }
                PanelGroupDivider()
                ChromiumProfileChoiceRow(title: "Search suggestions", symbol: "text.magnifyingglass", selection: binding(\.searchSuggestions)) {
                    Text("Same as Flare (\(onOff(flare.searchSuggestions)))").tag(Bool?.none)
                    Text("On").tag(Bool?.some(true))
                    Text("Off").tag(Bool?.some(false))
                }
                PanelGroupDivider()
                ChromiumProfileChoiceRow(title: "Archive tabs after", symbol: "archivebox", selection: binding(\.autoArchive)) {
                    Text("Same as Flare (\(flare.autoArchive.displayName))").tag(AutoArchiveInterval?.none)
                    ForEach(AutoArchiveInterval.allCases, id: \.self) { Text($0.displayName).tag(AutoArchiveInterval?.some($0)) }
                }
                PanelGroupDivider()
                PanelItemRow(title: "Download location", subtitle: own.downloadFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Same as Flare", symbol: "folder") {
                    HStack(spacing: 8) {
                        if own.downloadFolder != nil { Button("Same as Flare") { update { $0.downloadFolder = nil } }.buttonStyle(PanelActionStyle(kind: .plain)) }
                        Button("Change…", action: chooseFolder).buttonStyle(PanelActionStyle(kind: .secondary))
                    }
                }
                PanelGroupDivider()
                ChromiumProfileChoiceRow(title: "Ask where to save each file", symbol: "folder.badge.questionmark", selection: binding(\.askWhereToSave)) {
                    Text("Same as Flare (\(onOff(flare.askWhereToSave)))").tag(Bool?.none)
                    Text("On").tag(Bool?.some(true))
                    Text("Off").tag(Bool?.some(false))
                }
            }
            HStack(spacing: 8) {
                Text(summary).font(PanelKitType.help).foregroundStyle(Color.primary.opacity(0.66))
                Spacer(minLength: 8)
                Button("Use Flare's Settings") {
                    PanelConfirmation(title: ChromiumProfileCopy.resetTitle, message: ChromiumProfileCopy.resetMessage(name: name, count: ownCount),
                                      confirmTitle: "Use Flare's Settings").ask { update { $0 = ProfileSettings() } }
                }.buttonStyle(PanelActionStyle(kind: .destructive)).disabled(own.isEmpty)
                Button("Done", action: close).buttonStyle(PanelActionStyle(kind: .primary))
            }
            .padding(.horizontal, 4)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { $0.downloadFolder = url.path }
    }
}

/// A row of the profile form whose trailing control is a menu (tinted by the panel root, not the system accent).
private struct ChromiumProfileChoiceRow<Value: Hashable, Options: View>: View {
    let title: String
    let symbol: String
    @Binding var selection: Value
    @ViewBuilder let options: Options
    var body: some View {
        PanelItemRow(title: title, symbol: symbol) {
            Picker(title, selection: $selection) { options }
                .labelsHidden().fixedSize().frame(minWidth: 0, maxWidth: 220, alignment: .trailing)
        }
    }
}
