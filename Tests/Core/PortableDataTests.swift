import Foundation

func runPortableDataTests(root: URL) {
    let fm = FileManager.default
    let source = freshDirectory(root, "portable-source"), output = freshDirectory(root, "portable-out")
    let profile = UUID(), window = UUID()
    let paths = ["session.json", "browser-document.json", "history.json", "profile-settings/\(profile.uuidString.lowercased())/sites.json",
                 "windows/\(window.uuidString)/window-selection.json", "Media/one.png"]
    for path in paths {
        let url = source.appendingPathComponent(path)
        try! fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try! Data("original:\(path)".utf8).write(to: url)
    }
    let ignored = source.appendingPathComponent("Cache")
    try! fm.createDirectory(at: ignored, withIntermediateDirectories: true)
    try! Data("not portable".utf8).write(to: ignored.appendingPathComponent("secret.json"))
    let report = try! DataExport.export(workspaces: [], dataDirectory: source, to: output)
    let manifest = try! PortableData.verify(report.folder)
    guard !manifest.files.isEmpty else { return check(false, "portable fixture exports its files") }
    check(Set(manifest.files.map(\.path)) == Set(paths), "portable exports include Profile and window documents while excluding caches")
    let copy = try! PortableData.restore(report.folder, into: output)
    check(paths.allSatisfy { bytes(copy.appendingPathComponent($0)) == bytes(source.appendingPathComponent($0)) }, "restored data preserves document owners and exact file bytes")
    let second = try! PortableData.restore(report.folder, into: output)
    check(copy != second && paths.allSatisfy { exists(copy.appendingPathComponent($0)) }, "restoring again creates a new copy without overwriting a previous restore")
    let corrupted = report.folder.appendingPathComponent("Flare Data/history.json")
    try! Data("tampered".utf8).write(to: corrupted)
    check((try? PortableData.verify(report.folder)) == nil, "a changed export fails checksum verification")
    let before = Set(files(in: output))
    check((try? PortableData.restore(report.folder, into: output)) == nil && Set(files(in: output)) == before, "invalid exports create no partial restore")
    try! Data("original:history.json".utf8).write(to: corrupted)
    let manifestURL = report.folder.appendingPathComponent(PortableDataManifest.fileName)
    var malicious = manifest
    malicious.files[0].path = "../escape.json"
    try! FlareJSON.encoder().encode(malicious).write(to: manifestURL)
    check((try? PortableData.verify(report.folder)) == nil, "manifest paths cannot escape their data root")
    malicious = manifest; malicious.files.append(manifest.files[0])
    try! FlareJSON.encoder().encode(malicious).write(to: manifestURL)
    check((try? PortableData.verify(report.folder)) == nil, "duplicate manifest paths are refused")
    try! FlareJSON.encoder().encode(manifest).write(to: manifestURL)
    let profileFolder = report.folder.appendingPathComponent("Flare Data/profile-settings/\(profile.uuidString.lowercased())")
    let held = output.appendingPathComponent("held-profile")
    try! fm.moveItem(at: profileFolder, to: held)
    try! fm.createSymbolicLink(at: profileFolder, withDestinationURL: held)
    check((try? PortableData.verify(report.folder)) == nil, "restore refuses an ancestor symlink even when the file hash matches")
    check(!PortableData.includes("Media/../../escape") && !PortableData.includes("profile-settings/no-uuid/sites.json")
          && !PortableData.includes("/history.json"), "only explicitly portable owner paths enter the package")
}
