import Combine
import Foundation

/// The page a translation reads and edits, in whatever engine shows it. `call` runs one of `PageTranslationScripts` with
/// string arguments, in an isolated place when the engine has one, and answers the script's value.
@MainActor
protocol PageTranslationHost: AnyObject {
    /// True when the page is a loaded web page.
    var canTranslate: Bool { get }
    func call(_ body: String, arguments: [String: String]) async -> Result<Any, Error>
}

/// Owns one page's reversible translation. Strings reach the configured translator only after an explicit action.
/// The tab holds this model; the model holds no tab or web view alive.
@MainActor
final class PageTranslationModel: ObservableObject {
    typealias Translator = ([PageTranslationSegment]) async throws -> [PageTranslationSegment]
    @Published private(set) var isWorking = false
    @Published private(set) var isTranslated = false
    @Published private(set) var message: String?
    private(set) var host: (any PageTranslationHost)?
    private var generation = 0
    private var token: String?
    private var isCommitting = false

    func bind(host: any PageTranslationHost) {
        if self.host !== host { navigationStarted(); self.host = host }
    }

    func cancel() {
        guard !isCommitting else { message = "Finishing the page update…"; return }
        generation += 1
        if isWorking { message = "Translation cancelled. The page was left unchanged." }
        isWorking = false
    }

    func navigationStarted() {
        isCommitting = false
        cancel()
        token = nil; isTranslated = false; message = nil
    }

    func unbind() { navigationStarted(); host = nil }

    private func capture(_ nonce: String) async throws -> String {
        guard let host else { throw FailureReason("This page is no longer available.") }
        let raw = try await host.call(PageTranslationScripts.capture, arguments: ["token": nonce]).get()
        guard let json = raw as? String else { throw FailureReason("The page could not provide text for translation.") }
        return json
    }

    func translate(using translator: Translator) async {
        guard !isWorking, !isTranslated, let identity = host.map(ObjectIdentifier.init), host?.canTranslate == true else {
            message = isTranslated ? "Restore the original before translating again." : "Wait for a web page to finish loading."
            return
        }
        generation += 1
        let operation = generation
        let nonce = UUID().uuidString
        isWorking = true; message = "Reading page text…"
        defer {
            if operation == generation {
                isWorking = false; isCommitting = false
                if Task.isCancelled && !isTranslated { message = "Translation cancelled. The page was left unchanged." }
            }
        }
        do {
            let json = try await capture(nonce)
            guard operation == generation, !Task.isCancelled else { return }
            // JavaScript returns errors as data so no page-selected text can become an executed script.
            if let data = json.data(using: .utf8), let error = (try? JSONSerialization.jsonObject(with: data)) as? [String: String], let reason = error["error"] {
                throw FailureReason(reason)
            }
            let snapshot = try PageTranslationRules.snapshot(json, token: nonce)
            message = "Translating \(snapshot.segments.count) text segments…"
            let output = try PageTranslationRules.responses(try await translator(snapshot.segments), for: snapshot)
            guard operation == generation, !Task.isCancelled, let current = self.host, ObjectIdentifier(current) == identity else { return }
            let jsonOutput = String(decoding: try JSONEncoder().encode(output), as: UTF8.self)
            // Once sent, WebKit cannot retract a script. Observe the commit independently of parent cancellation.
            // Keep Restore available if the acknowledgement times out; never assert that an uncertain write did not run.
            isCommitting = true; token = nonce; isTranslated = true
            let commit = Task { @MainActor in
                await current.call(PageTranslationScripts.apply, arguments: ["token": nonce, "output": jsonOutput])
            }
            let result = try await commit.value.get()
            guard operation == generation else { return }
            guard result as? Bool == true else {
                token = nil; isTranslated = false; isCommitting = false
                throw FailureReason("The page changed during translation. Try again; no text was replaced.")
            }
            isWorking = false
            message = "Translated \(output.count) text segments."
        } catch {
            guard operation == generation else { return }
            isWorking = false
            message = isCommitting ? "The page update could not be confirmed. Use Restore Original or reload the page." :
                (Task.isCancelled ? "Translation cancelled. The page was left unchanged." : error.localizedDescription)
        }
    }

    func restore() async {
        guard !isWorking else { return }
        cancel()
        guard let token, let host else { return }
        let operation = generation
        isWorking = true; isCommitting = true
        defer { if operation == generation { isWorking = false; isCommitting = false } }
        let commit = Task { @MainActor in
            await host.call(PageTranslationScripts.restore, arguments: ["token": token])
        }
        let result = await commit.value
        guard operation == generation else { return }
        switch result {
        case .success(let count):
            guard let count = count as? Int, count >= 0 else { message = "The original document is no longer available."; self.token = nil; isTranslated = false; return }
            self.token = nil; isTranslated = false
            message = "Restored \(count) text segments. Text changed by the website was kept."
        case .failure(let error): message = error.localizedDescription
        }
    }
}
