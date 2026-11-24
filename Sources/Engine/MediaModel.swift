import AppKit
import Combine
import ImageIO
import PDFKit

@MainActor
final class MediaModel: ObservableObject {
    static let maxFileBytes = 50 * 1024 * 1024
    static let maxPixels = 50_000_000
    @Published private(set) var document = MediaDocument()
    @Published private(set) var error: String?
    @Published private(set) var importing = false
    private var videoImportActive = false
    private var importTask: Task<Void, Never>?
    private let store: DocumentStore<MediaDocument>?
    private let directory: URL?
    private var loadProblem: String?
    var onProblem: ((String) -> Void)?
    init(store: DocumentStore<MediaDocument>?) {
        self.store = store
        directory = store?.directory.appendingPathComponent("Media", isDirectory: true)
        switch store?.load() ?? .none {
        case .none: break
        case .loaded(let document): self.document = document
        case .unreadable(let reason): loadProblem = "Media could not be read: \(reason). The original is preserved before the next save."
        }
    }
    deinit { importTask?.cancel() }
    /// One bounded batch at a time; cancellation also stops AVFoundation loading and thumbnail generation.
    func importFiles(_ urls: [URL]) {
        guard !importing else { return }
        guard urls.count <= 20 else { fail("Import up to 20 files at a time."); return }
        importing = true
        importTask = Task { [weak self] in
            for url in urls {
                guard !Task.isCancelled, let self else { break }
                if MediaDocument.extensions(for: .video).contains(url.pathExtension.lowercased()) {
                    _ = await self.importVideo(url)
                } else { _ = self.importFile(url) }
            }
            self?.importing = false
            self?.importTask = nil
        }
    }
    func cancelImport() { importTask?.cancel() }
    /// Application termination can await this barrier before exiting, so owned staging files finish cleanup.
    func cancelImportAndWait() async {
        let task = importTask
        task?.cancel()
        await task?.value
    }
    @discardableResult func importVideo(_ url: URL) async -> MediaItem? {
        guard !videoImportActive else { fail("A video import is already running."); return nil }
        videoImportActive = true
        defer { videoImportActive = false }
        guard let directory, document.items.count < 1000 else { fail("Media storage unavailable or 1,000-item limit reached."); return nil }
        let id = UUID()
        let ext = url.pathExtension.lowercased()
        let staging = directory.appendingPathComponent(".imports", isDirectory: true).appendingPathComponent("\(id.uuidString).\(ext)")
        let worker = Task.detached { try await LocalVideoImport.prepare(source: url, destination: staging) }
        do {
            let prepared = try await withTaskCancellationHandler(operation: { try await worker.value }, onCancel: { worker.cancel() })
            do { try Task.checkCancellation() }
            catch { try FileManager.default.removeItem(at: staging); throw error }
            guard document.items.count < 1000 else { try FileManager.default.removeItem(at: staging); throw FailureReason("Media library creation limit: 1,000 items.") }
            let item = MediaItem(id: id, title: url.deletingPathExtension().lastPathComponent, fileName: "\(id.uuidString).\(ext)", kind: .video, sourceURL: nil, createdAt: Date(), video: prepared.metadata)
            let final = directory.appendingPathComponent(item.fileName)
            try FileManager.default.moveItem(at: staging, to: final)
            if let thumbnail = prepared.thumbnail {
                do { try StoreFiles.write(thumbnail, to: directory.appendingPathComponent("\(id.uuidString).thumb.jpg")) }
                catch { onProblem?("Video imported without a poster: \(error.localizedDescription)") }
            }
            var next = document; next.items.append(item)
            do { if let kept = try store?.save(next) { onProblem?("Previous media metadata kept at \(kept.path).") } }
            catch { throw FailureReason("Video kept at \(final.path), but metadata could not be saved: \(error.localizedDescription)") }
            document = next.sanitized(); error = nil
            return document.items.first { $0.id == id }
        } catch is CancellationError { return nil }
        catch {
            if FileManager.default.fileExists(atPath: staging.path) {
                do { try FileManager.default.removeItem(at: staging) }
                catch { onProblem?("Temporary video remains at \(staging.path): \(error.localizedDescription)") }
            }
            fail(error.localizedDescription); return nil
        }
    }
    func reportLoadProblem() { if let loadProblem { fail(loadProblem); self.loadProblem = nil } }
    func fileURL(_ item: MediaItem) -> URL? {
        guard MediaDocument(items: [item]).sanitized().items.count == 1 else { return nil }
        return directory?.appendingPathComponent(item.fileName)
    }
    @discardableResult func importFile(_ url: URL) -> MediaItem? {
        do {
            guard url.isFileURL else { throw FailureReason("Choose a local file.") }
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            let size = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard size.isRegularFile == true, let bytes = size.fileSize, bytes <= Self.maxFileBytes else { throw FailureReason("Choose a regular image or PDF up to 50 MB.") }
            let input = try FileHandle(forReadingFrom: url)
            defer { try? input.close() }
            let data = try input.read(upToCount: Self.maxFileBytes + 1) ?? Data()
            guard data.count <= Self.maxFileBytes else { throw FailureReason("File exceeds 50 MB.") }
            return add(data, title: url.deletingPathExtension().lastPathComponent, sourceURL: nil)
        } catch { fail((error as? FailureReason)?.description ?? error.localizedDescription); return nil }
    }
    /// The stored item, or nil (with `error` set) when the data was refused or could not be kept.
    @discardableResult func add(_ data: Data, title: String, sourceURL: String?) -> MediaItem? {
        do {
            guard data.count <= Self.maxFileBytes, let directory else { throw FailureReason("Media storage is unavailable, or the file exceeds 50 MB.") }
            let kind: MediaKind, ext: String
            if data.starts(with: Data("%PDF-".utf8)), let pdf = PDFDocument(data: data), pdf.pageCount > 0, pdf.pageCount <= 1000 {
                kind = .pdf; ext = "pdf"
            } else if let image = CGImageSourceCreateWithData(data as CFData, nil),
                      let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                      let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
                      width > 0, height > 0, width <= Self.maxPixels / height,
                      let type = CGImageSourceGetType(image) as String? {
                let types = ["public.png": "png", "public.jpeg": "jpg", "public.heic": "heic", "com.compuserve.gif": "gif", "org.webmproject.webp": "webp"]
                guard let suffix = types[type] else { throw FailureReason("Supported images: PNG, JPEG, HEIC, GIF and WebP.") }
                kind = .image; ext = suffix
            } else { throw FailureReason("Choose a valid image (up to 50 million pixels) or PDF (up to 1,000 pages).") }
            guard document.items.count < 1000 else { throw FailureReason("Media library creation limit: 1,000 items.") }
            let id = UUID()
            let item = MediaItem(id: id, title: title, fileName: "\(id.uuidString).\(ext)", kind: kind, sourceURL: sourceURL, createdAt: Date())
            try StoreFiles.write(data, to: directory.appendingPathComponent(item.fileName))
            var next = document; next.items.append(item)
            // If metadata fails to save, retain the owned file and identify it in the error for recovery.
            do { if let kept = try store?.save(next) { onProblem?("Previous media metadata kept at \(kept.path).") } }
            catch { throw FailureReason("Media file kept at \(directory.appendingPathComponent(item.fileName).path), but metadata could not be saved: \(error.localizedDescription)") }
            document = next.sanitized(); error = nil
            return document.items.first { $0.id == id }
        } catch { fail((error as? FailureReason)?.description ?? error.localizedDescription); return nil }
    }
    func rename(_ id: UUID, to title: String) {
        guard !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        var next = document
        guard let index = next.items.firstIndex(where: { $0.id == id }) else { return }
        next.items[index].title = title; adopt(next)
    }
    /// Replaces an image item's picture with `data` (a refreshed live capture), keeping its identity and title. The new
    /// picture must be the same format, so the file name stays right; returns false (with `error` set) otherwise.
    func replaceImage(_ id: UUID, with data: Data) -> Bool {
        guard let item = item(id), item.kind == .image, let url = fileURL(item) else { fail("That picture is no longer in the Media Library."); return false }
        guard data.count <= Self.maxFileBytes, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source) as String?,
              (type == "public.png" && url.pathExtension == "png") || (type == "public.jpeg" && url.pathExtension == "jpg"),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width <= Self.maxPixels / height else { fail("The new picture is not a usable image."); return false }
        do { try StoreFiles.write(data, to: url); error = nil; objectWillChange.send(); return true }
        catch { fail("Could not replace the picture: \(error.localizedDescription)"); return false }
    }
    /// Removes metadata only. The managed file remains available in Finder.
    func remove(_ id: UUID) { var next = document; next.items.removeAll { $0.id == id }; adopt(next) }
    func item(_ id: UUID) -> MediaItem? { document.items.first { $0.id == id } }
    func thumbnail(_ item: MediaItem, maxPixels: Int = 400) -> NSImage? {
        guard let file = fileURL(item) else { return nil }
        let url = item.kind == .video ? file.deletingLastPathComponent().appendingPathComponent("\(item.id.uuidString).thumb.jpg") : file
        guard item.kind != .pdf, let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: maxPixels] as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }
    /// Width and height in pixels as stored, or nil for a PDF or an unreadable file.
    func pixelSize(_ item: MediaItem) -> (width: Double, height: Double)? {
        guard item.kind == .image, let url = fileURL(item), let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int, let height = props[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return (Double(width), Double(height))
    }
    private func adopt(_ next: MediaDocument) {
        do { _ = try store?.save(next); document = next.sanitized(); error = nil } catch { fail((error as? FailureReason)?.description ?? error.localizedDescription) }
    }
    private func fail(_ message: String) { error = message; onProblem?(message) }
}
