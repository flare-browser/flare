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

extension KeyedEncodingContainer {
    /// A `[UUID: UUID]` map as JSONEncoder writes it (a flat [key, value, …] list, since UUID keys are not strings), in key
    /// order. Swift's dictionary order changes from launch to launch; a re-encoded file that differs from the one read is
    /// taken for a damaged one and copied aside (`DocumentStore.write`), which left a `.preserved` copy on most launches.
    mutating func encodeSorted(_ map: [UUID: UUID], forKey key: Key) throws {
        var list = nestedUnkeyedContainer(forKey: key)
        for (from, to) in map.sorted(by: { $0.key.uuidString < $1.key.uuidString }) { try list.encode(from); try list.encode(to) }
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

    /// Every write runs here, so a deferred write and an immediate one never overlap and `lastWritten` has one owner.
    private let writer = DispatchQueue(label: "flare.document-store", qos: .utility)
    private let lock = NSLock()
    /// The newest document waiting for a deferred write (`saveSoon`), and whether a write for it is scheduled.
    private var pending: Document?
    private var pendingSanitized = false
    private var pendingScheduled = false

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

    /// Writes the document now; returns where an unreadable previous file was kept, if this write replaced one. A deferred
    /// write still waiting is dropped: the document saved here is the newer one.
    /// `sanitized`: the caller has just validated `document` (it is the result of `sanitized()`), so the write does not
    /// validate it a second time.
    @discardableResult
    func save(_ document: Document, sanitized: Bool = false) throws -> URL? {
        lock.lock(); pending = nil; lock.unlock()
        return try writer.sync { try write(document, sanitized: sanitized) }
    }

    /// For frequent, low-stakes changes (tab activity times, page titles and addresses): the newest document is written on a
    /// background queue at most once per `delay`, instead of on every change on the main thread. `flush()` writes it at once.
    func saveSoon(_ document: Document, delay: TimeInterval = 0.4, sanitized: Bool = false) {
        lock.lock()
        pending = document
        pendingSanitized = sanitized
        let schedule = !pendingScheduled
        pendingScheduled = true
        lock.unlock()
        guard schedule else { return }
        writer.asyncAfter(deadline: .now() + delay) { [weak self] in self?.writePending() }
    }

    /// Writes a deferred document now (window close, quit). Does nothing when none is waiting.
    func flush() { writer.sync { writePending() } }

    /// Whether a deferred write is waiting (for tests).
    var hasPendingWrite: Bool { lock.lock(); defer { lock.unlock() }; return pending != nil }

    private func writePending() {
        lock.lock()
        let document = pending
        let sanitized = pendingSanitized
        pending = nil
        pendingScheduled = false
        lock.unlock()
        if let document { _ = try? write(document, sanitized: sanitized) }
    }

    private func write(_ document: Document, sanitized: Bool = false) throws -> URL? {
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
        try StoreFiles.write(try FlareJSON.encoder().encode(sanitized ? document : document.sanitized()), to: fileURL)
        lastWritten = StoreFiles.signature(of: fileURL)
        return preserved
    }
}
