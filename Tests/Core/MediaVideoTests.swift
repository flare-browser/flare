import AppKit
import AVFoundation
import UniformTypeIdentifiers

/// Async scoped coverage; the integrating runner must await this on the main actor.
@MainActor
func runMediaVideoTests(root: URL) async {
    let dir = root.appendingPathComponent("local-video-tests")
    do {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let source = dir.appendingPathComponent("fixture.mov")
        try await writeMediaVideoFixture(to: source)
        let store = DocumentStore<MediaDocument>(directory: dir.appendingPathComponent("store"))
        let model = MediaModel(store: store)
        guard let item = await model.importVideo(source) else { check(false, "local video fixture imports: \(model.error ?? "unknown")"); return }
        check(item.kind == .video && item.video?.isValid == true, "video import records validated duration, dimensions and byte count")
        check(item.video?.width == 32 && item.video?.height == 24, "video metadata uses track dimensions")
        let originalBytes = try Data(contentsOf: source)
        check(model.fileURL(item).flatMap { try? Data(contentsOf: $0) } == originalBytes, "video import preserves original bytes")
        check(NSItemProvider(object: source as NSURL).hasItemConformingToTypeIdentifier(UTType.fileURL.identifier), "native drag provider advertises a file URL")
        check(model.thumbnail(item) != nil, "video import creates a bounded persisted poster")
        check(MediaModel(store: store).document == model.document, "video metadata reloads from disk")
        var wrong = item; wrong.fileName = "\(item.id.uuidString).png"
        check(MediaDocument(items: [wrong]).sanitized().items.isEmpty, "video kind cannot claim an image filename")
        var invalid = item; invalid.video?.duration = .infinity
        check(MediaDocument(items: [invalid]).sanitized().items.isEmpty, "nonfinite video metadata is refused")
        let before = model.document
        let bad = dir.appendingPathComponent("bad.mov")
        try Data("not a movie".utf8).write(to: bad)
        let refused = await model.importVideo(bad)
        check(refused == nil && model.document == before, "malformed movie leaves metadata unchanged")
        let staged = store.directory.appendingPathComponent("Media/.imports")
        let failedStaging = try FileManager.default.contentsOfDirectory(atPath: staged.path)
        check(failedStaging.isEmpty, "failed import cleans its staging copy")
        let cancelled = Task { @MainActor in await model.importVideo(source) }
        cancelled.cancel()
        let result = await cancelled.value
        check(result == nil && model.document == before, "cancelled video import cannot publish an item")
        let cancelledStaging = try FileManager.default.contentsOfDirectory(atPath: staged.path)
        check(cancelledStaging.isEmpty, "cancelled import cleans its staging copy")
        model.importFiles([source])
        await model.cancelImportAndWait()
        check(!model.importing && model.document == before, "batch cancellation waits for completion without publishing an item")
        let padded = dir.appendingPathComponent("padded.mov")
        try FileManager.default.copyItem(at: source, to: padded)
        let paddedHandle = try FileHandle(forWritingTo: padded)
        try paddedHandle.truncate(atOffset: 128 * 1024 * 1024); try paddedHandle.close()
        let activeCopy = dir.appendingPathComponent("active-copy.mov")
        let copying = Task.detached { try await LocalVideoImport.prepare(source: padded, destination: activeCopy) }
        var observedCopy = false
        for _ in 0..<500 {
            if let bytes = try? activeCopy.resourceValues(forKeys: [.fileSizeKey]).fileSize, bytes > 0 {
                observedCopy = true; break
            }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        copying.cancel()
        var cancelledDuringCopy = false
        do { _ = try await copying.value } catch is CancellationError { cancelledDuringCopy = true } catch { }
        check(observedCopy && cancelledDuringCopy, "cancellation interrupts an observed active video copy")
        check(!FileManager.default.fileExists(atPath: activeCopy.path), "active-copy cancellation removes the owned partial file")
        let remote = await model.importVideo(URL(string: "https://example.invalid/video.mov")!)
        check(remote == nil && model.document == before, "video import refuses remote URLs without fetching")
        let oversized = dir.appendingPathComponent("large.mov")
        _ = FileManager.default.createFile(atPath: oversized.path, contents: nil)
        let handle = try FileHandle(forWritingTo: oversized)
        try handle.truncate(atOffset: UInt64(LocalVideoImport.maxBytes + 1)); try handle.close()
        let large = await model.importVideo(oversized)
        check(large == nil && model.document == before, "oversized video is refused before copying")
        let legacy = MediaItem(id: UUID(), title: "Old", fileName: "unused", kind: .image, sourceURL: nil, createdAt: Date())
        var json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacy)) as! [String: Any]
        json.removeValue(forKey: "video")
        let decoded = try JSONDecoder().decode(MediaItem.self, from: JSONSerialization.data(withJSONObject: json))
        check(decoded.video == nil && decoded.kind == .image, "pre-video media items still decode")
        let settings = try JSONDecoder().decode(AppSettings.self, from: Data("{\"version\":1}".utf8))
        check(settings.libraryRecentFiles && settings.libraryRecentImages && settings.libraryRecentPDFs && settings.libraryRecentVideos && settings.libraryRecentOtherFiles, "legacy settings receive recent-file defaults")
        var preferences = settings; preferences.libraryRecentVideos = false; preferences.libraryRecentOtherFiles = false
        let restored = try JSONDecoder().decode(AppSettings.self, from: JSONEncoder().encode(preferences))
        check(restored == preferences, "explicit file-type preferences round-trip")
    } catch { check(false, "video scoped tests: \(error.localizedDescription)") }
}

private func writeMediaVideoFixture(to url: URL) async throws {
    let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 32, AVVideoHeightKey: 24])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 32, kCVPixelBufferHeightKey as String: 24])
    guard writer.canAdd(input) else { throw FailureReason("Fixture encoder unavailable") }
    writer.add(input)
    guard writer.startWriting() else { throw writer.error ?? FailureReason("Fixture start failed") }
    writer.startSession(atSourceTime: .zero)
    var pixel: CVPixelBuffer?
    guard CVPixelBufferCreate(kCFAllocatorDefault, 32, 24, kCVPixelFormatType_32ARGB, nil, &pixel) == kCVReturnSuccess, let pixel else { throw FailureReason("Fixture pixel allocation failed") }
    CVPixelBufferLockBaseAddress(pixel, [])
    if let base = CVPixelBufferGetBaseAddress(pixel) { memset(base, 0x80, CVPixelBufferGetDataSize(pixel)) }
    CVPixelBufferUnlockBaseAddress(pixel, [])
    for frame in 0..<2 {
        var attempts = 0
        while !input.isReadyForMoreMediaData && attempts < 500 {
            try await Task.sleep(nanoseconds: 10_000_000); attempts += 1
        }
        guard input.isReadyForMoreMediaData, adaptor.append(pixel, withPresentationTime: CMTime(value: Int64(frame), timescale: 1)) else {
            writer.cancelWriting(); throw writer.error ?? FailureReason("Fixture append failed")
        }
    }
    input.markAsFinished()
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? FailureReason("Fixture finish failed") }
}
