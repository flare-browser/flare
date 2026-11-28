import Foundation

/// Export Flare Data…: the bookmarks file's structure and escaping, the copied documents and media, and that an existing
/// export folder is never replaced.
func runExportTests(root: URL) {
    let page = SavedPage(id: UUID(), url: "https://a.example/?q=1&r=2", title: "A <b> \"quoted\"")
    let favorite = SavedPage(id: UUID(), url: "https://fav.example/", title: "Fav")
    let folder = PinFolder(id: UUID(), name: "Work & Play", collapsed: true, children: [.page(page)])
    let workspace = Workspace(id: UUID(), name: "Home", icon: nil, color: .blue, selectedID: nil,
                              pinTree: [.folder(folder)],
                              tabs: [TabRecord(id: UUID(), url: "https://tab.example/", title: "Tab"), TabRecord(id: UUID(), url: nil, title: "Blank")],
                              favorites: [favorite])
    let html = BookmarksHTML.render([workspace])
    check(html.hasPrefix("<!DOCTYPE NETSCAPE-Bookmark-file-1>"), "bookmarks export uses the Netscape format other browsers import")
    check(html.contains("<H3>Home</H3>") && html.contains("<H3>Favorites</H3>") && html.contains("<H3>Open Tabs</H3>"), "each Space is a folder with Favorites and Open Tabs")
    check(html.contains("<H3>Work &amp; Play</H3>"), "pinned folders are kept and their names escaped")
    check(html.contains("HREF=\"https://a.example/?q=1&amp;r=2\">A &lt;b&gt; &quot;quoted&quot;</A>"), "addresses and titles are escaped")
    check(!html.contains("Blank"), "blank tabs are not exported as bookmarks")
    check(html.components(separatedBy: "<DL><p>").count == html.components(separatedBy: "</DL><p>").count, "every list is closed")

    let data = root.appendingPathComponent("export-data", isDirectory: true)
    let destination = root.appendingPathComponent("export-out", isDirectory: true)
    try? FileManager.default.createDirectory(at: data.appendingPathComponent("Media"), withIntermediateDirectories: true)
    try? FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
    try? Data("{\"version\":1}".utf8).write(to: data.appendingPathComponent("session.json"))
    try? Data("not exported".utf8).write(to: data.appendingPathComponent("notes.txt"))
    try? Data([1, 2, 3]).write(to: data.appendingPathComponent("Media/x.png"))
    let day = Date(timeIntervalSince1970: 1_790_000_000)
    guard let first = try? DataExport.export(workspaces: [workspace], dataDirectory: data, to: destination, date: day),
          let second = try? DataExport.export(workspaces: [workspace], dataDirectory: data, to: destination, date: day) else {
        return check(false, "data export writes its folder")
    }
    check(first.documents == ["session.json"] && first.mediaFiles == 1, "Flare's documents and media are copied; other files are not")
    check(first.spaces == 1 && first.pages == 3, "the report counts Spaces and exported pages")
    check(first.folder != second.folder && FileManager.default.fileExists(atPath: first.folder.appendingPathComponent("Bookmarks.html").path),
          "a second export on the same day gets its own folder")
    let copied = try? Data(contentsOf: first.folder.appendingPathComponent("Flare Data/session.json"))
    check(copied == Data("{\"version\":1}".utf8), "documents are copied byte for byte")
    let readme = (try? String(contentsOf: first.folder.appendingPathComponent("README.txt"), encoding: .utf8)) ?? ""
    check(readme.contains("Not included: cookies"), "the export says what it leaves out")
}
