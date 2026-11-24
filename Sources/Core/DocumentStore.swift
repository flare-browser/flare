import Foundation

/// JSON settings shared by every file Flare writes. Dates use Foundation's default: seconds since 2001-01-01 UTC, which
/// round-trips a `Date` exactly (epoch seconds do not).
enum FlareJSON {
    static func encoder(pretty: Bool = false) -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = pretty ? [.prettyPrinted, .sortedKeys] : [.sortedKeys]
        return encoder
    }

    static func sameFacts(_ original: Data, _ normalized: Data) -> Bool {
        guard let a = (try? JSONSerialization.jsonObject(with: original)) as? NSDictionary,
              let b = (try? JSONSerialization.jsonObject(with: normalized)) as? NSDictionary else { return false }
        return a.isEqual(b)
    }

    static func decoder() -> JSONDecoder {
        JSONDecoder()
    }
}

/// A whole-file, versioned document (history, downloads). Session and settings have their own stores because they
/// migrate or tolerate missing fields; these are plain logs.
protocol VersionedDocument: Codable, Equatable {
    static var fileName: String { get }
    static var currentVersion: Int { get }
    /// Re-validates every field, whether from memory or disk.
    func sanitized() -> Self
}

/// Reads and writes one `VersionedDocument`. Same safety rules as the session store: loading never writes, an
/// unreadable file is copied aside before the first overwrite, and a failed copy aborts the write.
final class DocumentStore<Document: VersionedDocument> {
    enum LoadResult: Equatable {
        case none
        case loaded(Document)
        case unreadable(String)
    }

    let directory: URL
    var fileURL: URL { directory.appendingPathComponent(Document.fileName) }

    /// File signature after our last successful write; nil forces the preserve check on the next save.
    private var lastWritten: StoreFiles.Signature?

    init(directory: URL) { self.directory = directory }

    private static func classify(_ data: Data) -> Result<Document, FailureReason> {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            return .failure(FailureReason("not a JSON object"))
        }
        guard let version = object["version"] as? Int, version == Document.currentVersion else {
            return .failure(FailureReason("unsupported version \(object["version"].map { "\($0)" } ?? "(missing)")"))
        }
        do { return .success(try FlareJSON.decoder().decode(Document.self, from: data).sanitized()) }
        catch { return .failure(FailureReason("invalid data: \(error.localizedDescription)")) }
    }

    func load() -> LoadResult {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return .none }
        let data: Data
        do { data = try Data(contentsOf: fileURL) } catch { return .unreadable(error.localizedDescription) }
        switch Self.classify(data) {
        case .success(let document):
            return .loaded(document)
        case .failure(let reason):
            return .unreadable(reason.description)
        }
    }

    /// Writes the document; returns where an unreadable previous file was kept, if this write replaced one.
    @discardableResult
    func save(_ document: Document) throws -> URL? {
        var preserved: URL?
        if FileManager.default.fileExists(atPath: fileURL.path), StoreFiles.signature(of: fileURL) != lastWritten {
            lastWritten = nil
            let bytes = try Data(contentsOf: fileURL)
            let raw = try? FlareJSON.decoder().decode(Document.self, from: bytes)
            let needsPreservation: Bool
            switch Self.classify(bytes) {
            case .failure: needsPreservation = true
            case .success: needsPreservation = raw.flatMap { try? FlareJSON.encoder().encode($0.sanitized()) }.map { !FlareJSON.sameFacts(bytes, $0) } ?? true
            }
            if needsPreservation {
                let stem = (Document.fileName as NSString).deletingPathExtension
                preserved = try StoreFiles.preserve(fileURL, as: "\(stem).preserved-\(StoreFiles.timestamp()).json")
            }
        }
        lastWritten = nil
        try StoreFiles.write(try FlareJSON.encoder().encode(document.sanitized()), to: fileURL)
        lastWritten = StoreFiles.signature(of: fileURL)
        return preserved
    }
}
