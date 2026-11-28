// Developer tools: console rules. Headless.
import AppKit
import WebKit

@MainActor
func runDeveloperToolsTests(root: URL) {
    consoleRules()
}

@MainActor
private func consoleRules() {
    check((try? DeveloperConsole.prepared("  1 + 1 \n").get()) == "1 + 1", "expression is trimmed")
    check(DeveloperConsole.prepared("   ") == .failure(.empty), "blank expression is refused")
    check(DeveloperConsole.prepared(String(repeating: "a", count: DeveloperConsole.maxExpressionLength + 1)) == .failure(.tooLong), "oversized expression is refused")
    let clip = DeveloperConsole.clipped(String(repeating: "x", count: DeveloperConsole.maxOutputLength + 5))
    check(clip.truncated && clip.text.count == DeveloperConsole.maxOutputLength, "long output is clipped and flagged")
    check(!DeveloperConsole.clipped("short").truncated, "short output is untouched")
    let error = NSError(domain: "WKErrorDomain", code: 4, userInfo: ["WKJavaScriptExceptionMessage": "ReferenceError: nope", "WKJavaScriptExceptionLineNumber": 1])
    check(DeveloperConsole.message(for: error) == "ReferenceError: nope (line 1)", "script failure text comes from the exception")
    check(!DeveloperConsole.scriptBody.contains("${"), "console wrapper never splices user text")

    check(ConnectionStatus.encrypted.badgeTitle == "Secure" && ConnectionStatus.unencrypted.badgeTitle == "Not Secure", "badge words match the connection")
    check(Set([ConnectionStatus.blank, .loading, .failed, .encrypted, .mixedContent, .unencrypted, .local].map(\.badgeTitle)).count == 7, "every connection has a distinct badge word")
    check(SafariInspectorGuide.menuPath(computerName: "Mac", appName: "Flare", pageTitle: "Docs") == "Develop ▸ Mac ▸ Flare ▸ “Docs”", "inspector path names the Develop menu entry")
    check(SafariInspectorGuide.menuPath(computerName: nil, appName: "Flare", pageTitle: " ").contains("This Mac"), "unknown computer name has a fallback")
}

@MainActor
private func awaitBlocking<T>(_ body: @escaping @MainActor () async throws -> T) throws -> T {
    var result: Result<T, Error>?
    Task { @MainActor in
        do { result = .success(try await body()) } catch { result = .failure(error) }
    }
    _ = spin { result != nil }
    return try result!.get()
}
