import AppKit

/// Explicit user clipboard operations. Formatting and address interpretation remain Core-owned;
/// the caller owns selecting the live browser, feedback, and navigation.
@MainActor
enum ChromiumClipboardActions {
    enum CopyFormat { case address, markdown, quote }
    enum Failure: Error, Equatable {
        case noAddress, writeFailed, noText, inputTooLong, invalidInput
        var message: String {
            switch self {
            case .noAddress: return "This page has no address to copy."
            case .writeFailed: return "Could not copy to the clipboard."
            case .noText: return "The clipboard has no text to open."
            case .inputTooLong: return "The clipboard text is too long to open."
            case .invalidInput: return "The clipboard text can't be opened."
            }
        }
    }

    /// The most selected text a quote takes; longer selections are cut at a word boundary of the first words.
    static let maxSelection = 20_000

    /// Runtime checks (`clipboard-pasteboard <name>`): clipboard actions go to this private pasteboard and are logged, never to
    /// the user's clipboard. Nil in production.
    static var testPasteboard: NSPasteboard?

    /// `selection` is the page's selected text, used by the quote format only: the quote then carries the words and a link
    /// that highlights them (`SharedQuote`); without a selection the quote is the page's title and address.
    static func link(address: String, title: String, format: CopyFormat, selection: String? = nil) -> Result<String, Failure> {
        guard let url = SessionSanitizer.persistableURL(URL(string: address)) else { return .failure(.noAddress) }
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let label = title.isEmpty ? url : title
        switch format {
        case .address: return .success(url)
        case .markdown: return .success(PageLinkFormat.markdown.string(title: label, url: url))
        case .quote:
            if let selection, !selection.isEmpty { return .success(SharedQuote.quotation(title: label, address: url, selection: String(selection.prefix(maxSelection)))) }
            return .success(PageLinkFormat.quote.string(title: label, url: url))
        }
    }

    /// The optional writer is a narrow failure-injection seam; production always writes the supplied pasteboard.
    static func copy(address: String, title: String, format: CopyFormat, selection: String? = nil,
                     pasteboard: NSPasteboard? = nil,
                     writer: ((String, NSPasteboard) -> Bool)? = nil) -> Result<String, Failure> {
        switch link(address: address, title: title, format: format, selection: selection) {
        case .failure(let failure): return .failure(failure)
        case .success(let text):
            let write = writer ?? { text, board in
                board.clearContents()
                if testPasteboard != nil, let data = try? JSONSerialization.data(withJSONObject: [text], options: []) {
                    print("Flare: test clipboard \(String(decoding: data, as: UTF8.self))"); fflush(stdout)
                }
                return board.setString(text, forType: .string)
            }
            guard write(text, pasteboard ?? testPasteboard ?? .general) else { return .failure(.writeFailed) }
            switch format {
            case .address: return .success("Copied URL")
            case .markdown: return .success("Copied Markdown link")
            case .quote: return .success("Copied link as quote")
            }
        }
    }

    static func resolve(_ raw: String, engine: SearchEngine, siteSearches: [SiteSearch]) -> Result<URL, Failure> {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return .failure(.noText) }
        guard text.count <= AddressResolver.maxInputLength else { return .failure(.inputTooLong) }
        guard let url = AddressResolver.resolve(text, engine: engine, siteSearches: siteSearches) else {
            return .failure(.invalidInput)
        }
        return .success(url)
    }

    /// Called only for Paste and Go. Reads text once and leaves the pasteboard unchanged.
    static func pasteAndGo(engine: SearchEngine, siteSearches: [SiteSearch],
                           pasteboard: NSPasteboard? = nil) -> Result<URL, Failure> {
        // Runtime checks set `testPasteboard`, so they never read what the person copied.
        guard let raw = (pasteboard ?? testPasteboard ?? .general).string(forType: .string) else { return .failure(.noText) }
        return resolve(raw, engine: engine, siteSearches: siteSearches)
    }
}

@_cdecl("FlareLayoutClipboardTestPasteboard")
public func flareLayoutClipboardTestPasteboard(_ name: UnsafePointer<CChar>?) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated {
        ChromiumClipboardActions.testPasteboard = name.map { NSPasteboard(name: NSPasteboard.Name(String(cString: $0))) }
    }
}
