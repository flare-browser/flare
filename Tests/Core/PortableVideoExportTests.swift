import Foundation

func runPortableVideoExportTests(root: URL) {
    let directory = freshDirectory(root, "portable-video")
    let media = freshDirectory(directory, "Media")
    let video = media.appendingPathComponent(UUID().uuidString + ".mov")
    do {
        try Data("synthetic local bytes".utf8).write(to: video)
        let handle = try FileHandle(forWritingTo: video)
        try handle.truncate(atOffset: UInt64(PortableData.maxFileBytes + 1024)); try handle.close()
        let output = freshDirectory(root, "portable-video-output")
        let report = try DataExport.export(workspaces: [], dataDirectory: directory, to: output)
        let verified = try PortableData.verify(report.folder)
        check(verified.files.count == 1 && verified.files[0].bytes == PortableData.maxFileBytes + 1024,
              "accepted video-size media survives data export and checksum verification beyond the old image cap")
        let restored = try PortableData.restore(report.folder, into: output)
        check((try? FileManager.default.attributesOfItem(atPath: restored.appendingPathComponent("Media/" + video.lastPathComponent).path)[.size] as? NSNumber)?.int64Value == PortableData.maxFileBytes + 1024,
              "large local media restores with its original byte count")
    } catch { check(false, "large video export integration: \(error)") }
}
