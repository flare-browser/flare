import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

/// Panels Flare opens come up key and accept the click that first reaches them: a window that opened behind or without
/// becoming key made its first click vanish (traffic lights grey, controls dead).
@MainActor
enum ChromiumPanelFocus {
    static func present(_ window: NSWindow) {
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.orderFrontRegardless()
        // A sheet belongs to its window; bringing the window forward brings the sheet with it.
        if let sheet = window.attachedSheet { sheet.makeKeyAndOrderFront(nil) }
    }
}

/// The one first-mouse hosting view is `PanelHostingView` (PanelStyle.swift); this name stays for the popovers that host without `PanelWindow.hosting`.
typealias ChromiumFirstMouseHostingView<Content: View> = PanelHostingView<Content>

/// Chromium window for the Site Styles stored with this data root: import a shared `.flareboost` file, switch Site Styles on or
/// off, write or edit their CSS, delete them. It keeps no copy; every action goes through the layout owner and the list reloads afterwards.
/// A Site Style's JavaScript runs at document start in an isolated world, only while the Site Style and its own JavaScript switch are on.
@MainActor
enum ChromiumBoostsPanel {
    private static var panel: ChromiumBoostsWindow?

    static func show(entries: @escaping () -> [ChromiumBoostInfo], problem: @escaping () -> String?,
                     toggle: @escaping (UUID, Bool) -> String?, toggleScript: @escaping (UUID, Bool) -> String?, delete: @escaping (UUID) -> String?,
                     importFile: @escaping (URL) -> String?, save: @escaping ChromiumBoostsWindow.Save) {
        if let panel { panel.reload(); ChromiumPanelFocus.present(panel.window); return }
        let created = ChromiumBoostsWindow(entries: entries, problem: problem, toggle: toggle, toggleScript: toggleScript, delete: delete, importFile: importFile, save: save)
        panel = created
        created.window.center()
        ChromiumPanelFocus.present(created.window)
        fputs("Flare: site styles window opened\n", stderr)
    }

    /// Starts or stops picking an element on the page the editor was opened for. The page-side work belongs to native
    /// code; this only records that a pick is under way and where its answer goes.
    static var pickStart: (() -> Bool)?
    static var pickCancel: (() -> Void)?
    /// The site whose page `pickStart` picks on. Pick on Page is offered only while the open draft is for that site: a draft
    /// for another site, opened later from the list, would otherwise take a selector from the first site's page.
    static var pickSite: String?
    static var canPick: Bool { pickStart != nil && pickSite != nil && panel?.model.editor?.saveSite == pickSite }

    static func togglePick() {
        guard let panel, panel.model.editor != nil else { return }
        if panel.model.picking { pickCancel?(); panel.model.picking = false; return }
        guard canPick else { return }
        panel.model.editor?.selectorProblem = nil
        panel.model.picking = pickStart?() == true
        if !panel.model.picking { panel.model.editor?.selectorProblem = "Open the page this Site Style is for, then pick again." }
    }

    /// The answer of a pick: a selector (already validated by the layout owner), a failure message, or neither when cancelled.
    static func picked(selector: String?, problem: String?) {
        guard let panel, panel.model.picking else { return }
        panel.model.picking = false
        if let selector { panel.model.editor?.addPicked(selector) }
        else if let problem { panel.model.editor?.selectorProblem = problem }
        // The click that ended the pick went to the page's window, which is now in front: bring the Site Styles window and its sheet back.
        ChromiumPanelFocus.present(panel.window)
    }

    static func editorState() -> String {
        let editor = panel?.model.editor
        let object: [String: Any] = ["open": editor != nil, "picking": panel?.model.picking ?? false,
                                     "hidden": editor?.composition.style.hidden ?? [], "problem": editor?.selectorProblem ?? NSNull(),
                                     "canPick": canPick]
        return (try? JSONSerialization.data(withJSONObject: object)).map { String(decoding: $0, as: UTF8.self) } ?? "{}"
    }

    static func editSite(_ site: WebOrigin) -> Bool {
        guard let panel else { return false }
        if let draft = panel.model.editor {
            if draft.saveSite == site.description { return true }
            panel.model.problem = "Finish or cancel the open Site Style before editing another site."
            return false
        }
        if let entry = panel.model.entries.first(where: { $0.origin == site.description }) {
            panel.model.editor = ChromiumBoostDraft(boost: entry.id, name: entry.name, site: entry.origin, css: entry.css, js: entry.js, hasScript: entry.hasScript)
        } else {
            panel.model.editor = ChromiumBoostDraft(site: site.description, fixedSite: site.description)
        }
        ChromiumPanelFocus.present(panel.window)
        return true
    }

    static func didClose(_ closed: ChromiumBoostsWindow) { if panel === closed { panel = nil } }
    static func close() { panel?.window.close() }
}

@MainActor
final class ChromiumBoostsModel: ObservableObject {
    @Published var entries: [ChromiumBoostInfo] = []
    @Published var problem: String?
    /// The open editor sheet, if any. Its own problem line keeps a refused save from closing it.
    @Published var editor: ChromiumBoostDraft? {
        // Closing the editor ends a pick it started.
        didSet { if editor == nil, picking { picking = false; ChromiumBoostsPanel.pickCancel?() } }
    }
    @Published var picking = false
    @Published var confirmsDiscard = false
}

@MainActor
final class ChromiumBoostsWindow: NSObject, NSWindowDelegate {
    /// Saves a new (nil id) or edited Site Style; returns the problem when it is refused.
    typealias Save = (UUID?, String, String, String, String) -> String?
    let window: NSWindow
    let model = ChromiumBoostsModel()
    private let entries: () -> [ChromiumBoostInfo]
    private let problem: () -> String?
    private var themeWatch: AnyCancellable?

    init(entries: @escaping () -> [ChromiumBoostInfo], problem: @escaping () -> String?,
         toggle: @escaping (UUID, Bool) -> String?, toggleScript: @escaping (UUID, Bool) -> String?, delete: @escaping (UUID) -> String?, importFile: @escaping (URL) -> String?, save: @escaping Save) {
        self.entries = entries
        self.problem = problem
        PanelSpaceTheme.shared.refresh()
        window = PanelChrome.make(.wide, theme: PanelSpaceTheme.shared.theme)
        super.init()
        themeWatch = PanelChrome.followSpaceTheme(window)
        window.title = "Site Styles"
        window.isReleasedWhenClosed = false
        window.delegate = self
        let actions = ChromiumBoostsView.Actions(
            toggle: { [weak self] id, on in self?.finish(toggle(id, on)) },
            toggleScript: { [weak self] id, on in self?.finish(toggleScript(id, on)) },
            delete: { [weak self] id in self?.finish(delete(id)) },
            importFile: { [weak self] in self?.chooseFile(importFile) },
            newBoost: { [weak self] in self?.model.editor = ChromiumBoostDraft() },
            edit: { [weak self] entry in
                self?.model.editor = ChromiumBoostDraft(boost: entry.id, name: entry.name, site: entry.origin, css: entry.css, js: entry.js, hasScript: entry.hasScript)
            },
            save: { [weak self] in self?.saveEditor(save) })
        window.contentView = PanelWindow.hosting(ChromiumBoostsView(model: model, actions: actions))
        ChromiumKeyLoop.configure(window)
        reload()
    }

    func reload() {
        model.entries = entries()
        if let stored = problem() { model.problem = stored }
    }

    private func finish(_ message: String?) {
        model.problem = message
        reload()
    }

    private func saveEditor(_ save: Save) {
        guard let draft = model.editor else { return }
        if let message = save(draft.boost, draft.name, draft.saveSite, draft.css, draft.js) {
            model.editor?.problem = message
            return
        }
        model.editor = nil
        finish(nil)
    }

    private func chooseFile(_ importFile: @escaping (URL) -> String?) {
        let open = NSOpenPanel()
        open.canChooseDirectories = false
        open.allowsMultipleSelection = false
        if let type = UTType(filenameExtension: BoostTransfer.fileExtension) { open.allowedContentTypes = [type, .json] }
        open.beginSheetModal(for: window) { [weak self] response in
            guard response == .OK, let url = open.url else { return }
            MainActor.assumeIsolated { self?.finish(importFile(url)) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        if model.picking { model.picking = false; ChromiumBoostsPanel.pickCancel?() }
        ChromiumBoostsPanel.didClose(self)
    }
}

private struct ChromiumBoostsView: View {
    struct Actions {
        let toggle: (UUID, Bool) -> Void
        let toggleScript: (UUID, Bool) -> Void
        let delete: (UUID) -> Void
        let importFile: () -> Void
        let newBoost: () -> Void
        let edit: (ChromiumBoostInfo) -> Void
        let save: () -> Void
    }
    @ObservedObject var model: ChromiumBoostsModel
    let actions: Actions

    var body: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: "Site Styles", subtitle: "Restyle the sites you choose. A Site Style's JavaScript runs only when you switch it on.",
                          symbol: "paintbrush.pointed") {
                HStack(spacing: 8) {
                    Button("Import…") { actions.importFile() }.buttonStyle(PanelActionStyle(kind: .secondary))
                        .accessibilityLabel("Import a Site Style from a file")
                    Button("New Site Style") { actions.newBoost() }.buttonStyle(PanelActionStyle(kind: .primary))
                }
            }
            .accessibilitySortPriority(3)
            if model.entries.isEmpty && model.problem == nil {
                PanelEmptyBlock(symbol: "paintbrush.pointed", title: "No Site Styles yet",
                                message: "Write one with New Site Style, or import a .flareboost file shared from Flare.",
                                actionTitle: "New Site Style", action: actions.newBoost)
                    .frame(maxHeight: .infinity)
            } else {
                ScrollView { list }.scrollIndicators(.automatic)
            }
        }
        .panelSpaceThemedRoot()
        .panelAnimation(model.problem)
        .sheet(item: $model.editor) { _ in
            ChromiumBoostVisualEditor(model: model, save: actions.save)
                .interactiveDismissDisabled(model.editor?.isDirty == true || model.picking)
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
            if let problem = model.problem { PanelNotice(kind: .warning, text: problem) }
            if !model.entries.isEmpty {
                PanelGroup(title: model.entries.count == 1 ? "1 Site Style" : "\(model.entries.count) Site Styles") {
                    ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, entry in
                        if index > 0 { PanelGroupDivider() }
                        ChromiumBoostRow(entry: entry, actions: actions)
                    }
                }
            }
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 2).padding(.bottom, PanelKitMetric.gutter + 8)
    }
}

/// One Site Style: a neutral tile, its name and site, the JavaScript and on/off switches (kit switches in the Space accent, not
/// the system accent), edit and delete. Red is only on the delete glyph.
private struct ChromiumBoostRow: View {
    let entry: ChromiumBoostInfo
    let actions: ChromiumBoostsView.Actions

    var body: some View {
        PanelItemRow(title: entry.name, subtitle: ChromiumBoostCopy.detail(entry), symbol: entry.enabled ? "paintbrush.pointed.fill" : "paintbrush.pointed") {
            HStack(spacing: 10) {
                if entry.hasScript {
                    Toggle("JS", isOn: Binding(get: { entry.runsScript }, set: { actions.toggleScript(entry.id, $0) }))
                        .toggleStyle(PanelKitSwitchStyle(showsLabel: true, compact: true))
                        .help("Run this Site Style's JavaScript on its site, at document start")
                        .accessibilityLabel("\(entry.name) JavaScript on")
                }
                Toggle("On", isOn: Binding(get: { entry.enabled }, set: { actions.toggle(entry.id, $0) }))
                    .toggleStyle(PanelKitSwitchStyle())
                    .accessibilityLabel("\(entry.name) on")
                Button { actions.edit(entry) } label: { Image(systemName: "pencil") }
                    .buttonStyle(PanelIconButtonStyle()).help("Edit Site Style")
                    .accessibilityLabel("Edit \(entry.name)")
                Button { ChromiumBoostCopy.deleteConfirmation(entry).ask { actions.delete(entry.id) } } label: { Image(systemName: "trash") }
                    .buttonStyle(PanelIconButtonStyle(destructive: true)).help("Delete Site Style")
                    .accessibilityLabel("Delete \(entry.name)")
            }
        }
    }
}

/// Pure presentation rules of the Site Styles window.
enum ChromiumBoostCopy {
    /// Deleting a Site Style removes its CSS and script for good, so it asks first (Cancel is the default).
    static func deleteConfirmation(_ entry: ChromiumBoostInfo) -> PanelConfirmation {
        PanelConfirmation(title: "Delete “\(entry.name)”?", message: "Its styles\(entry.hasScript ? " and JavaScript" : "") are removed from \(entry.origin). This can't be undone.",
                          confirmTitle: "Delete Site Style")
    }

    /// The line under a Site Style's name: its site, and whether its JavaScript runs when it has any.
    static func detail(_ entry: ChromiumBoostInfo) -> String {
        entry.hasScript ? "\(entry.origin) · JavaScript \(entry.runsScript ? "on" : "off")" : entry.origin
    }
}
