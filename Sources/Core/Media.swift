import Foundation

enum MediaKind: String, Codable { case image, pdf, video }
struct MediaItem: Codable, Equatable, Identifiable {
    var id: UUID
    var title: String
    var fileName: String
    var kind: MediaKind
    var sourceURL: String?
    var createdAt: Date
    var video: VideoMetadata? = nil
}
struct VideoMetadata: Codable, Equatable {
    var duration: Double
    var width: Double
    var height: Double
    var byteCount: Int
    static let maxBytes = 512 * 1024 * 1024
    var isValid: Bool { duration.isFinite && duration > 0 && duration <= 86_400 && width.isFinite && height.isFinite && width > 0 && height > 0 && width <= 16_384 && height <= 16_384 && byteCount > 0 && byteCount <= Self.maxBytes }
}
struct MediaDocument: VersionedDocument {
    static let fileName = "media.json"
    static let currentVersion = 1
    var version = currentVersion
    var items: [MediaItem] = []
    static func extensions(for kind: MediaKind) -> [String] {
        switch kind {
        case .image: return ["png", "jpg", "jpeg", "heic", "gif", "webp"]
        case .pdf: return ["pdf"]
        case .video: return ["mp4", "m4v", "mov"]
        }
    }
    func sanitized() -> MediaDocument {
        var out = self; out.version = Self.currentVersion
        var seen = Set<UUID>()
        out.items = items.compactMap { item in
            var item = item
            // Managed filenames are generated UUIDs, never caller-controlled paths.
            let parts = item.fileName.split(separator: ".", omittingEmptySubsequences: false)
            guard parts.count == 2, UUID(uuidString: String(parts[0])) == item.id,
                  Self.extensions(for: item.kind).contains(String(parts[1]).lowercased()), seen.insert(item.id).inserted else { return nil }
            guard item.kind != .video || item.video?.isValid == true else { return nil }
            item.title = SessionSanitizer.cleanTitle(item.title)
            if item.title.isEmpty { item.title = "Untitled" }
            item.sourceURL = item.sourceURL.flatMap(URL.init(string:)).flatMap(SessionSanitizer.persistableURL)
            return item
        }
        return out
    }
}
