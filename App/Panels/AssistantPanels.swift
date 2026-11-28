import AppKit
import Combine
import SwiftUI

/// Ask on Page for the Chromium preview: the shared `AssistantView` and `AssistantModel` in a window. Page text is read
/// by the native shell with CEF's own text reader (no script runs in the page), freshly for each question, and only
/// when the user asks. `capture` asks native code for the front page; it answers through `deliver` with the same token.
@MainActor
final class ChromiumAskPanel: NSObject, NSWindowDelegate {
    private static var shared: ChromiumAskPanel?

    let window: NSWindow
    let model = AssistantModel()
    private let settings: () -> AppSettings
    private let capture: (UInt64) -> Void
    private var token: UInt64 = 0
    private var question = ""
    private var watchers: Set<AnyCancellable> = []

    static func show(settings: @escaping () -> AppSettings, capture: @escaping (UInt64) -> Void) {
        if let shared { shared.window.makeKeyAndOrderFront(nil); return }
        let created = ChromiumAskPanel(settings: settings, capture: capture)
        shared = created
        created.window.center()
        created.window.makeKeyAndOrderFront(nil)
        fputs("Flare: ask window opened\n", stderr)
    }

    /// Native code's answer to `capture`. A stale token (an older question) is ignored.
    static func deliver(token: UInt64, title: String, url: String, text: String) {
        guard let panel = shared, token == panel.token else { return }
        let values = panel.settings()
        guard values.askPageEnabled else { return }
        fputs("Flare: ask page captured \(text.count) characters\n", stderr)
        panel.model.ask(pageTitle: title, pageURL: url, pageText: text, endpoint: values.assistantEndpoint,
                        model: values.assistantModel, question: panel.question)
    }

    static func close() { shared?.window.close() }

    /// The find bar's text carried over as the question being typed; nothing is asked.
    static func setDraft(_ question: String) { shared?.model.question = question }
    static var draft: String? { shared?.model.question }

    /// Runtime checks: the same path as the Ask button.
    static func askForTest(_ question: String) { shared?.ask(question) }

    private init(settings: @escaping () -> AppSettings, capture: @escaping (UInt64) -> Void) {
        self.settings = settings
        self.capture = capture
        window = PanelChrome.make(.utility, theme: PanelSpaceTheme.active())
        super.init()
        watchers.insert(PanelChrome.followSpaceTheme(window))
        window.title = "Ask on Page"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = PanelWindow.hosting(ChromiumAssistantView(model: model) { [weak self] question in self?.ask(question) })
        ChromiumKeyLoop.configure(window)
        // Outcomes are logged so runtime checks can follow them; the window shows them to the person.
        model.$answer.dropFirst().filter { !$0.isEmpty }.sink { fputs("Flare: ask answered: \($0.prefix(200))\n", stderr) }.store(in: &watchers)
        model.$error.compactMap { $0 }.sink { fputs("Flare: ask failed: \($0.prefix(200))\n", stderr) }.store(in: &watchers)
    }

    private func ask(_ question: String) {
        guard settings().askPageEnabled else { return }
        self.question = question
        token &+= 1
        model.cancel()
        capture(token)
    }

    func windowWillClose(_ notification: Notification) {
        model.cancel()
        token &+= 1
        if Self.shared === self { Self.shared = nil }
    }
}

/// Link summaries for the Chromium preview: "Summarize Link" in a link's context menu shows the shared
/// `LinkSummaryCard` in a small panel over the window. The link is fetched without cookies and summarized by the
/// local model, as in the WebKit app; only public http(s) links are fetched.
@MainActor
final class ChromiumLinkSummaryPanel: NSObject, NSWindowDelegate {
    private static var shared: ChromiumLinkSummaryPanel?

    let window: NSPanel
    let model = LinkSummaryModel()
    private var watchers: Set<AnyCancellable> = []
    /// Set while the window closes, when dismissing the summary must not close it again.
    private var closing = false

    /// Returns why the link was not summarized, or nil once the panel shows it.
    static func show(_ raw: String, trigger: LinkSummaryTrigger = .shiftHover, over parent: NSWindow?, settings: @escaping () -> AppSettings) -> String? {
        guard settings().linkSummaries else { return "Link summaries are off." }
        guard let url = LinkSummaryRules.fetchable(raw) else { return "That link can't be fetched for a summary." }
        let panel = shared ?? ChromiumLinkSummaryPanel(settings: settings)
        shared = panel
        // Near the top of the browser window, kept on its screen.
        if let parent, let visible = (parent.screen ?? NSScreen.main)?.visibleFrame {
            let frame = parent.frame, size = panel.window.frame.size
            let x = min(max(frame.midX - size.width / 2, visible.minX), visible.maxX - size.width)
            let y = min(max(frame.maxY - 110 - size.height, visible.minY), visible.maxY - size.height)
            panel.window.setFrameOrigin(NSPoint(x: x, y: y))
        } else { panel.window.center() }
        panel.window.orderFront(nil)
        panel.model.request(url.absoluteString, trigger: trigger)
        fputs("Flare: link summary opened \(url.absoluteString)\n", stderr)
        return nil
    }

    static func close() { shared?.window.close() }

    private init(settings: @escaping () -> AppSettings) {
        // An NSPanel, not a PanelNSWindow: a summary opened by hovering a link must not take the keyboard from the page.
        window = NSPanel(contentRect: NSRect(origin: .zero, size: ChromiumLinkSummaryView.size), styleMask: [.titled, .closable, .utilityWindow],
                         backing: .buffered, defer: false)
        super.init()
        PanelChrome.dress(window, kind: .utility, theme: PanelSpaceTheme.active())
        watchers.insert(PanelChrome.followSpaceTheme(window))
        window.title = "Link Summary"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.delegate = self
        model.generate = { system, prompt in
            let values = settings()
            return await AssistantClient.generateWithLocalModel(endpoint: values.assistantEndpoint, model: values.assistantModel,
                                                                system: system, prompt: prompt)
        }
        // PanelWindow.hosting: the first click on the inactive panel reaches its control (a plain NSHostingView dropped it).
        window.contentView = PanelWindow.hosting(ChromiumLinkSummaryView(model: model).panelSpaceThemedRoot())
        ChromiumKeyLoop.configure(window)
        model.$phase.sink { [weak self] phase in
            switch phase {
            case .ready(_, _, let summary): fputs("Flare: link summary ready: \(summary.prefix(200))\n", stderr)
            case .failed(_, let message): fputs("Flare: link summary failed: \(message.prefix(200))\n", stderr)
            // The card's own close button dismisses the summary; the panel goes with it.
            case .idle: if let self, !self.closing, self.window.isVisible { self.window.close() }
            default: break
            }
        }.store(in: &watchers)
    }

    func windowWillClose(_ notification: Notification) {
        closing = true
        model.dismiss()
        closing = false
        if Self.shared === self { Self.shared = nil }
    }
}

/// Ask on Page in the themed panel kit: the shared `AssistantModel` with the controls of the shared `AssistantView` (question,
/// Ask, Summarize page, Cancel, answer, error). Nothing is sent until a button is pressed. The question sits in one card with
/// its actions; the answer, or what to do first, in the space below.
private struct ChromiumAssistantView: View {
    @ObservedObject var model: AssistantModel
    let onAsk: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: "Ask on Page", subtitle: "Ask your local model about the page in front.")
            VStack(alignment: .leading, spacing: 14) {
                AskQuestionCard(model: model, onAsk: onAsk)
                AskOutput(model: model, onAsk: onAsk)
                    .frame(maxHeight: .infinity, alignment: .top)
                PanelHelpText("Page text is sent only when you ask, to your configured loopback server. Answers can be wrong.")
            }
            .padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, 16)
        }
        .panelSpaceThemedRoot()
        .panelAnimation(model.error)
        .panelAnimation(model.answer)
    }
}

private struct AskQuestionCard: View {
    @ObservedObject var model: AssistantModel
    let onAsk: (String) -> Void
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            TextField("Ask about this page", text: $model.question, axis: .vertical)
                .textFieldStyle(.plain).font(.system(size: 14)).lineLimit(1...5).focused($focused)
                .onSubmit { if model.canAsk { onAsk(model.question) } }
            HStack(spacing: 8) {
                Button { onAsk(AssistantDefaults.summarizeQuestion) } label: { Label("Summarize page", systemImage: "text.alignleft") }
                    .buttonStyle(PanelActionStyle(kind: .secondary, compact: true)).disabled(model.isLoading)
                Spacer(minLength: 8)
                if let hint = ChromiumAssistantCopy.askBlocker(question: model.question, loading: model.isLoading) {
                    Text(hint).font(PanelKitType.help).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(1)
                }
                if model.isLoading {
                    ProgressView().controlSize(.small).accessibilityLabel("Asking the local model")
                    Button("Cancel") { model.cancel() }.buttonStyle(PanelActionStyle(kind: .plain, compact: true))
                }
                Button("Ask") { onAsk(model.question) }
                    .buttonStyle(PanelActionStyle(kind: .primary, compact: true)).keyboardShortcut(.defaultAction).disabled(!model.canAsk)
            }
        }
        .padding(12)
        .panelSoftCard()
        .onAppear { focused = true }
    }
}

private struct AskOutput: View {
    @ObservedObject var model: AssistantModel
    let onAsk: (String) -> Void

    var body: some View {
        if let error = model.error {
            PanelNotice(kind: .error, text: error)
        } else if !model.answer.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if let answered = model.answered { AskSource(answered: answered) }
                    Text(verbatim: model.answer).font(.system(size: 13.5)).lineSpacing(3).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            }
            .panelSoftCard()
        } else if model.isLoading {
            PanelEmptyBlock(symbol: "ellipsis.bubble", title: "Reading the page…", message: "Your local model is answering.")
        } else {
            PanelEmptyBlock(symbol: "text.bubble", title: "Ask anything about this page",
                            message: "Try “What are the key points?” or summarize the whole page.")
        }
    }
}

/// Where an answer came from: the page and the model, in one quiet line each.
private struct AskSource: View {
    let answered: AssistantModel.Answered
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(answered.pageTitle).font(PanelKitType.rowTitle).lineLimit(1)
            Text(ChromiumAssistantCopy.source(answered)).font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(2)
        }
        .accessibilityElement(children: .combine)
    }
}

/// Pure presentation rules of the assistant windows.
enum ChromiumAssistantCopy {
    /// Why Ask is unavailable: nothing typed. Nil while a question is out (the progress and Cancel say so) or when it can go.
    static func askBlocker(question: String, loading: Bool) -> String? {
        loading || !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : "Type a question to ask."
    }

    /// "example.com · llama3", noting a page that was cut to the model's limit.
    static func source(host: String?, url: String, model: String, truncated: Bool, limit: Int) -> String {
        var text = "\(host ?? url) · \(model)"
        if truncated { text += " · first \(limit.formatted()) characters" }
        return text
    }

    static func source(_ answered: AssistantModel.Answered) -> String {
        source(host: URL(string: answered.pageURL)?.host, url: answered.pageURL, model: answered.model,
               truncated: answered.pageTruncated, limit: AssistantLimits.maxPageCharacters)
    }
}

/// The link summary in the themed kit: the shared `LinkSummaryModel`'s loading, ready and failed states, with the card's
/// close button (Esc), in the summary window.
private struct ChromiumLinkSummaryView: View {
    @ObservedObject var model: LinkSummaryModel
    static let size = NSSize(width: 480, height: 260)

    var body: some View {
        switch model.phase {
        case .idle: EmptyView()
        case .loading(let url): card(url: url, title: url.host ?? url.absoluteString) { PanelLoading(text: "Summarizing…") }
        case .ready(let url, let title, let summary):
            card(url: url, title: title) {
                ScrollView {
                    Text(summary).font(.system(size: 13.5)).lineSpacing(3).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .failed(let url, let message):
            card(url: url, title: url.host ?? url.absoluteString) { PanelNotice(kind: .warning, text: message) }
        }
    }

    private func card<Content: View>(url: URL, title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            PanelTitleBar(title: title, subtitle: url.host ?? url.absoluteString, symbol: "sparkles") {
                Button { model.dismiss() } label: { Image(systemName: "xmark") }
                    .buttonStyle(PanelActionStyle(kind: .plain, compact: true)).keyboardShortcut(.cancelAction)
                    .help("Close (Esc)").accessibilityLabel("Close summary")
            }
            content().padding(.horizontal, PanelKitMetric.gutter)
            Spacer(minLength: 0)
        }
        .padding(.bottom, 16)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Link summary")
    }
}
