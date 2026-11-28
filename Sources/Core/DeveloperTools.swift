import AppKit
import Foundation

// Pure rules behind Flare's developer tools. Nothing here touches a web view: the Engine layer runs the page work and
// the App layer shows it. Every tool is local; no page content or script result leaves the machine.

// MARK: - Viewport

/// Width presets for the developer viewport. A preset only constrains the width of the page container, so the page's
/// real CSS viewport narrows and responsive layouts and media queries react. It is not device emulation: the user
/// agent, device pixel ratio and touch input are unchanged.
enum DeveloperViewportPreset: String, CaseIterable, Equatable {
    case responsive, phone, largePhone, tablet, laptop, custom

    var title: String {
        switch self {
        case .responsive: return "Responsive"
        case .phone: return "Phone"
        case .largePhone: return "Large Phone"
        case .tablet: return "Tablet"
        case .laptop: return "Small Laptop"
        case .custom: return "Custom Width"
        }
    }

    var symbol: String {
        switch self {
        case .responsive: return "arrow.left.and.right"
        case .phone, .largePhone: return "iphone"
        case .tablet: return "ipad"
        case .laptop: return "laptopcomputer"
        case .custom: return "ruler"
        }
    }

    /// What a page sees as the browser when "Identify as this device" is on. Nil keeps WebKit's own (desktop) agent.
    var userAgent: String? {
        switch self {
        case .phone, .largePhone:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        case .tablet:
            return "Mozilla/5.0 (iPad; CPU OS 18_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        case .responsive, .laptop, .custom:
            return nil
        }
    }

    /// The fixed width of a named preset; nil for the two presets that have none.
    var presetWidth: Double? {
        switch self {
        case .phone: return 390
        case .largePhone: return 430
        case .tablet: return 768
        case .laptop: return 1024
        case .responsive, .custom: return nil
        }
    }
}

struct DeveloperViewportSetting: Equatable {
    static let customRange: ClosedRange<Double> = 240...3840
    static let defaultCustomWidth = 800.0

    var preset = DeveloperViewportPreset.responsive
    var customWidth = DeveloperViewportSetting.defaultCustomWidth

    /// The width the user asked for, before it is compared with the room available.
    var requestedWidth: Double? {
        switch preset {
        case .responsive: return nil
        case .custom: return Self.clampCustom(customWidth)
        default: return preset.presetWidth
        }
    }

    /// The width the page container takes in `available` points. nil means "fill": the preset is wider than the room,
    /// so the container is not constrained and the page shows at the width it actually has.
    func width(within available: Double) -> Double? {
        guard let requested = requestedWidth, available.isFinite, requested < available - 0.5 else { return nil }
        return requested
    }

    static func clampCustom(_ value: Double) -> Double {
        value.isFinite ? min(customRange.upperBound, max(customRange.lowerBound, value.rounded())) : defaultCustomWidth
    }

    /// Reads a width typed by the user. Only whole numbers are accepted; anything else is rejected rather than guessed.
    static func parseCustomWidth(_ text: String) -> Double? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 5, trimmed.allSatisfy({ $0.isASCII && $0.isWholeNumber }), let value = Int(trimmed) else { return nil }
        return clampCustom(Double(value))
    }
}

// MARK: - Console

enum DeveloperConsoleError: Error, Equatable, LocalizedError {
    case empty, tooLong, noPage, pageChanged, timedOut, failed(String)

    var errorDescription: String? {
        switch self {
        case .empty: return "Type an expression to run."
        case .tooLong: return "That expression is longer than \(DeveloperConsole.maxExpressionLength) characters."
        case .noPage: return "Load a page before running JavaScript."
        case .pageChanged: return "The page changed before the result arrived. Run it again."
        case .timedOut: return "The page did not answer within \(Int(DeveloperConsole.timeout)) seconds. The script may still be running in the page."
        case .failed(let message): return message
        }
    }
}

/// The console is an explicit, local evaluator: it runs one expression the user typed, in the page they are looking at,
/// through WebKit. It never fetches anything from the server and never runs without a submit. Page `console.*` output
/// is not captured; only the value of the expression is shown.
enum DeveloperConsole {
    static let maxExpressionLength = 20_000
    static let maxOutputLength = 20_000
    static let maxEntries = 100
    static let timeout: TimeInterval = 15

    static func prepared(_ text: String) -> Result<String, DeveloperConsoleError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .failure(.empty) }
        if trimmed.count > maxExpressionLength { return .failure(.tooLong) }
        return .success(trimmed)
    }

    /// Function body for `callAsyncJavaScript`. The expression is passed as an argument, never spliced into source, so
    /// it cannot break out of the wrapper. Indirect `eval` evaluates in the page's global scope (so page variables are
    /// visible); a promise result is awaited. The result is rendered to a string inside the page so values that WebKit
    /// cannot bridge (functions, DOM nodes, undefined, cyclic objects) still produce readable output.
    static let scriptBody = """
    const result = await (0, eval)(expression);
    const seen = new WeakSet();
    const replacer = (key, value) => {
      if (typeof value === 'bigint') return value + 'n';
      if (typeof value === 'function') return '[Function ' + (value.name || 'anonymous') + ']';
      if (typeof value === 'symbol') return value.toString();
      if (value !== null && typeof value === 'object') {
        if (seen.has(value)) return '[Circular]';
        seen.add(value);
      }
      return value;
    };
    if (result === undefined) return 'undefined';
    if (typeof result === 'string') return JSON.stringify(result);
    if (typeof result === 'function') return String(result);
    if (typeof result === 'symbol') return result.toString();
    if (typeof Node !== 'undefined' && result instanceof Node) return result.nodeType === 1 ? result.outerHTML : String(result.nodeName);
    if (result instanceof Error) return String(result.stack || result);
    try { const text = JSON.stringify(result, replacer, 2); return text === undefined ? String(result) : text; }
    catch (error) { return String(result); }
    """

    /// Bounds what is kept and displayed. `truncated` reports whether text was dropped.
    static func clipped(_ text: String) -> (text: String, truncated: Bool) {
        guard text.count > maxOutputLength else { return (text, false) }
        return (String(text.prefix(maxOutputLength)), true)
    }

    /// WebKit wraps a script failure in an NSError whose useful text is in `WKJavaScriptExceptionMessage`.
    static func message(for error: Error) -> String {
        let ns = error as NSError
        if let detail = ns.userInfo["WKJavaScriptExceptionMessage"] as? String, !detail.isEmpty {
            let line = (ns.userInfo["WKJavaScriptExceptionLineNumber"] as? Int).map { " (line \($0))" } ?? ""
            return detail + line
        }
        return ns.localizedDescription
    }
}

struct DeveloperConsoleEntry: Identifiable, Equatable {
    enum Outcome: Equatable { case value(String), failure(String) }
    let id: Int
    let tabID: UUID
    let expression: String
    let outcome: Outcome
    let truncated: Bool
}

// MARK: - Connection badge

extension ConnectionStatus {
    /// The short word for the popover's footer pill.
    var badgeTitle: String {
        switch self {
        case .encrypted: return "Secure"
        case .mixedContent: return "Mixed"
        case .unencrypted: return "Not Secure"
        case .failed: return "Failed"
        case .unknown: return "Unknown"
        case .loading: return "Loading"
        case .local: return "Local"
        case .blank: return "No Page"
        }
    }

    var badgeSymbol: String {
        switch self {
        case .encrypted: return "lock.fill"
        case .local, .blank: return "link"
        case .loading, .unknown: return "ellipsis"
        default: return "exclamationmark.triangle"
        }
    }
}

/// Where Safari lists an inspectable Flare page. Safari's Develop menu is the only supported way to open Web Inspector on
/// a WKWebView: there is no public call that opens it from inside the app.
enum SafariInspectorGuide {
    static func menuPath(computerName: String?, appName: String, pageTitle: String) -> String {
        let title = pageTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let page = title.isEmpty ? "the page" : "“\(title.prefix(60))”"
        return "Develop ▸ \(computerName ?? "This Mac") ▸ \(appName) ▸ \(page)"
    }
}
