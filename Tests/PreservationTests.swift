import Foundation

@MainActor
func runPreservationTests(root: URL) {
    let dir = freshDirectory(root, "retention")
    var oversized = BrowserModel.fresh()
    let ws = oversized.currentWorkspace.id
    oversized.workspaces[0].tabs = (0..<(BrowserModel.maxTabsPerWorkspace + 3)).map {
        TabRecord(id: UUID(), url: "https://retained.test/\($0)", title: "\($0)", lastActiveAt: Date())
    }
    let store = SessionStore(directory: dir)
    try! store.save(oversized)
    if case .restored(let back) = SessionStore(directory: dir).load() {
        check(back.workspaces[0].tabs.count == BrowserModel.maxTabsPerWorkspace + 3, "loading and saving retain an oversized tab dataset")
        var full = back
        do { try full.addTab(TabRecord(id: UUID(), url: nil, title: "", lastActiveAt: Date()), select: false); check(false, "oversized additions refused") }
        catch { check(full.workspace(ws)?.tabs.count == oversized.workspaces[0].tabs.count, "refusing additions preserves the loaded dataset") }
    } else { check(false, "oversized session loads") }
    // A current-format file needing normalization must also be backed up, not just older versions.
    oversized.workspaces[0].name = "\u{0001}Retained"
    let bytes = try! FlareJSON.encoder().encode(oversized)
    try! bytes.write(to: store.fileURL)
    _ = store.load()
    let report = try! store.save(oversized.sanitized())
    check(report.preservedOriginal.flatMap { try? Data(contentsOf: $0) } == bytes, "normalization preserves current-format source bytes")
    let external = Data("{\"version\":999,\"future\":true}".utf8)
    try! external.write(to: store.fileURL)
    let externalReport = try! store.save(oversized)
    check(externalReport.preservedOriginal.flatMap { try? Data(contentsOf: $0) } == external, "a later external unknown-version edit is preserved before writing")

    let unknownFields = Data("{\"version\":\(BrowserModel.currentVersion),\"selectedWorkspaceID\":\"\(ws.uuidString)\",\"workspaces\":[],\"favorites\":[],\"archive\":[],\"futureData\":42}".utf8)
    try! unknownFields.write(to: store.fileURL)
    let unknownReport = try! store.save(oversized)
    check(unknownReport.preservedOriginal.flatMap { try? Data(contentsOf: $0) } == unknownFields, "unknown current-version fields are preserved before normalization")
    let reserved = dir.appendingPathComponent("reserved.txt")
    check(DownloadDestination.unique(in: dir, suggested: "reserved.txt", reserved: [reserved.path]).lastPathComponent == "reserved (1).txt", "simultaneous downloads reserve destinations before files exist")

    let historyStore = DocumentStore<HistoryLog>(directory: dir)
    var log = HistoryLog()
    log.entries = (0..<(HistoryLog.maxEntries + 2)).map {
        HistoryEntry(id: UUID(), url: "https://history.test/\($0)", title: "", firstVisit: Date(), lastVisit: Date(), visitCount: 1)
    }
    try! historyStore.save(log)
    if case .loaded(let back) = historyStore.load() { check(back.entries.count == log.entries.count, "loading history never silently caps imported records") }
    else { check(false, "oversized history loads") }
    try! external.write(to: historyStore.fileURL)
    let kept = try! historyStore.save(log)
    check(kept.flatMap { try? Data(contentsOf: $0) } == external, "document store preserves external future-version changes after an earlier load")
}
