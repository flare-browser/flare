import AppKit
import Combine
import SwiftUI
import Translation

/// Native side of a page evaluation (DevTools `Runtime.evaluate` on the page being translated): runs `expression`, then calls
/// `done(success, resultJSON, doneContext)` exactly once on the main thread. `resultJSON` is the protocol's reply object.
public typealias FlareEvaluateDone = @convention(c) (Bool, UnsafePointer<CChar>?, UnsafeMutableRawPointer?) -> Void
public typealias FlareEvaluateCallback = @convention(c) (UnsafePointer<CChar>?, FlareEvaluateDone?, UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Void
/// True while the page is still the loaded web page the translation was opened for.
public typealias FlarePageReadyCallback = @convention(c) (UnsafeMutableRawPointer?) -> Bool

/// One evaluation waiting for the page's answer. The first of the answer and the timeout wins; a late answer is ignored.
@MainActor
private final class ChromiumEvaluation {
    var continuation: CheckedContinuation<Result<Any, Error>, Never>?
    var timeout: Task<Void, Never>?
    func finish(_ result: Result<Any, Error>) {
        timeout?.cancel(); timeout = nil
        continuation?.resume(returning: result); continuation = nil
    }
}

/// The Chromium page as a translation host. The page's text is read and replaced by the same scripts the WebKit app runs
/// (`PageTranslationScripts`); they run through DevTools in the page's own world, since Chromium's embedding API has no
/// isolated world to give them, so the replaced text is checked against the text that was read before anything changes.
@MainActor
final class ChromiumTranslationHost: PageTranslationHost {
    private let evaluate: FlareEvaluateCallback
    private let ready: FlarePageReadyCallback
    private let context: UnsafeMutableRawPointer?
    init(evaluate: @escaping FlareEvaluateCallback, ready: @escaping FlarePageReadyCallback, context: UnsafeMutableRawPointer?) {
        self.evaluate = evaluate; self.ready = ready; self.context = context
    }

    var canTranslate: Bool { ready(context) }

    func call(_ body: String, arguments: [String: String]) async -> Result<Any, Error> {
        let script = PageTranslationScripts.wrapped(body, arguments: arguments)
        let evaluation = ChromiumEvaluation()
        return await withCheckedContinuation { continuation in
            evaluation.continuation = continuation
            evaluation.timeout = Task { @MainActor [weak evaluation] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard !Task.isCancelled else { return }
                evaluation?.finish(.failure(FailureReason("The page did not respond to the script in time.")))
            }
            let box = Unmanaged.passRetained(evaluation).toOpaque()
            script.withCString { source in
                evaluate(source, { success, json, boxed in
                    guard let boxed else { return }
                    let evaluation = Unmanaged<ChromiumEvaluation>.fromOpaque(boxed).takeRetainedValue()
                    MainActor.assumeIsolated { evaluation.finish(ChromiumTranslationHost.value(success: success, json: json.map { String(cString: $0) })) }
                }, box, context)
            }
        }
    }

    /// The script's value from a `Runtime.evaluate` reply; a thrown exception or a missing value is a failure, never a result.
    nonisolated static func value(success: Bool, json: String?) -> Result<Any, Error> {
        guard success, let json, let object = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any],
              object["exceptionDetails"] == nil, let result = object["result"] as? [String: Any], let value = result["value"] else {
            return .failure(FailureReason("The page could not provide text for translation."))
        }
        return .success(value)
    }
}

/// Translate Page for the Chromium preview: the Apple Translation window of the WebKit app, over the page's text read through
/// the host above, with the page's per-site language choice saved in the page's profile.
@MainActor
enum ChromiumTranslationPanel {
    private static var shown: ChromiumTranslationWindow?
    /// Runtime checks: a translation run with a stand-in translator, so no system translation or download is involved.
    private static var testModel: PageTranslationModel?

    static func show(title: String, url: URL?, sites: SitePreferencesModel, host: ChromiumTranslationHost) -> Bool {
        guard #available(macOS 15.0, *) else { return false }
        shown?.window.close()
        let panel = ChromiumTranslationWindow(title: title, url: url, sites: sites, host: host)
        shown = panel
        panel.window.center()
        ChromiumPanelFocus.present(panel.window)
        return true
    }

    static func didClose(_ panel: ChromiumTranslationWindow) { if shown === panel { shown = nil } }
    static func closeAll() { shown?.window.close(); testModel?.unbind(); testModel = nil }

    static func state() -> [String: Any] {
        guard let shown else { return ["open": false] }
        return ["open": true, "visible": shown.window.isVisible, "title": shown.pageTitle, "message": shown.message ?? NSNull(),
                "translated": shown.translated]
    }

    /// Runtime checks: "translate" prefixes every text segment with "[fr] " through the production host and model; "restore"
    /// puts the originals back. The reply is JSON of the model's state.
    static func test(_ action: String, host: ChromiumTranslationHost, report: @escaping (String) -> Void) {
        let model = testModel ?? PageTranslationModel()
        testModel = model
        // One host for the whole run: binding another would end the translation under test, as a navigation does.
        if model.host == nil { model.bind(host: host) }
        Task { @MainActor in
            if action == "translate" {
                await model.translate { segments in segments.map { PageTranslationSegment(id: $0.id, text: "[fr] " + $0.text) } }
            } else if action == "restore" {
                await model.restore()
            }
            let reply: [String: Any] = ["translated": model.isTranslated, "working": model.isWorking, "message": model.message ?? NSNull()]
            report(String(decoding: (try? JSONSerialization.data(withJSONObject: reply)) ?? Data("{}".utf8), as: UTF8.self))
        }
    }
}

@MainActor
final class ChromiumTranslationWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let pageTitle: String
    private let cancel: () -> Void
    private let content: PageTranslationModel
    private var themeWatch: AnyCancellable?
    var message: String? { content.message }
    var translated: Bool { content.isTranslated }

    @available(macOS 15.0, *)
    init(title: String, url: URL?, sites: SitePreferencesModel, host: ChromiumTranslationHost) {
        pageTitle = title
        content = PageTranslationModel()
        content.bind(host: host)
        let model = PageTranslationPanelModel(content: content) { (url, sites) }
        cancel = { model.cancel() }
        window = PanelChrome.make(.dialog, theme: PanelSpaceTheme.active())
        super.init()
        window.title = "Translate Page"
        window.isReleasedWhenClosed = false
        window.delegate = self
        // PanelHostingView takes the click that brings the window forward (a plain NSHostingController view swallowed it).
        // Its default sizing is kept on purpose: the window follows the content's height as notices come and go.
        let host = PanelHostingView(rootView: ChromiumTranslationPanelView(model: model, pageTitle: title))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        themeWatch = PanelChrome.followSpaceTheme(window)
        ChromiumKeyLoop.configure(window)
    }

    func windowWillClose(_ notification: Notification) {
        cancel()
        ChromiumTranslationPanel.didClose(self)
    }
}

/// The Translate Page window's content in the themed panel kit: the same model, controls and behaviour as the shared
/// `PageTranslationPanel` (languages, remember-for-this-site, Translate, Refresh, Restore, Cancel).
@available(macOS 15.0, *)
private struct ChromiumTranslationPanelView: View {
    @ObservedObject var model: PageTranslationPanelModel
    @ObservedObject private var content: PageTranslationModel
    let pageTitle: String
    init(model: PageTranslationPanelModel, pageTitle: String) { self.model = model; content = model.content; self.pageTitle = pageTitle }

    static let width: CGFloat = 480

    var body: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: pageTitle.isEmpty ? "Translate Page" : pageTitle, subtitle: "Translation runs on this Mac.", symbol: "character.bubble")
            VStack(alignment: .leading, spacing: 14) {
                TranslationLanguages(model: model, content: content)
                if let error = model.preferenceError { PanelNotice(kind: .warning, text: error) }
                if let message = content.message { PanelNotice(kind: .info, text: message) }
                TranslationActions(model: model, content: content)
            }
            .padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, PanelKitMetric.gutter)
        }
        .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
        .panelSpaceThemedRoot()
        .panelAnimation(content.message)
        .panelAnimation(model.preferenceError)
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

@available(macOS 15.0, *)
private struct TranslationLanguages: View {
    @ObservedObject var model: PageTranslationPanelModel
    @ObservedObject var content: PageTranslationModel
    private var locked: Bool { content.isWorking || content.isTranslated }

    var body: some View {
        PanelGroup(title: "Languages", footer: "macOS may ask to download languages. Forms, code, images and embedded pages keep their original text. Language choices are saved when you press Translate.") {
            if model.languages.isEmpty {
                PanelItemRow(title: "Loading languages…", symbol: "text.bubble") { ProgressView().controlSize(.small) }
            } else {
                PanelItemRow(title: "From", symbol: "text.bubble") {
                    Picker("From", selection: $model.source) {
                        Text("Detect Language").tag("auto")
                        ForEach(model.languages, id: \.self) { Text(model.title($0)).tag($0) }
                    }.labelsHidden().frame(width: 220).disabled(locked)
                }
                PanelGroupDivider()
                PanelItemRow(title: "To", symbol: "arrow.right") {
                    Picker("To", selection: $model.target) {
                        ForEach(model.languages, id: \.self) { Text(model.title($0)).tag($0) }
                    }.labelsHidden().frame(width: 220).disabled(locked)
                }
            }
            PanelGroupDivider()
            PanelItemRow(title: "Remember for this site", symbol: "bookmark") {
                Toggle("Remember languages for this site", isOn: $model.rememberSite).toggleStyle(PanelKitSwitchStyle()).labelsHidden()
                    .accessibilityLabel("Remember languages for this site")
                    .disabled(content.isWorking)
            }
        }
    }
}

/// Why Translate Page is unavailable, pure; nil when it can run.
enum ChromiumTranslationRules {
    static func blocker(languagesLoaded: Bool, source: String, target: String) -> String? {
        if !languagesLoaded { return "Waiting for the language list…" }
        return source == target ? PanelReason.chooseTwoLanguages : nil
    }
}

@available(macOS 15.0, *)
private struct TranslationActions: View {
    @ObservedObject var model: PageTranslationPanelModel
    @ObservedObject var content: PageTranslationModel
    @Environment(\.colorScheme) private var scheme
    private var blocker: String? {
        content.isTranslated || content.isWorking ? nil
            : ChromiumTranslationRules.blocker(languagesLoaded: !model.languages.isEmpty, source: model.source, target: model.target)
    }

    var body: some View {
        HStack(spacing: 8) {
            if content.isWorking {
                ProgressView().controlSize(.small)
                Button("Cancel") { model.cancel() }.buttonStyle(PanelActionStyle(kind: .plain))
            }
            if let blocker { Text(blocker).font(PanelKitType.help).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(2) }
            Spacer()
            if content.isTranslated {
                Button("Refresh Translation") { Task { await model.refresh() } }.buttonStyle(PanelActionStyle(kind: .secondary))
                    .disabled(content.isWorking)
                Button("Restore Original") { Task { await content.restore() } }.buttonStyle(PanelActionStyle(kind: .primary))
                    .disabled(content.isWorking)
            } else {
                Button("Translate Page") { model.start() }
                    .buttonStyle(PanelActionStyle(kind: .primary))
                    .disabled(content.isWorking || model.languages.isEmpty || model.source == model.target)
                    .keyboardShortcut(.defaultAction)
            }
        }
    }
}

// MARK: C entry points

@_cdecl("FlareLayoutCloseTranslation")
public func flareLayoutCloseTranslation() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumTranslationPanel.closeAll() }
}

@_cdecl("FlareLayoutTranslationState")
public func flareLayoutTranslationState() -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread else { return nil }
    let state = MainActor.assumeIsolated { ChromiumTranslationPanel.state() }
    guard let data = try? JSONSerialization.data(withJSONObject: state), let text = String(data: data, encoding: .utf8) else { return nil }
    return strdup(text)
}

/// Runtime checks: runs "translate" or "restore" on the page through the production host with a stand-in translator.
/// `report(json)` runs once on the main thread.
public typealias FlareTranslationReport = @convention(c) (UnsafePointer<CChar>?) -> Void

@_cdecl("FlareLayoutTranslationTest")
public func flareLayoutTranslationTest(_ action: UnsafePointer<CChar>?, _ evaluate: FlareEvaluateCallback?, _ ready: FlarePageReadyCallback?,
                                     _ context: UnsafeMutableRawPointer?, _ report: FlareTranslationReport?) -> Bool {
    guard Thread.isMainThread, let action, let evaluate, let ready, let report else { return false }
    let name = String(cString: action)
    guard name == "translate" || name == "restore" else { return false }
    MainActor.assumeIsolated {
        ChromiumTranslationPanel.test(name, host: ChromiumTranslationHost(evaluate: evaluate, ready: ready, context: context)) { json in
            json.withCString { report($0) }
        }
    }
    return true
}

/// Opens the system translation popover for `text` over `parent` (a borrowed NSWindow, may be NULL).
@_cdecl("FlareLayoutTranslateSelection")
public func flareLayoutTranslateSelection(_ text: UnsafePointer<CChar>?, _ parent: UnsafeMutableRawPointer?) -> Bool {
    guard Thread.isMainThread, let text else { return false }
    let selected = String(cString: text).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !selected.isEmpty else { return false }
    let window = parent.map { Unmanaged<NSWindow>.fromOpaque($0).takeUnretainedValue() }
    return MainActor.assumeIsolated {
        guard TranslateSelection.isAvailable else { return false }
        TranslateSelection.show(String(selected.prefix(4_000)), near: window)
        return true
    }
}
