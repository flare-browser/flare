import Foundation

enum PageTool: String, CaseIterable {
    case printPage, savePDF, saveArchive, captureViewport, captureLibrary, renderedSource

    var title: String {
        switch self {
        case .printPage: return "Print Page…"
        case .savePDF: return "Save Page as PDF…"
        case .saveArchive: return "Save Web Archive…"
        case .captureLibrary: return "Capture Page to Media Library"
        case .captureViewport: return "Capture Visible Page…"
        case .renderedSource: return "View Rendered Source"
        }
    }
}

enum PageLinkFormat {
    case markdown, quote

    func string(title: String, url: String) -> String {
        let title = title.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        switch self {
        case .markdown:
            let label = title.replacingOccurrences(of: "\\", with: "\\\\")
                .replacingOccurrences(of: "[", with: "\\[").replacingOccurrences(of: "]", with: "\\]")
            let address = url.replacingOccurrences(of: "<", with: "%3C").replacingOccurrences(of: ">", with: "%3E")
            return "[\(label)](<\(address)>)"
        case .quote: return "> \(title)\n> \(url)"
        }
    }
}
