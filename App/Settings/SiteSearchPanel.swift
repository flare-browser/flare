import AppKit
import SwiftUI

/// Pure edit rules for the site-search list, over the WebKit app's `SiteSearch` validation (name, unique keyword, an http(s)
/// address with `%s`).
enum ChromiumSiteSearchEdit {
    /// Adds an entry, or replaces the one with id `editing`. The list is unchanged on a failure.
    static func apply(name: String, keyword: String, template: String, editing: UUID?, to list: [SiteSearch]) -> Result<[SiteSearch], FailureReason> {
        if editing == nil, list.count >= SiteSearch.maxCount {
            return .failure(FailureReason("Flare keeps up to \(SiteSearch.maxCount) site searches. Remove one first."))
        }
        let id = editing ?? UUID()
        switch SiteSearch.validate(name: name, keyword: keyword, template: template, id: id, among: list) {
        case .failure(let reason): return .failure(reason)
        case .success(let entry):
            var next = list
            if let at = next.firstIndex(where: { $0.id == id }) { next[at] = entry } else { next.append(entry) }
            return .success(next)
        }
    }

    static func remove(_ id: UUID, from list: [SiteSearch]) -> [SiteSearch] { list.filter { $0.id != id } }
}

/// What Settings ▸ Assistant shows after "Check": the server's answer measured against the chosen model.
enum ChromiumAssistantStatus: Equatable {
    case unchecked
    case checking
    case connected(model: String)
    case notInstalled(model: String, installed: [String])
    case noModels
    case unreachable(String)
    case refused(String)

    var text: String? {
        switch self {
        case .unchecked: return nil
        case .checking: return "Checking…"
        case .connected(let model): return "Connected. “\(model)” is installed."
        case .notInstalled(let model, _) where model.isEmpty: return "Choose one of the models on this server."
        case .notInstalled(let model, let installed):
            return installed.isEmpty ? "Model not installed: “\(model)”." : "Model not installed: “\(model)”. Choose one of the \(installed.count) on this server."
        case .noModels: return "Connected, but the server has no models installed."
        case .unreachable(let why): return "Cannot reach server. \(why)"
        case .refused(let why): return why
        }
    }

    var kind: PanelNoticeKind {
        switch self {
        case .connected: return .success
        case .notInstalled, .noModels: return .warning
        case .unreachable, .refused: return .error
        case .unchecked, .checking: return .info
        }
    }
}

/// Pure rules for the Assistant section: the endpoint is the app's loopback rule (`AssistantEndpoint`), the model name is
/// the request's own check, and a check's outcome is classified once here.
enum ChromiumAssistantRules {
    /// The endpoint as it will be stored (what the person typed, trimmed; empty means the default), or why it is refused.
    static func endpoint(_ raw: String) -> Result<String, FailureReason> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        switch AssistantTarget.parse(text) {
        case .success: return .success(text.isEmpty ? AssistantDefaults.endpoint : text)
        case .failure(let error): return .failure(FailureReason(error.errorDescription ?? "That endpoint is not allowed."))
        }
    }

    static func model(_ raw: String) -> Result<String, FailureReason> {
        switch AssistantRequest.model(raw.trimmingCharacters(in: .whitespacesAndNewlines)) {
        case .success(let name): return .success(name)
        case .failure(let error): return .failure(FailureReason(error.errorDescription ?? "The model name is not valid."))
        }
    }

    /// `ollama list` shows `qwen2.5:3b`, and a bare name means its `:latest`; both spellings find the same model.
    static func isInstalled(_ model: String, in installed: [String]) -> Bool {
        installed.contains(model) || installed.contains(model + ":latest")
    }

    static func status(model: String, result: Result<[String], AssistantError>) -> ChromiumAssistantStatus {
        switch result {
        case .success(let installed):
            if installed.isEmpty { return .noModels }
            return isInstalled(model, in: installed) ? .connected(model: model) : .notInstalled(model: model, installed: installed)
        case .failure(.invalidEndpoint(let why)): return .refused(why)
        case .failure(let error): return .unreachable(error.errorDescription ?? "")
        }
    }
}

/// How the Settings window reaches the layout owner's assistant settings (endpoint and model in `settings.json`).
struct ChromiumAssistantAccess {
    var load: () -> (endpoint: String, model: String)
    /// Stores both; returns the problem when refused or unwritable.
    var save: (_ endpoint: String, _ model: String) -> String?
    /// Lists the server's installed models (loopback only, 2 s).
    var installed: (_ endpoint: String) async -> Result<[String], AssistantError> = { endpoint in
        let session = AssistantClient.makeSession(timeout: 2)
        defer { session.finishTasksAndInvalidate() }
        return await AssistantClient.installedModels(endpoint: endpoint, session: session)
    }
}

/// Settings ▸ Site Search for the Chromium app (Flare ▸ Settings…): the WebKit app's keyword searches, stored in the same
/// `settings.json`. Every change goes through `save`, which the layout owner validates and writes; the command bar reads the
/// owner's list on each query, so a change applies without a relaunch.
@MainActor
enum ChromiumSiteSearchPanel {
    private static var shown: ChromiumSiteSearchWindow?

    static func show(load: @escaping () -> [SiteSearch], save: @escaping ([SiteSearch]) -> String?, assistant: ChromiumAssistantAccess) {
        if let shown { shown.model.reload(); shown.assistant.reload(); shown.window.makeKeyAndOrderFront(nil); return }
        let panel = ChromiumSiteSearchWindow(load: load, save: save, assistant: assistant)
        shown = panel
        panel.window.center()
        panel.window.makeKeyAndOrderFront(nil)
    }

    static func didClose(_ panel: ChromiumSiteSearchWindow) { if shown === panel { shown = nil } }
    static func closeAll() { shown?.window.close() }
}

@MainActor
final class ChromiumSiteSearchModel: ObservableObject {
    @Published private(set) var entries: [SiteSearch] = []
    @Published var name = ""
    @Published var keyword = ""
    @Published var template = ""
    @Published var problem: String?
    /// The entry being edited; nil while adding a new one.
    @Published private(set) var editing: UUID?
    private let load: () -> [SiteSearch]
    private let save: ([SiteSearch]) -> String?

    init(load: @escaping () -> [SiteSearch], save: @escaping ([SiteSearch]) -> String?) {
        self.load = load; self.save = save
        reload()
    }

    func reload() { entries = load() }

    var canSubmit: Bool { !name.isEmpty && !keyword.isEmpty && !template.isEmpty }

    func edit(_ entry: SiteSearch) {
        editing = entry.id
        name = entry.name; keyword = entry.keyword; template = entry.template
        problem = nil
    }

    func clearDraft() {
        editing = nil
        name = ""; keyword = ""; template = ""
        problem = nil
    }

    /// Adds the draft, or saves it over the entry being edited. A refusal (invalid draft or a failed save) is shown and the
    /// draft stays so it can be corrected.
    func submit() {
        switch ChromiumSiteSearchEdit.apply(name: name, keyword: keyword, template: template, editing: editing, to: entries) {
        case .failure(let reason): problem = reason.description
        case .success(let next):
            if let refusal = save(next) { problem = refusal; return }
            reload()
            clearDraft()
        }
    }

    func remove(_ entry: SiteSearch) {
        if let refusal = save(ChromiumSiteSearchEdit.remove(entry.id, from: entries)) { problem = refusal; return }
        reload()
        if editing == entry.id { clearDraft() }
    }
}

/// The Assistant section of Settings: the local server's address and the model name, saved through the layout owner.
/// Editing the address forgets what a check found; editing the model re-reads the last list of installed models.
@MainActor
final class ChromiumAssistantModel: ObservableObject {
    @Published var endpoint = "" { didSet { if endpoint != oldValue { forgetCheck() } } }
    @Published var model = "" { didSet { if model != oldValue { reclassify() } } }
    @Published private(set) var status = ChromiumAssistantStatus.unchecked
    @Published private(set) var installed: [String] = []
    @Published var problem: String?
    @Published private(set) var saved = false
    private let access: ChromiumAssistantAccess
    private var task: Task<Void, Never>?
    private var generation = 0

    init(access: ChromiumAssistantAccess) {
        self.access = access
        reload()
    }

    func reload() {
        let values = access.load()
        endpoint = values.endpoint; model = values.model
        problem = nil; saved = false
    }

    var endpointProblem: String? {
        if case .failure(let reason) = ChromiumAssistantRules.endpoint(endpoint) { return reason.description }
        return nil
    }
    var modelProblem: String? {
        if case .failure(let reason) = ChromiumAssistantRules.model(model) { return reason.description }
        return nil
    }
    var canSave: Bool { endpointProblem == nil && modelProblem == nil }

    func cancel() {
        generation += 1
        task?.cancel(); task = nil
    }

    private func forgetCheck() {
        cancel()
        installed = []; status = .unchecked; saved = false
    }

    private func reclassify() {
        saved = false
        guard !installed.isEmpty else { return }
        status = ChromiumAssistantRules.status(model: model.trimmingCharacters(in: .whitespacesAndNewlines), result: .success(installed))
    }

    /// Lists the server's models and says whether the chosen one is among them.
    func check() {
        cancel()
        if let refusal = endpointProblem { status = .refused(refusal); return }
        status = .checking
        let target = endpoint, chosen = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let current = generation
        task = Task { [weak self, access] in
            let result = await access.installed(target)
            guard !Task.isCancelled, let self, self.generation == current else { return }
            self.task = nil
            if case .success(let names) = result { self.installed = names } else { self.installed = [] }
            self.status = ChromiumAssistantRules.status(model: chosen, result: result)
        }
    }

    func pick(_ name: String) { model = name }

    /// Stores the endpoint and model. A refusal is shown and nothing changes.
    func save() {
        if let refusal = endpointProblem ?? modelProblem { problem = refusal; return }
        guard case .success(let address) = ChromiumAssistantRules.endpoint(endpoint), case .success(let name) = ChromiumAssistantRules.model(model) else { return }
        if let refusal = access.save(address, name) { problem = refusal; saved = false; return }
        problem = nil
        endpoint = address; model = name
        saved = true
    }
}

@MainActor
final class ChromiumSiteSearchWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let model: ChromiumSiteSearchModel
    let assistant: ChromiumAssistantModel

    init(load: @escaping () -> [SiteSearch], save: @escaping ([SiteSearch]) -> String?, assistant access: ChromiumAssistantAccess) {
        model = ChromiumSiteSearchModel(load: load, save: save)
        assistant = ChromiumAssistantModel(access: access)
        window = PanelChrome.make(.form, theme: PanelSpaceTheme.active())
        super.init()
        // Not "Settings": that is the real Settings window's name, and both can be open.
        window.title = ChromiumSiteSearchCopy.windowTitle
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = PanelWindow.hosting(ChromiumSiteSearchView(model: model, assistant: assistant))
        themeObserver = PanelChrome.followSpaceTheme(window)
        ChromiumKeyLoop.configure(window)
    }
    private var themeObserver: Any?

    func windowWillClose(_ notification: Notification) { assistant.cancel(); ChromiumSiteSearchPanel.didClose(self) }
}

/// The Site Search window's words, pure.
enum ChromiumSiteSearchCopy {
    static let windowTitle = "Command Bar and Assistant"
    static let subtitle = "Keyword searches for the command bar, and the local model Powerups use."
    static let assistantFooter = "Ask on Page, link summaries and topic Tidy Tabs use this model on your Mac; nothing is sent until you use one. Only http://127.0.0.1, http://localhost and http://[::1] are accepted."
    static let searchesFooter = "In the command bar, type a keyword, then Space or Tab, then your search."

    static func deleteTitle(_ name: String) -> String { "Delete “\(name)”?" }
    static func deleteMessage(_ keyword: String) -> String { "The keyword “\(keyword)” stops searching this site in the command bar." }

    /// The editor group's title.
    static func editorTitle(editing: Bool) -> String { editing ? "Edit site search" : "Add a site search" }
}

private struct ChromiumSiteSearchView: View {
    @ObservedObject var model: ChromiumSiteSearchModel
    @ObservedObject var assistant: ChromiumAssistantModel

    var body: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: ChromiumSiteSearchCopy.windowTitle, subtitle: ChromiumSiteSearchCopy.subtitle, symbol: "magnifyingglass")
                .accessibilitySortPriority(4)
            ScrollView {
                VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
                    SiteSearchList(model: model)
                    SiteSearchEditor(model: model)
                    SiteSearchAssistant(assistant: assistant)
                }
                .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 2).padding(.bottom, PanelKitMetric.gutter + 8)
                .frame(maxWidth: PanelMetric.formMeasure, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .panelSpaceThemedRoot()
        .panelAnimation(model.problem)
        .panelAnimation(assistant.status)
        .panelAnimation(assistant.installed)
        // Escape leaves an edit first, then closes the window.
        .onExitCommand { if model.editing != nil { model.clearDraft() } else { NSApp.keyWindow?.performClose(nil) } }
    }
}

/// A labelled field row inside a group card: the label in a fixed column, then the field.
private struct SiteSearchField<Field: View>: View {
    let title: String
    @ViewBuilder let field: Field
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme)).frame(width: 64, alignment: .leading)
            field
        }
        .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 8)
        .frame(minHeight: PanelKitMetric.row)
    }
}

private struct SiteSearchList: View {
    @ObservedObject var model: ChromiumSiteSearchModel

    var body: some View {
        PanelGroup(title: "Your searches", footer: model.entries.isEmpty ? nil : ChromiumSiteSearchCopy.searchesFooter) {
            if !model.entries.isEmpty { PanelTag(text: model.entries.count == 1 ? "1 search" : "\(model.entries.count) searches") }
        } content: {
            if model.entries.isEmpty {
                PanelEmptyBlock(symbol: "magnifyingglass", title: "No site searches yet",
                                message: "Add one below, then type its keyword in the command bar to search that site.", compact: true)
            }
            ForEach(Array(model.entries.enumerated()), id: \.element.id) { index, site in
                if index > 0 { PanelGroupDivider(tiled: false) }
                row(site)
            }
        }
    }

    private func row(_ site: SiteSearch) -> some View {
        PanelItemRow(title: site.name, subtitle: site.template) {
            HStack(spacing: 6) {
                PanelTag(text: site.keyword).help("Keyword")
                Button("Edit") { model.edit(site) }.buttonStyle(PanelActionStyle(kind: .plain, compact: true)).accessibilityLabel("Edit \(site.name)")
                Button {
                    PanelConfirmation(title: ChromiumSiteSearchCopy.deleteTitle(site.name), message: ChromiumSiteSearchCopy.deleteMessage(site.keyword),
                                      confirmTitle: "Delete").ask { model.remove(site) }
                } label: { Image(systemName: "trash") }
                    .buttonStyle(PanelActionStyle(kind: .destructive, compact: true)).help("Delete \(site.name)")
                    .accessibilityLabel("Delete \(site.name)")
            }
        }
    }
}

private struct SiteSearchEditor: View {
    @ObservedObject var model: ChromiumSiteSearchModel

    var body: some View {
        // Reading order is the Tab order: name, keyword, address, then the buttons.
        PanelGroup(title: ChromiumSiteSearchCopy.editorTitle(editing: model.editing != nil),
                   footer: "Put %s in the address where the search goes; http and https only.") {
            SiteSearchField(title: "Name") { PanelTextField(placeholder: "Docs", text: $model.name, label: "Search name") }
            PanelGroupDivider(tiled: false)
            SiteSearchField(title: "Keyword") { PanelTextField(placeholder: "doc", text: $model.keyword, label: "Keyword") }
            PanelGroupDivider(tiled: false)
            SiteSearchField(title: "Address") {
                PanelTextField(placeholder: "https://example.com/search?q=%s", text: $model.template, label: "Search address with %s", monospaced: true)
                    .onSubmit { model.submit() }
            }
            if let problem = model.problem { PanelNotice(kind: .error, text: problem).padding(.horizontal, PanelKitMetric.rowPadding).padding(.bottom, 8) }
            HStack(spacing: 8) {
                Spacer()
                if model.editing != nil { Button("Cancel") { model.clearDraft() }.buttonStyle(PanelActionStyle(kind: .secondary)) }
                Button(model.editing == nil ? "Add Search" : "Save") { model.submit() }
                    .buttonStyle(PanelActionStyle(kind: .primary)).disabled(!model.canSubmit)
            }
            .padding(.horizontal, PanelKitMetric.rowPadding).padding(.bottom, 12).padding(.top, 4)
        }
    }
}

private struct SiteSearchAssistant: View {
    @ObservedObject var assistant: ChromiumAssistantModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        PanelGroup(title: "Assistant", footer: ChromiumSiteSearchCopy.assistantFooter) {
            SiteSearchField(title: "Server") {
                PanelTextField(placeholder: AssistantDefaults.endpoint, text: $assistant.endpoint, label: "Local model server address", monospaced: true)
                    .onSubmit { assistant.check() }
            }
            if let refusal = assistant.endpointProblem { notice(.error, refusal) }
            PanelGroupDivider(tiled: false)
            SiteSearchField(title: "Model") {
                HStack(spacing: 8) {
                    PanelTextField(placeholder: AssistantDefaults.model, text: $assistant.model, label: "Model name", monospaced: true)
                        .onSubmit { assistant.save() }
                    Button("Check") { assistant.check() }
                        .buttonStyle(PanelActionStyle(kind: .secondary))
                        .disabled(assistant.status == .checking)
                        .accessibilityLabel("Check connection and list installed models")
                }
            }
            if let refusal = assistant.modelProblem { notice(.error, refusal) }
            if let note = assistant.status.text { notice(assistant.status.kind, note) }
            if !assistant.installed.isEmpty { installed }
            HStack(spacing: 8) {
                if assistant.saved { Text("Saved.").font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme)) }
                Spacer()
                Button("Save") { assistant.save() }
                    .buttonStyle(PanelActionStyle(kind: .primary)).disabled(!assistant.canSave)
                    .accessibilityLabel("Save assistant settings")
            }
            .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 12)
            if let problem = assistant.problem { notice(.error, problem) }
        }
    }

    private func notice(_ kind: PanelNoticeKind, _ text: String) -> some View {
        PanelNotice(kind: kind, text: text).padding(.horizontal, PanelKitMetric.rowPadding).padding(.bottom, 8)
    }

    private var installed: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Installed on this server").font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme))
            PanelFlowLayout {
                ForEach(assistant.installed, id: \.self) { name in
                    Button(name) { assistant.pick(name) }
                        .buttonStyle(PanelChipStyle(active: name == assistant.model.trimmingCharacters(in: .whitespacesAndNewlines)))
                        .accessibilityLabel("Use model \(name)")
                }
            }
        }
        .padding(.horizontal, PanelKitMetric.rowPadding).padding(.bottom, 8)
    }
}
