import AppKit
import AVFoundation

/// Inspects only the private, bounded local copy. External movie references are forbidden.
enum LocalVideoImport {
    static let maxBytes = VideoMetadata.maxBytes
    struct Prepared {
        let metadata: VideoMetadata
        let thumbnail: Data?
    }
    static func asset(_ url: URL) -> AVURLAsset {
        AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: NSNumber(value: 0xFFFF)])
    }
    static func prepare(source: URL, destination: URL) async throws -> Prepared {
        guard source.isFileURL, MediaDocument.extensions(for: .video).contains(source.pathExtension.lowercased()) else {
            throw FailureReason("Choose a local MP4, M4V or MOV video.")
        }
        let access = source.startAccessingSecurityScopedResource()
        defer { if access { source.stopAccessingSecurityScopedResource() } }
        let values = try source.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true, let size = values.fileSize, size > 0, size <= maxBytes else {
            throw FailureReason("Choose a regular video file up to 512 MB.")
        }
        try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: destination.path, contents: nil) else { throw FailureReason("Could not create the local video copy.") }
        do {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            let output = try FileHandle(forWritingTo: destination)
            defer { try? output.close() }
            var count = 0
            while true {
                try Task.checkCancellation()
                let chunk = try input.read(upToCount: 1024 * 1024) ?? Data()
                if chunk.isEmpty { break }
                guard chunk.count <= maxBytes - count else { throw FailureReason("Video exceeds 512 MB.") }
                count += chunk.count
                try output.write(contentsOf: chunk)
            }
            try output.synchronize()
            try Task.checkCancellation()
            let asset = asset(destination)
            return try await withTaskCancellationHandler(operation: {
                let playable = try await asset.load(.isPlayable)
                let duration = try await asset.load(.duration).seconds
                let tracks = try await asset.loadTracks(withMediaType: .video)
                guard playable, let track = tracks.first else { throw FailureReason("This file has no supported playable video track.") }
                let size = try await track.load(.naturalSize)
                let transform = try await track.load(.preferredTransform)
                let displayed = size.applying(transform)
                let metadata = VideoMetadata(duration: duration, width: abs(displayed.width), height: abs(displayed.height), byteCount: count)
                guard metadata.isValid else { throw FailureReason("Video must be at most 24 hours and 16,384 pixels per dimension.") }
                try Task.checkCancellation()
                let generator = AVAssetImageGenerator(asset: asset)
                generator.appliesPreferredTrackTransform = true
                generator.maximumSize = CGSize(width: 480, height: 480)
                let thumbnail: Data? = try await withTaskCancellationHandler(operation: {
                    // A valid movie without a decodable poster remains importable.
                    let result = try? await generator.image(at: CMTime(seconds: min(1, duration / 2), preferredTimescale: 600))
                    try Task.checkCancellation()
                    return result.flatMap { NSBitmapImageRep(cgImage: $0.image).representation(using: .jpeg, properties: [.compressionFactor: 0.8]) }
                }, onCancel: { generator.cancelAllCGImageGeneration() })
                return Prepared(metadata: metadata, thumbnail: thumbnail)
            }, onCancel: { asset.cancelLoading() })
        } catch {
            do { try FileManager.default.removeItem(at: destination) }
            catch { throw FailureReason("Import failed; temporary video remains at \(destination.path): \(error.localizedDescription)") }
            throw error
        }
    }
}
