import Foundation

/// File primitives shared by the session and settings stores.
/// Nothing here ever overwrites a file it did not create in the same call.
enum StoreFiles {
    static func defaultDirectory() -> URL {
        let environment = ProcessInfo.processInfo.environment
        if let override = environment["FLARE_DATA_DIR"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent(directoryName, isDirectory: true)
    }

    /// Name of the product's folder inside Application Support.
    static let directoryName = "Flare"

    /// Atomic write, mode 0600 inside a 0700 directory.
    static func write(_ data: Data, to file: URL) throws {
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700])
        try data.write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    /// Copies `file` byte-for-byte to a sibling called `name` (or `name` with a counter before the extension if it is
    /// taken). Existing files are never replaced. Returns the copy's location.
    static func preserve(_ file: URL, as name: String) throws -> URL {
        let data = try Data(contentsOf: file)
        let directory = file.deletingLastPathComponent()
        let stem = (name as NSString).deletingPathExtension
        let ext = (name as NSString).pathExtension
        var candidate = directory.appendingPathComponent(name)
        var counter = 2
        while true {
            do {
                try data.write(to: candidate, options: .withoutOverwriting)
                try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: candidate.path)
                return candidate
            } catch let error as CocoaError where error.code == .fileWriteFileExists {
                candidate = directory.appendingPathComponent(ext.isEmpty ? "\(stem)-\(counter)" : "\(stem)-\(counter).\(ext)")
                counter += 1
            }
        }
    }

    /// Cheap external-change detector: modification date and size of `file`, or nil when it cannot be read.
    struct Signature: Equatable { let modified: Date; let size: Int }

    static func signature(of file: URL) -> Signature? {
        guard let a = try? FileManager.default.attributesOfItem(atPath: file.path),
              let m = a[.modificationDate] as? Date, let n = a[.size] as? NSNumber else { return nil }
        return Signature(modified: m, size: n.intValue)
    }

    static func timestamp() -> String {
        ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
    }
}
