// Optional native translation proof. Never requests or downloads a language pack.
import AppKit
import Translation
import WebKit

_ = NSApplication.shared
NSApp.setActivationPolicy(.prohibited)
var finished = false
var exitStatus: Int32 = 2
Task { @MainActor in
    defer { finished = true }
    guard #available(macOS 26.0, *) else { print("UNAVAILABLE: Headless translation proof needs macOS 26; the app uses translationTask on macOS 15+."); return }
    let availability = LanguageAvailability()
    let languages = await availability.supportedLanguages
    print("SUPPORTED LANGUAGE COUNT: \(languages.count)")
    for (from, to, text) in [("en", "fr", "The train leaves tomorrow at nine in the morning."), ("fr", "en", "Le train part demain à neuf heures du matin."), ("en", "de", "The train leaves tomorrow at nine in the morning.")] {
        let source = Locale.Language(identifier: from), target = Locale.Language(identifier: to)
        let status = await availability.status(from: source, to: target)
        print("PAIR \(from)→\(to): \(status)")
        guard status == .installed else { continue }
        do {
            let session = TranslationSession(installedSource: source, target: target)
            let result = try await session.translations(from: [.init(sourceText: text, clientIdentifier: "fixture")])
            guard result.count == 1, result.first?.clientIdentifier == "fixture", let answer = result.first?.targetText, !answer.isEmpty, answer != text else { print("FAILED: Native response missing or unchanged."); exitStatus = 1; return }
            print("NATIVE TRANSLATION: \(answer)")
            let config = WKWebViewConfiguration(); config.websiteDataStore = .nonPersistent()
            let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600), configuration: config)
            let page = PageTranslationModel(); page.bind(view)
            view.loadHTMLString("<p id='sentence'>" + text + "</p><pre>const original = true;</pre>", baseURL: URL(string: "http://127.0.0.1:1/translation"))
            for _ in 0..<100 {
                if !view.isLoading && view.url != nil { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            await page.translate { segments in
                let responses = try await session.translations(from: segments.map { .init(sourceText: $0.text, clientIdentifier: $0.id) })
                return responses.map { .init(id: $0.clientIdentifier ?? "", text: $0.targetText) }
            }
            guard page.isTranslated else { print("FAILED: Page pipeline: \(page.message ?? "no status")"); exitStatus = 1; return }
            let rendered = try await view.evaluateJavaScript("document.querySelector('#sentence').textContent") as? String
            guard rendered == answer else { print("FAILED: Translated DOM does not match native response."); exitStatus = 1; return }
            await page.restore()
            let restored = try await view.evaluateJavaScript("document.querySelector('#sentence').textContent") as? String
            guard !page.isTranslated && restored == text else { print("FAILED: Original page was not restored."); exitStatus = 1; return }
            print("PAGE PIPELINE OK: Native translation changed the real WKWebView and Restore returned the original text")
            print("LIVE TRANSLATION OK: existing language packs; no download requested")
            exitStatus = 0
        } catch { print("FAILED: \(error.localizedDescription)"); exitStatus = 1 }
        return
    }
    print("UNAVAILABLE: No tested installed language pair. No download requested.")
}
let deadline = Date().addingTimeInterval(60)
while !finished && Date() < deadline { _ = RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05)) }
if !finished { print("UNAVAILABLE: Native framework did not finish within 60 seconds.") }
exit(exitStatus)
