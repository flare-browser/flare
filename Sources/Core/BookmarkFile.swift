import Foundation

/// Bounded readers for user-selected interchange files. They never execute HTML or fetch linked resources.
enum BookmarkFile {
    static let maxBytes = 16 * 1024 * 1024
    static let maxNodes = 100_000
    static let maxDepth = 64

    static func read(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        let data = try file.read(upToCount: maxBytes + 1) ?? Data()
        guard data.count <= maxBytes else { throw FailureReason("The bookmark file exceeds 16 MB.") }
        return data
    }

    static func parse(_ data: Data, name: String) -> Result<[ImportedSpace], FailureReason> {
        guard data.count <= maxBytes else { return .failure(FailureReason("The bookmark file exceeds 16 MB.")) }
        if (try? JSONSerialization.jsonObject(with: data)) is [String: Any] {
            return ChromiumBookmarks.parse(data).map { [ImportedSpace(name: name, pinned: $0)] }
        }
        if (try? PropertyListSerialization.propertyList(from: data, format: nil)) is [String: Any] {
            return SafariBookmarks.parse(data).map { [ImportedSpace(name: name, pinned: $0)] }
        }
        return html(data).map { [ImportedSpace(name: name, pinned: $0)] }
    }

    /// Netscape bookmark HTML uses unclosed DT/P tags, so it cannot be parsed as XML.
    /// This scanner recognizes only the bookmark vocabulary and ignores scripts, styles and comments.
    static func html(_ data: Data) -> Result<[ImportedNode], FailureReason> {
        guard data.count <= maxBytes, let text = String(data: data, encoding: .utf8) else {
            return .failure(FailureReason("Choose a UTF-8 bookmark HTML file, browser Bookmarks JSON, or Safari plist."))
        }
        struct Frame { var name: String; var nodes: [ImportedNode] = [] }
        var frames = [Frame(name: "")]
        var pendingFolder: String?
        var capture: String?
        var captured = ""
        var href: String?
        var ignored: String?
        var count = 0
        var sawList = false
        var index = text.startIndex
        func append(_ node: ImportedNode) { frames[frames.count - 1].nodes.append(node) }
        while index < text.endIndex {
            guard text[index] == "<" else {
                let end = text[index...].firstIndex(of: "<") ?? text.endIndex
                if capture != nil, ignored == nil { captured += text[index..<end] }
                index = end
                continue
            }
            if text[index...].hasPrefix("<!--") {
                guard let end = text.range(of: "-->", range: index..<text.endIndex) else { break }
                index = end.upperBound
                continue
            }
            var end = text.index(after: index)
            var quote: Character?
            while end < text.endIndex {
                let c = text[end]
                if let q = quote { if c == q { quote = nil } }
                else if c == "\"" || c == "'" { quote = c }
                else if c == ">" { break }
                end = text.index(after: end)
            }
            guard end < text.endIndex else { break }
            let tag = String(text[text.index(after: index)..<end])
            index = text.index(after: end)
            let trimmed = tag.trimmingCharacters(in: .whitespacesAndNewlines)
            let closing = trimmed.hasPrefix("/")
            let body = closing ? String(trimmed.dropFirst()) : trimmed
            let tagName = String(body.prefix { $0.isLetter || $0.isNumber }).lowercased()
            if let skip = ignored {
                if closing && tagName == skip { ignored = nil }
                continue
            }
            if !closing && (tagName == "script" || tagName == "style") { ignored = tagName; continue }
            switch (tagName, closing) {
            case ("h3", false), ("a", false):
                capture = tagName; captured = ""
                href = tagName == "a" ? attribute("href", in: body) : nil
            case ("h3", true):
                if capture == "h3" { pendingFolder = entities(captured) }
                capture = nil
            case ("a", true):
                if capture == "a", let href {
                    count += 1
                    guard count <= maxNodes else { return .failure(FailureReason("The bookmark file has too many entries.")) }
                    append(.page(title: entities(captured), url: entities(href)))
                }
                capture = nil; href = nil
            case ("dl", false):
                if !sawList { sawList = true }
                else {
                    guard frames.count < maxDepth else { return .failure(FailureReason("The bookmark file is nested too deeply.")) }
                    count += 1
                    guard count <= maxNodes else { return .failure(FailureReason("The bookmark file has too many entries.")) }
                    frames.append(Frame(name: pendingFolder ?? "Folder"))
                }
                pendingFolder = nil
            case ("dl", true):
                if frames.count > 1 {
                    let child = frames.removeLast()
                    append(.folder(name: child.name, children: child.nodes))
                }
            default: break
            }
        }
        guard sawList, capture == nil, frames.count == 1 else {
            return .failure(FailureReason("The file is not a complete bookmark HTML export."))
        }
        return .success(frames[0].nodes)
    }

    private static func attribute(_ wanted: String, in body: String) -> String? {
        var i = body.startIndex
        while i < body.endIndex {
            while i < body.endIndex && (body[i].isWhitespace || body[i] == "/") { i = body.index(after: i) }
            let start = i
            while i < body.endIndex && !body[i].isWhitespace && body[i] != "=" { i = body.index(after: i) }
            let name = body[start..<i].lowercased()
            while i < body.endIndex && body[i].isWhitespace { i = body.index(after: i) }
            guard i < body.endIndex else { break }
            guard body[i] == "=" else { continue }
            i = body.index(after: i)
            while i < body.endIndex && body[i].isWhitespace { i = body.index(after: i) }
            guard i < body.endIndex else { break }
            let quoted = body[i] == "\"" || body[i] == "'"
            let quote = body[i]
            if quoted { i = body.index(after: i) }
            let valueStart = i
            while i < body.endIndex && (quoted ? body[i] != quote : !body[i].isWhitespace) { i = body.index(after: i) }
            let value = String(body[valueStart..<i])
            if name == wanted { return value }
            if quoted && i < body.endIndex { i = body.index(after: i) }
        }
        return nil
    }

    private static func entities(_ text: String) -> String {
        let names = ["amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{00a0}"]
        var out = "", i = text.startIndex
        while i < text.endIndex {
            if text[i] == "&", let end = text[i...].prefix(16).firstIndex(of: ";") {
                let code = String(text[text.index(after: i)..<end])
                var replacement = names[code]
                if code.hasPrefix("#") {
                    let hex = code.lowercased().hasPrefix("#x")
                    if let number = UInt32(code.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10),
                       number > 0, let scalar = UnicodeScalar(number) { replacement = String(scalar) }
                }
                if let replacement { out += replacement; i = text.index(after: end); continue }
            }
            out.append(text[i]); i = text.index(after: i)
        }
        return out
    }
}
