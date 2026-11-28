import Foundation
import JavaScriptCore

// The engine-neutral translation model through a stand-in page host (no Chromium, no network, no system
// translation), the argument binding the Chromium host relies on, and the DevTools reply parsing.

@MainActor
private final class StandInPage: PageTranslationHost {
    var ready = true
    var calls: [(body: String, arguments: [String: String])] = []
    /// What the page answers for capture, apply and restore.
    var segments: [[String: String]] = [["id": "0", "text": "Hello"], ["id": "1", "text": "Say \"hi\"; alert(1) </script>\u{2028}"]]
    var captureError: String?
    var applyAccepted = true
    var restored = 2
    var canTranslate: Bool { ready }
    func call(_ body: String, arguments: [String: String]) async -> Result<Any, Error> {
        calls.append((body, arguments))
        switch body {
        case PageTranslationScripts.capture:
            if let captureError { return .success(String(decoding: try! JSONSerialization.data(withJSONObject: ["error": captureError]), as: UTF8.self)) }
            let snapshot: [String: Any] = ["token": arguments["token"] ?? "", "segments": segments]
            return .success(String(decoding: try! JSONSerialization.data(withJSONObject: snapshot), as: UTF8.self))
        case PageTranslationScripts.apply: return .success(applyAccepted)
        case PageTranslationScripts.restore: return .success(restored)
        default: return .failure(FailureReason("unexpected script"))
        }
    }
}

@MainActor
func runChromiumTranslationTests() {
    // The wrapped expression binds each argument as data, whatever characters it holds.
    let context = JSContext()!
    let hostile = "\"; throw new Error('ran'); //\u{2028}\\"
    let bound = context.evaluateScript(PageTranslationScripts.wrapped("return token + '|' + output;", arguments: ["token": "t-1", "output": hostile]))
    check(context.exception == nil && bound?.toString() == "t-1|" + hostile, "script arguments reach the page as data, including quotes, backslashes and line separators")
    let many = context.evaluateScript(PageTranslationScripts.wrapped("return typeof token;", arguments: ["token": "x"]))
    check(many?.toString() == "string" && PageTranslationScripts.wrapped("return 1;", arguments: [:]).hasSuffix("})()"), "a script with no arguments is still one self-contained call")

    // Reply parsing: only a returned value is a result.
    func parsed(_ json: String?, _ success: Bool = true) -> Any? { try? ChromiumTranslationHost.value(success: success, json: json).get() }
    check(parsed("{\"result\":{\"type\":\"string\",\"value\":\"abc\"}}") as? String == "abc" && parsed("{\"result\":{\"type\":\"boolean\",\"value\":true}}") as? Bool == true
          && parsed("{\"result\":{\"type\":\"number\",\"value\":3}}") as? Int == 3, "string, boolean and number results are read back")
    check(parsed("{\"result\":{\"type\":\"object\",\"subtype\":\"error\"},\"exceptionDetails\":{\"text\":\"Uncaught\"}}") == nil && parsed("{\"result\":{\"type\":\"undefined\"}}") == nil
          && parsed(nil) == nil && parsed("not json") == nil && parsed("{\"result\":{\"value\":\"x\"}}", false) == nil, "a thrown error, a missing value, unreadable output or a failed call is never a result")

    // The model: a complete batch is committed once, as data, and Restore reverses only what it changed.
    let page = StandInPage()
    let model = PageTranslationModel()
    model.bind(host: page)
    var finished = false
    var seen: [PageTranslationSegment] = []
    Task { @MainActor in
        await model.translate { segments in seen = segments; return segments.map { PageTranslationSegment(id: $0.id, text: "[fr] " + $0.text) } }
        finished = true
    }
    check(spin { finished } && model.isTranslated && !model.isWorking && model.message == "Translated 2 text segments.", "a translated page reports its segment count")
    check(seen.map(\.text) == page.segments.map { $0["text"]! }, "the translator receives exactly the text the page returned")
    let applied = page.calls.first { $0.body == PageTranslationScripts.apply }
    let output = applied.flatMap { $0.arguments["output"] }.flatMap { try? JSONDecoder().decode([PageTranslationSegment].self, from: Data($0.utf8)) }
    check(output?.map(\.text) == page.segments.map { "[fr] " + $0["text"]! } && applied?.body == PageTranslationScripts.apply, "translated text goes to the page as a JSON argument; the script itself is never built from page text")
    var again = false
    Task { @MainActor in await model.translate { $0 }; again = true }
    check(spin { again } && model.message == "Restore the original before translating again." && page.calls.filter { $0.body == PageTranslationScripts.capture }.count == 1, "a translated page is not translated twice")
    var restored = false
    Task { @MainActor in await model.restore(); restored = true }
    check(spin { restored } && !model.isTranslated && model.message == "Restored 2 text segments. Text changed by the website was kept.", "Restore Original reports what it put back")

    // Failures leave the page alone and say why.
    func attempt(_ configure: (StandInPage) -> Void, translator: @escaping PageTranslationModel.Translator = { $0 }) -> (PageTranslationModel, StandInPage) {
        let page = StandInPage(); configure(page)
        let model = PageTranslationModel(); model.bind(host: page)
        var done = false
        Task { @MainActor in await model.translate(using: translator); done = true }
        check(spin { done }, "the attempt finishes")
        return (model, page)
    }
    let (loading, loadingPage) = attempt { $0.ready = false }
    check(!loading.isTranslated && loading.message == "Wait for a web page to finish loading." && loadingPage.calls.isEmpty, "a page that is not loaded is not read")
    let (empty, _) = attempt { $0.captureError = "This document has no page text." }
    check(!empty.isTranslated && empty.message == "This document has no page text.", "an error the page reports is shown and nothing changes")
    let (changed, changedPage) = attempt { $0.applyAccepted = false }
    check(!changed.isTranslated && changed.message == "The page changed during translation. Try again; no text was replaced." && changedPage.calls.last?.body == PageTranslationScripts.apply, "a page that changed while translating is left unchanged")
    let (short, _) = attempt({ _ in }, translator: { [$0[0]] })
    check(!short.isTranslated && short.message == "Translation did not return every text segment. The page was left unchanged.", "an incomplete translation is refused whole")
    let (hugeSnapshot, _) = attempt { $0.segments = [["id": "0", "text": String(repeating: "x", count: PageTranslationRules.maxSegmentCharacters + 1)]] }
    check(!hugeSnapshot.isTranslated && hugeSnapshot.message == "The page returned an invalid text segment.", "an over-long segment is refused")

    // A new page ends the old translation.
    let navigating = PageTranslationModel(); let navPage = StandInPage(); navigating.bind(host: navPage)
    var navDone = false
    Task { @MainActor in await navigating.translate { $0 }; navDone = true }
    _ = spin { navDone }
    navigating.navigationStarted()
    check(!navigating.isTranslated && navigating.message == nil, "navigating clears the translated state")
    navigating.unbind()
    check(navigating.host == nil, "unbinding releases the page host")
}
