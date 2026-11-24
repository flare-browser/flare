import Foundation

// Export Flare Data…: a folder another browser or a later Flare can read. It holds Flare's own documents copied byte for byte,
// the media they refer to, and a standard bookmarks file (Netscape HTML, which Safari, Chrome and Firefox import) with
// each Space as a folder. Website data (cookies, caches, passwords) lives in WebKit's stores and is never exported.

struct DataExportReport: Equatable {
    var folder: URL
    var documents: [String]
    var mediaFiles: Int
    var spaces: Int
    var pages: Int

    var summary: String {
        "Exported \(spaces) Space\(spaces == 1 ? "" : "s") (\(pages) page\(pages == 1 ? "" : "s")), \(documents.count) Flare document\(documents.count == 1 ? "" : "s") and \(mediaFiles) media file\(mediaFiles == 1 ? "" : "s")."
    }
}

enum DataExport {
    static let mediaFolder = "Media"

    /// Writes a new folder inside `destination`; never replaces anything already there.
    /// `dataDirectory` should already hold the current state (save before calling).
    static func export(workspaces: [Workspace], dataDirectory: URL?, to destination: URL, folderName: String? = nil, date: Date = Date()) throws -> DataExportReport {
        let fm = FileManager.default
        let stamp = ISO8601DateFormatter.string(from: date, timeZone: .current, formatOptions: [.withFullDate])
        let base = folderName ?? "Flare Export \(stamp)"
        var folder = destination.appendingPathComponent(base, isDirectory: true)
        var counter = 2
        while fm.fileExists(atPath: folder.path) {
            folder = destination.appendingPathComponent("\(base) \(counter)", isDirectory: true)
            counter += 1
        }
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        try StoreFiles.write(Data(BookmarksHTML.render(workspaces).utf8), to: folder.appendingPathComponent("Bookmarks.html"))

        var documents: [String] = []
        var mediaFiles = 0
        if let dataDirectory {
            let data = folder.appendingPathComponent(PortableData.dataFolderName, isDirectory: true)
            try fm.createDirectory(at: data, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            for entry in try PortableData.inventory(dataDirectory) {
                let source = dataDirectory.appendingPathComponent(entry.path)
                let target = data.appendingPathComponent(entry.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.copyItem(at: source, to: target)
                if entry.path.hasPrefix(mediaFolder + "/") { mediaFiles += 1 }
                else { documents.append(entry.path) }
            }
        }
        let pages = workspaces.reduce(0) { $0 + $1.favorites.count + $1.pinnedPages.count + $1.tabs.filter { $0.url != nil }.count }
        let report = DataExportReport(folder: folder, documents: documents, mediaFiles: mediaFiles, spaces: workspaces.count, pages: pages)
        try StoreFiles.write(Data(readme(report).utf8), to: folder.appendingPathComponent("README.txt"))
        try PortableData.writeManifest(in: folder)
        return report
    }

    static func readme(_ report: DataExportReport) -> String {
        """
        Flare data export
        \(report.summary)

        Bookmarks.html — every Space as a folder: Favorites, pinned pages and folders, and open tabs.
                         Safari, Chrome, Firefox and most browsers can import this file.
        Flare Data/      — Flare's own documents, copied unchanged (\(report.documents.joined(separator: ", "))).
                         Media/ holds imported media files and media history.
                         history.json includes all Profile scopes and separate Legacy History.
                         profile-settings/ and windows/ preserve their document owners.
        export-manifest.json — file sizes and SHA-256 checksums for verification and restore.
                              Checksums detect corruption; they do not authenticate the sender.

        Not included: cookies, website data, caches, passwords, extensions and downloads. Those stay in macOS and WebKit.
        """
    }
}
