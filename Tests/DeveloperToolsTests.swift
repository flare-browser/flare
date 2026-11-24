// Developer tools: console rules and portrait framing. Headless.
import AppKit
import WebKit

@MainActor
func runDeveloperToolsTests(root: URL) {
    consoleRules()
    portraitRules()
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
private func portraitRules() {
    check(PortraitComposer.frame(for: CGSize(width: 0, height: 100)) == nil && PortraitComposer.frame(for: CGSize(width: CGFloat.nan, height: 5)) == nil, "empty snapshot has no frame")
    let wide = CGSize(width: 1200, height: 700)
    let frame = PortraitComposer.frame(for: wide)!
    let canvas = PortraitComposer.canvas(for: wide)
    check(canvas.width == 1600 && canvas.height == 1600, "short page gets a square card")
    check(abs(frame.width / frame.height - wide.width / wide.height) < 0.001, "page is scaled uniformly, never stretched")
    check(abs(frame.midX - canvas.width / 2) < 0.5 && abs(frame.midY - canvas.height / 2) < 0.5, "page is centred")
    check(frame.minX >= PortraitComposer.inset - 0.5 && frame.maxX <= canvas.width - PortraitComposer.inset + 0.5, "page stays inside the margin")
    let tall = PortraitComposer.canvas(for: CGSize(width: 600, height: 2400))
    check(tall.height > tall.width, "tall page gets a portrait card")
    check(PortraitStyle.white.colors.top == NSColor.white, "white style is plain white")
    check(PortraitStyle(hue: 0.6).colors.top != PortraitStyle(hue: 0.6).colors.bottom, "hue style is a gradient")

    let page = NSImage(size: NSSize(width: 300, height: 200), flipped: false) { rect in NSColor.systemBlue.setFill(); rect.fill(); return true }
    guard let png = PortraitComposer.render(page, style: PortraitStyle(hue: 0.1)), let rep = NSBitmapImageRep(data: png) else {
        check(false, "portrait render produces a PNG"); return
    }
    check(rep.pixelsWide == 1600 && rep.pixelsHigh == 1600, "rendered PNG has the canvas size (got \(rep.pixelsWide)x\(rep.pixelsHigh))")
    let corner = rep.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB)
    let centre = rep.colorAt(x: 800, y: 800)?.usingColorSpace(.deviceRGB)
    check(corner != nil && centre != nil && corner != centre, "backdrop and page differ")
    check((centre?.blueComponent ?? 0) > (centre?.redComponent ?? 1), "page pixels are drawn in the middle")
    let white = PortraitComposer.render(page, style: .white).flatMap(NSBitmapImageRep.init(data:))?.colorAt(x: 4, y: 4)?.usingColorSpace(.deviceRGB)
    check((white?.redComponent ?? 0) > 0.99 && (white?.greenComponent ?? 0) > 0.99, "white backdrop is white")
    check(PortraitComposer.render(NSImage(size: .zero), style: .white) == nil, "an empty image is refused")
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
