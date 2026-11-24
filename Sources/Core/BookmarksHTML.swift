import Foundation

/// Standard bookmark interchange shared by both engine adapters.
enum BookmarksHTML {
    static func render(_ workspaces: [Workspace]) -> String {
        var lines = [
            "<!DOCTYPE NETSCAPE-Bookmark-file-1>",
            "<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">",
            "<TITLE>Bookmarks</TITLE>",
            "<H1>Bookmarks</H1>",
            "<DL><p>",
        ]
        for workspace in workspaces {
            var children: [String] = []
            if !workspace.favorites.isEmpty {
                children += folder("Favorites", pages: workspace.favorites.map { .page($0) }, depth: 2)
            }
            children += workspace.pinTree.flatMap { node(for: $0, depth: 2) }
            let tabs = workspace.tabs.compactMap { tab -> SavedPage? in
                guard let url = tab.url else { return nil }
                return SavedPage(id: tab.id, url: url, title: tab.title)
            }
            if !tabs.isEmpty { children += folder("Open Tabs", pages: tabs.map { .page($0) }, depth: 2) }
            lines += wrap(workspace.name, children, depth: 1)
        }
        lines.append("</DL><p>")
        return lines.joined(separator: "\n") + "\n"
    }

    private static func node(for node: PinNode, depth: Int) -> [String] {
        switch node {
        case .page(let page):
            guard let clean = SessionSanitizer.persistableURL(URL(string: page.url)) else { return [] }
            return [indent(depth) + "<DT><A HREF=\"\(escape(clean))\">\(escape(page.displayTitle))</A>"]
        case .folder(let folder):
            return self.folder(folder.name, pages: folder.children, depth: depth)
        }
    }

    private static func folder(_ name: String, pages: [PinNode], depth: Int) -> [String] {
        wrap(name, pages.flatMap { node(for: $0, depth: depth + 1) }, depth: depth)
    }

    private static func wrap(_ name: String, _ children: [String], depth: Int) -> [String] {
        [indent(depth) + "<DT><H3>\(escape(name))</H3>", indent(depth) + "<DL><p>"] + children + [indent(depth) + "</DL><p>"]
    }

    private static func indent(_ depth: Int) -> String { String(repeating: "    ", count: depth) }

    static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            switch character {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            case "\"": out += "&quot;"
            default: out.append(character)
            }
        }
        return out
    }
}

