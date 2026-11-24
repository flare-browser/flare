import CryptoKit
import Foundation

struct ExtensionInstallation: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var version: String
    var profile: UUID?
    var enabled: Bool
    var fingerprint: String
    var permissions: [String]
    var websites: [String]
}

struct ExtensionCatalog: VersionedDocument {
    static let fileName = "extensions.json"
    static let currentVersion = 1
    var version = 1
    var installations: [ExtensionInstallation] = []
    func sanitized() -> Self {
        var next = self, seen = Set<UUID>()
        next.installations = installations.filter {
            seen.insert($0.id).inserted && !$0.name.isEmpty && $0.name.count <= 300 && $0.version.count <= 200 &&
            $0.fingerprint.count == 64 && $0.fingerprint.allSatisfy(\.isHexDigit) &&
            $0.permissions.count <= 100 && $0.websites.count <= 1_000 &&
            ($0.permissions + $0.websites).allSatisfy { $0.count <= 2_048 }
        }
        return next
    }
}

/// An installed extension is a frozen local copy. Links and special files cannot escape its resource root.
enum ExtensionPackage {
    static let maxFiles = 4_096
    static let maxFileBytes = 16 * 1024 * 1024
    static let maxBytes = 128 * 1024 * 1024
    struct Entry { var path: String; var bytes: Int }
    struct Inventory { var entries: [Entry]; var fingerprint: String }

    static func inventory(_ directory: URL) throws -> Inventory {
        let fm = FileManager.default
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let rootValues = try directory.resourceValues(forKeys: keys)
        guard rootValues.isDirectory == true && rootValues.isSymbolicLink != true else { throw FailureReason("Choose an unpacked extension folder, not a link or CRX file.") }
        var entries: [Entry] = [], total = 0, visited = 0
        func walk(_ base: URL, _ prefix: String, _ depth: Int) throws {
            guard depth <= 32 else { throw FailureReason("The extension is nested too deeply.") }
            for url in try fm.contentsOfDirectory(at: base, includingPropertiesForKeys: Array(keys)).sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
                visited += 1
                guard visited <= maxFiles * 2 else { throw FailureReason("The extension contains too many folders or files.") }
                let relative = prefix + url.lastPathComponent
                let values = try url.resourceValues(forKeys: keys)
                guard values.isSymbolicLink != true else { throw FailureReason("Extension folders cannot contain links: \(relative)") }
                if values.isDirectory == true { try walk(url, relative + "/", depth + 1); continue }
                guard values.isRegularFile == true else { throw FailureReason("Extension folders cannot contain special files: \(relative)") }
                let size = values.fileSize ?? Int.max
                guard size <= maxFileBytes, total <= maxBytes - size, entries.count < maxFiles else { throw FailureReason("The extension exceeds Flare’s package size limit.") }
                total += size
                entries.append(Entry(path: relative, bytes: size))
            }
        }
        try walk(directory, "", 0)
        guard entries.contains(where: { $0.path == "manifest.json" }) else { throw FailureReason("This folder has no manifest.json.") }
        var hash = SHA256()
        for entry in entries.sorted(by: { $0.path < $1.path }) {
            hash.update(data: Data("\(entry.path.utf8.count):\(entry.bytes):".utf8)); hash.update(data: Data(entry.path.utf8))
            let file = try FileHandle(forReadingFrom: directory.appendingPathComponent(entry.path))
            defer { try? file.close() }
            let bytes = try file.read(upToCount: maxFileBytes + 1) ?? Data()
            guard bytes.count == entry.bytes else { throw FailureReason("The extension changed while it was being read.") }
            hash.update(data: bytes); hash.update(data: Data([0]))
        }
        return Inventory(entries: entries, fingerprint: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func copy(_ source: URL, to target: URL) throws -> Inventory {
        let before = try inventory(source)
        let fm = FileManager.default
        guard !fm.fileExists(atPath: target.path) else { throw FailureReason("That extension destination already exists.") }
        try fm.createDirectory(at: target, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        do {
            for entry in before.entries {
                let destination = target.appendingPathComponent(entry.path)
                try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                // Read bounded bytes instead of following a link through copyItem.
                let data = try BookmarkFile.read(source.appendingPathComponent(entry.path))
                guard data.count == entry.bytes else { throw FailureReason("The extension changed during installation.") }
                try data.write(to: destination, options: .atomic)
            }
            let after = try inventory(target)
            guard before.fingerprint == after.fingerprint else { throw FailureReason("The extension changed during installation.") }
            return after
        } catch {
            try? fm.removeItem(at: target)
            throw error
        }
    }
}
