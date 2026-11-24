import Combine
import Foundation

/// Where a new download goes: a folder (nil, or one that no longer exists, uses the fallback) and whether to ask first.
/// Decided from the settings of the Space (WebKit) or profile (Chromium) the download started in.
struct DownloadPlacement: Equatable {
    var folder: URL? = nil
    var askWhere = false
}

extension AppSettings {
    var downloadPlacement: DownloadPlacement { DownloadPlacement(folder: downloadFolderURL, askWhere: askWhereToSave) }
}

/// The destination rules both browser engines share, so a chosen folder that has gone away behaves the same everywhere.
enum DownloadDestination {
    /// The user's Downloads folder, or the temporary directory when the system has none.
    static func systemFolder() -> URL {
        FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory
    }

    /// The chosen folder while it still exists as a directory; otherwise `fallback`.
    static func folder(for placement: DownloadPlacement, fallback: URL) -> URL {
        if let chosen = placement.folder, (try? chosen.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true { return chosen }
        return fallback
    }

    /// A free file in the placement's folder for `suggested`, numbering past files and `reserved` paths.
    static func destination(suggested: String, placement: DownloadPlacement, fallback: URL, reserved: Set<String> = []) -> URL {
        unique(in: folder(for: placement, fallback: fallback), suggested: suggested, reserved: reserved)
    }

    static func unique(in directory: URL, suggested: String, reserved: Set<String> = []) -> URL {
        var name = (suggested as NSString).lastPathComponent.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        if name.isEmpty { name = "download" }
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var n = 1
        while reserved.contains(candidate.path) || FileManager.default.fileExists(atPath: candidate.path) {
            candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)")
            n += 1
        }
        return candidate
    }
}

/// What the recent-files shelf needs from an engine's downloads: the finished files it may offer.
@MainActor protocol DownloadListing: ObservableObject {
    var records: [DownloadRecord] { get }
}
