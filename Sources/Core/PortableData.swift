import CryptoKit
import Foundation

/// A local export is a versioned inventory, not synchronization. Hashes detect accidental
/// corruption; they do not authenticate the sender. Restore always creates a new directory.
struct PortableDataManifest: Codable, Equatable {
    static let fileName = "export-manifest.json"
    static let formatName = "flare-local-export"
    var format = formatName
    var version = 1
    var files: [Entry]
    struct Entry: Codable, Equatable {
        var path: String
        var bytes: Int64
        var sha256: String
    }
}

enum PortableData {
    static let maxFiles = 10_000
    static let maxFileBytes: Int64 = 64 * 1024 * 1024
    static func fileLimit(for path: String) -> Int64 {
        let parts = path.split(separator: "/")
        if parts.count == 2, parts[0] == DataExport.mediaFolder, MediaDocument.extensions(for: .video).contains((String(parts[1]) as NSString).pathExtension.lowercased()) {
            return Int64(VideoMetadata.maxBytes)
        }
        return maxFileBytes
    }
    static let maxTotalBytes: Int64 = 1024 * 1024 * 1024

    /// The documents folder of an export package.
    static let dataFolderName = "Flare Data"
    static func dataFolder(in package: URL) -> URL {
        package.appendingPathComponent(dataFolderName, isDirectory: true)
    }

    /// The export contract includes saved Flare documents, per-Profile site preferences,
    /// per-window selections, and media. It excludes caches, Keychain items and website stores.
    static func includes(_ path: String) -> Bool {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }), !path.contains("\\"), !path.hasPrefix("/") else { return false }
        if parts.count == 1 { return parts[0].hasSuffix(".json") && parts[0] != PortableDataManifest.fileName && parts[0] != ExtensionCatalog.fileName }
        if parts.count == 3, ["windows", "profile-settings"].contains(parts[0]), UUID(uuidString: parts[1]) != nil {
            return parts[2].hasSuffix(".json")
        }
        return parts.count == 2 && parts[0] == DataExport.mediaFolder && !parts[1].hasPrefix(".")
    }

    static func inventory(_ directory: URL) throws -> [PortableDataManifest.Entry] {
        let fm = FileManager.default
        var entries: [PortableDataManifest.Entry] = []
        var total: Int64 = 0
        func visit(_ folder: URL, prefix: String) throws {
            let contents = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey], options: [.skipsHiddenFiles])
            for url in contents {
                let relative = prefix + url.lastPathComponent
                let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey, .fileSizeKey])
                let parts = relative.split(separator: "/")
                let ownedDirectory = relative == "Media" || relative == "windows" || relative == "profile-settings"
                    || (parts.count == 2 && ["windows", "profile-settings"].contains(String(parts[0])) && UUID(uuidString: String(parts[1])) != nil)
                if values.isSymbolicLink == true && (ownedDirectory || includes(relative)) {
                    throw FailureReason("Export refuses linked data: \(relative)")
                }
                if values.isDirectory == true {
                    if ownedDirectory { try visit(url, prefix: relative + "/") }
                    continue
                }
                guard includes(relative) else { continue }
                guard values.isRegularFile == true else { throw FailureReason("Export refuses special files: \(relative)") }
                let size = Int64(values.fileSize ?? 0)
                guard size >= 0, size <= fileLimit(for: relative), total <= maxTotalBytes - size, entries.count < maxFiles else {
                    throw FailureReason("The export exceeds Flare's local package limits.")
                }
                total += size
                entries.append(PortableDataManifest.Entry(path: relative, bytes: size, sha256: try digest(url, expectedBytes: size)))
            }
        }
        try visit(directory, prefix: "")
        return entries.sorted { $0.path < $1.path }
    }

    static func writeManifest(in package: URL) throws {
        let directory = dataFolder(in: package)
        let entries = FileManager.default.fileExists(atPath: directory.path) ? try inventory(directory) : []
        try StoreFiles.write(try FlareJSON.encoder(pretty: true).encode(PortableDataManifest(files: entries)),
                             to: package.appendingPathComponent(PortableDataManifest.fileName))
    }

    static func verify(_ package: URL) throws -> PortableDataManifest {
        let manifestURL = package.appendingPathComponent(PortableDataManifest.fileName)
        let values = try manifestURL.resourceValues(forKeys: [.isSymbolicLinkKey, .fileSizeKey])
        guard values.isSymbolicLink != true, (values.fileSize ?? Int.max) <= 4 * 1024 * 1024 else { throw FailureReason("The export manifest is invalid.") }
        let reader = try FileHandle(forReadingFrom: manifestURL)
        defer { try? reader.close() }
        let bytes = try reader.read(upToCount: 4 * 1024 * 1024 + 1) ?? Data()
        guard bytes.count <= 4 * 1024 * 1024 else { throw FailureReason("The export manifest is too large.") }
        let manifest = try FlareJSON.decoder().decode(PortableDataManifest.self, from: bytes)
        guard manifest.format == PortableDataManifest.formatName, manifest.version == 1, manifest.files.count <= maxFiles,
              Set(manifest.files.map(\.path)).count == manifest.files.count else { throw FailureReason("Unsupported or duplicate export entries.") }
        var total: Int64 = 0
        let data = dataFolder(in: package)
        for entry in manifest.files {
            guard includes(entry.path), entry.bytes >= 0, entry.bytes <= fileLimit(for: entry.path),
                  total <= maxTotalBytes - entry.bytes, entry.sha256.count == 64 else { throw FailureReason("Invalid export entry: \(entry.path)") }
            total += entry.bytes
            let url = try regularFile(entry.path, in: data)
            guard try digest(url, expectedBytes: entry.bytes) == entry.sha256 else { throw FailureReason("Export checksum failed: \(entry.path)") }
        }
        return manifest
    }

    /// Verification is repeated against the staged copy before it becomes a usable restore.
    /// No running browser files are replaced and no website credentials are implied to transfer.
    static func restore(_ package: URL, into parent: URL) throws -> URL {
        let manifest = try verify(package)
        let fm = FileManager.default
        let destination = parent.appendingPathComponent("Flare Restored \(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: destination, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            for entry in manifest.files {
                let source = try regularFile(entry.path, in: dataFolder(in: package))
                let target = destination.appendingPathComponent(entry.path)
                try fm.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                try fm.copyItem(at: source, to: target)
                guard try digest(target, expectedBytes: entry.bytes) == entry.sha256 else { throw FailureReason("The restore changed while being copied: \(entry.path)") }
            }
            return destination
        } catch {
            try? fm.removeItem(at: destination)
            throw error
        }
    }

    private static func regularFile(_ path: String, in directory: URL) throws -> URL {
        var cursor = directory
        let root = try cursor.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard root.isSymbolicLink != true, root.isDirectory == true else { throw FailureReason("Export data must be a real directory.") }
        let pieces = path.split(separator: "/")
        for (index, piece) in pieces.enumerated() {
            cursor.appendPathComponent(String(piece))
            let values = try cursor.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey, .isRegularFileKey])
            guard values.isSymbolicLink != true, index == pieces.count - 1 ? values.isRegularFile == true : values.isDirectory == true else {
                throw FailureReason("Export refuses links or missing files: \(path)")
            }
        }
        return cursor
    }

    private static func digest(_ file: URL, expectedBytes: Int64) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hash = SHA256(), count: Int64 = 0
        while let chunk = try handle.read(upToCount: 1024 * 1024), !chunk.isEmpty {
            count += Int64(chunk.count)
            guard count <= expectedBytes else { throw FailureReason("Export file changed while reading: \(file.lastPathComponent)") }
            hash.update(data: chunk)
        }
        guard count == expectedBytes else { throw FailureReason("Export file size changed: \(file.lastPathComponent)") }
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
