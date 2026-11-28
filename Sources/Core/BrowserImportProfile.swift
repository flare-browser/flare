import Foundation

struct BrowserImportProfile: Identifiable, Equatable, Sendable {
    var source: ImportSource
    var name: String
    var directory: URL
    var structure: URL?
    var history: URL?
    var id: String { source.rawValue + ":" + directory.path }
}

enum BrowserImportProfiles {
    /// Only profile metadata is read here. Bookmark and history contents are read after selection.
    /// `installed` lists a browser whose app is installed and whose data folder exists even when no profile in it has
    /// bookmarks or history yet; nil checks /Applications and ~/Applications.
    static func discover(_ source: ImportSource, home: URL, installed: Bool? = nil) -> [BrowserImportProfile] {
        let found = profiles(source, home: home)
        guard found.isEmpty else { return found }
        let folder = source.dataFolder(home: home)
        // macOS hides other apps' data from apps without Full Disk Access; the folder itself stays visible. List the
        // browser anyway so its preview can explain what to allow.
        let denied = [folder, source.chromiumProfile(home: home)].compactMap({ $0 }).first(where: folderUnreadable)
        guard denied != nil || (FileManager.default.fileExists(atPath: folder.path) && (installed ?? source.isInstalled(home: home))) else { return [] }
        let files = source.files(home: home)
        return [BrowserImportProfile(source: source, name: "Default", directory: denied ?? source.chromiumProfile(home: home) ?? folder,
                                     structure: files.structure, history: files.history)]
    }

    private static func profiles(_ source: ImportSource, home: URL) -> [BrowserImportProfile] {
        let fm = FileManager.default
        if source == .firefox || source == .zen {
            return firefoxPlaces(source, home: home).map { places in
                BrowserImportProfile(source: source, name: firefoxName(places.deletingLastPathComponent().lastPathComponent),
                                     directory: places.deletingLastPathComponent(), structure: places, history: places)
            }
        }
        guard let defaultProfile = source.chromiumProfile(home: home) else {
            let files = source.files(home: home)
            let present = [files.structure, files.history].compactMap({ $0 }).contains(where: { fm.fileExists(atPath: $0.path) })
            guard present, let anchor = files.structure ?? files.history else { return [] }
            return [BrowserImportProfile(source: source, name: "Default", directory: anchor.deletingLastPathComponent(), structure: files.structure, history: files.history)]
        }
        if source.hasSingleProfile {
            let profile = BrowserImportProfile(source: source, name: "Default", directory: defaultProfile,
                                               structure: defaultProfile.appendingPathComponent("Bookmarks"), history: defaultProfile.appendingPathComponent("History"))
            return [profile.structure, profile.history].compactMap { $0 }.contains { fm.fileExists(atPath: $0.path) } ? [profile] : []
        }
        let base = defaultProfile.deletingLastPathComponent()
        var names: [String: String] = [:]
        if let data = try? BookmarkFile.read(base.appendingPathComponent("Local State")),
           let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let cache = (object["profile"] as? [String: Any])?["info_cache"] as? [String: Any] {
            for (key, value) in cache {
                guard validComponent(key), let entry = value as? [String: Any], let name = entry["name"] as? String else { continue }
                names[key] = String(name.prefix(200))
            }
        }
        let directories = (try? fm.contentsOfDirectory(at: base, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey])) ?? []
        let profiles = directories.filter { url in
            guard validComponent(url.lastPathComponent),
                  url.lastPathComponent == "Default" || url.lastPathComponent.hasPrefix("Profile ") || names[url.lastPathComponent] != nil,
                  let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }.sorted { a, b in
            if a.lastPathComponent == "Default" { return true }
            if b.lastPathComponent == "Default" { return false }
            return a.lastPathComponent.localizedStandardCompare(b.lastPathComponent) == .orderedAscending
        }.map { directory in
            BrowserImportProfile(source: source, name: names[directory.lastPathComponent] ?? directory.lastPathComponent,
                                 directory: directory,
                                 structure: directory.appendingPathComponent("Bookmarks"),
                                 history: directory.appendingPathComponent("History"))
        }.filter { profile in
            [profile.structure, profile.history].compactMap { $0 }.contains { fm.fileExists(atPath: $0.path) }
        }
        return profiles
    }

    /// True when `folder` exists but macOS refuses to list it, which is what a missing Full Disk Access grant looks like
    /// for ~/Library/Safari or another browser's data folder: the folder stays visible, its files do not.
    static func folderUnreadable(_ folder: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: folder.path) else { return false }
        do { _ = try FileManager.default.contentsOfDirectory(atPath: folder.path); return false }
        catch { return BrowserImporter.isPermissionError(error) }
    }

    /// Every Firefox-family profile folder's places.sqlite, most recently used first.
    static func firefoxPlaces(_ source: ImportSource, home: URL) -> [URL] {
        guard let root = source.firefoxProfilesFolder(home: home),
              let folders = try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return [] }
        func modified(_ url: URL) -> Date { (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast }
        return folders.filter { folder in
            guard validComponent(folder.lastPathComponent), let values = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey]) else { return false }
            return values.isDirectory == true && values.isSymbolicLink != true
        }.map { $0.appendingPathComponent("places.sqlite") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
            .sorted { modified($0) > modified($1) }
    }

    /// "k3j2x1ab.default-release" shows as "default-release".
    private static func firefoxName(_ folder: String) -> String {
        guard let dot = folder.firstIndex(of: "."), folder.index(after: dot) < folder.endIndex else { return folder }
        return String(folder[folder.index(after: dot)...])
    }

    private static func validComponent(_ value: String) -> Bool {
        !value.isEmpty && value != "." && value != ".." && !value.contains("/") && !value.contains("\\") && !value.contains("\0")
    }
}
