import AppKit
import SwiftUI
import Translation

@available(macOS 15.0, *)
@MainActor
final class PageTranslationPanelModel: ObservableObject {
    let content: PageTranslationModel
    @Published var source = "auto"
    @Published var target = "en"
    @Published var languages: [String] = []
    @Published var configuration: TranslationSession.Configuration?
    @Published var rememberSite = false
    @Published var preferenceError: String?
    /// Where the page is and which Profile's site choices apply to it right now; nil when the owner keeps no such check.
    typealias Site = () -> (url: URL?, sites: SitePreferencesModel?)
    private let current: Site?
    private weak var sites: SitePreferencesModel?
    private var siteURL: URL?
    private var generation = 0
    init(content: PageTranslationModel, current: Site? = nil) {
        self.content = content; self.current = current
        let site = current?()
        sites = site?.sites; siteURL = site?.url
        if let choice = sites?.values(for: siteURL).translation {
            source = choice.source; target = choice.target; rememberSite = true
        }
    }
    func start() {
        preferenceError = nil
        if let current {
            let now = current()
            guard WebOrigin(url: now.url) == WebOrigin(url: siteURL), now.sites === sites else {
                preferenceError = "The page or Profile changed. Reopen Translate Page to choose its languages."; return
            }
            if let sites, !sites.update(for: siteURL, { $0.translation = rememberSite ? PageTranslationPreference(source: source, target: target).sanitized : nil }) {
                preferenceError = sites.error ?? "Couldn’t save the translation preference."; return
            }
        }
        var config = configuration ?? TranslationSession.Configuration()
        config.source = source == "auto" ? nil : Locale.Language(identifier: source)
        config.target = Locale.Language(identifier: target)
        config.invalidate()
        configuration = config
    }
    func cancel() { generation += 1; content.cancel(); configuration = nil }
    func refresh() async {
        let operation = generation
        await content.restore()
        guard operation == generation, !Task.isCancelled, !content.isTranslated else { return }
        start()
    }
    func loadLanguages() async {
        let available = await LanguageAvailability().supportedLanguages
        guard !Task.isCancelled else { return }
        languages = Self.pickerLanguages(available)
        // The person's first preferred language, by its base language ("English", not "English (Latin, Australia)").
        let preferred = Locale.preferredLanguages.first.flatMap { Locale.Language(identifier: $0).languageCode }
            ?? Locale.current.language.languageCode
        func match(_ id: String) -> String? {
            let code = Locale.Language(identifier: id).languageCode
            return languages.contains(id) ? id : languages.first { Locale.Language(identifier: $0).languageCode == code }
        }
        target = (rememberSite ? match(target) : nil) ?? (preferred.flatMap { match($0.identifier) }) ?? languages.first ?? "en"
        if source != "auto" { source = match(source) ?? "auto" }
    }
    /// One entry per language: its base code, or code and script where a language has several scripts (Chinese), so regions
    /// and the "Latin" script no longer appear in the names.
    static func pickerLanguages(_ available: [Locale.Language]) -> [String] {
        var scripts: [String: Set<String>] = [:]
        for language in available {
            guard let code = language.languageCode?.identifier else { continue }
            scripts[code, default: []].insert(language.maximalIdentifier.split(separator: "-").dropFirst().first { $0.count == 4 }.map(String.init) ?? "")
        }
        var ids: [String] = []
        for (code, set) in scripts {
            let named = set.filter { !$0.isEmpty }
            if named.count > 1 { ids += named.map { "\(code)-\($0)" } } else { ids.append(code) }
        }
        return ids.sorted { title($0).localizedStandardCompare(title($1)) == .orderedAscending }
    }
    static func title(_ id: String) -> String { Locale.current.localizedString(forIdentifier: id) ?? id }
    func title(_ id: String) -> String { Self.title(id) }
}

@available(macOS 15.0, *)
struct PageTranslationPanel: View {
    @ObservedObject var model: PageTranslationPanelModel
    @ObservedObject private var content: PageTranslationModel
    let pageTitle: String
    init(model: PageTranslationPanelModel, pageTitle: String) { self.model = model; content = model.content; self.pageTitle = pageTitle }
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(pageTitle).font(.headline).lineLimit(2)
            if model.languages.isEmpty { ProgressView("Loading languages…").controlSize(.small) }
            else { HStack {
                Picker("From", selection: $model.source) {
                    Text("Detect Language").tag("auto")
                    ForEach(model.languages, id: \.self) { Text(model.title($0)).tag($0) }
                }
                Picker("To", selection: $model.target) {
                    ForEach(model.languages, id: \.self) { Text(model.title($0)).tag($0) }
                }
            }.disabled(content.isWorking || content.isTranslated) }
            Toggle("Remember languages for this site", isOn: $model.rememberSite).disabled(content.isWorking)
            if let error = model.preferenceError { Text(error).font(.caption).foregroundStyle(.secondary) }
            if let message = content.message { Text(message).font(.system(size: 12)).fixedSize(horizontal: false, vertical: true) }
            Text("Translation runs on this Mac. macOS may ask to download languages. Forms, code, images and embedded pages keep their original text. Language choices are saved only when you press Translate.")
                .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                if content.isWorking { ProgressView().controlSize(.small); Button("Cancel") { model.cancel() } }
                Spacer()
                if content.isTranslated {
                    Button("Refresh Translation") { Task { await model.refresh() } }.disabled(content.isWorking)
                    Button("Restore Original") { Task { await content.restore() } }.disabled(content.isWorking)
                } else {
                    Button("Translate Page") { model.start() }.disabled(content.isWorking || model.languages.isEmpty || model.source == model.target)
                        .keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(20).frame(width: 460).fixedSize(horizontal: false, vertical: true)
        .task { await model.loadLanguages() }
        .translationTask(model.configuration) { session in
            await content.translate { segments in
                let batch = segments.map { TranslationSession.Request(sourceText: $0.text, clientIdentifier: $0.id) }
                return try await session.translations(from: batch).map { PageTranslationSegment(id: $0.clientIdentifier ?? "", text: $0.targetText) }
            }
        }
        .onDisappear { model.cancel() }
    }
}
