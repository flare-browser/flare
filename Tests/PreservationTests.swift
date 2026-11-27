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
    // After a successful save the file is known-good: repeat saves go straight to the write, an external edit is noticed.
    let quiet = SessionStore(directory: freshDirectory(root, "save-signature"))
    try! quiet.save(oversized)
    check(try! quiet.save(oversized).preservedOriginal == nil, "a repeat save of our own file preserves nothing")
    let tampered = Data("{\"version\":999}".utf8)
    try! tampered.write(to: quiet.fileURL)
    check(try! quiet.save(oversized).preservedOriginal.flatMap { try? Data(contentsOf: $0) } == tampered, "an external edit after a save is preserved by the next save")
    let documents = DocumentStore<HistoryLog>(directory: freshDirectory(root, "doc-signature"))
    try! documents.save(HistoryLog())
    check(try! documents.save(HistoryLog()) == nil, "a repeat document save preserves nothing")
    try! tampered.write(to: documents.fileURL)
    check(try! documents.save(HistoryLog()) != nil, "an external document edit is preserved by the next save")

    // Deferred saves: frequent changes coalesce and are written off the caller's thread; flush and an immediate save win.
    let deferred = DocumentStore<HistoryLog>(directory: freshDirectory(root, "doc-deferred"))
    func entries(_ n: Int) -> HistoryLog {
        var log = HistoryLog()
        log.entries = (0..<n).map { HistoryEntry(id: UUID(), url: "https://deferred.test/\($0)", title: "", firstVisit: Date(), lastVisit: Date(), visitCount: 1) }
        return log
    }
    func onDisk() -> Int? { if case .loaded(let back) = deferred.load() { return back.entries.count }; return nil }
    deferred.saveSoon(entries(1), delay: 30)
    deferred.saveSoon(entries(2), delay: 30)
    check(onDisk() == nil && deferred.hasPendingWrite, "a deferred save does not write on the caller's thread")
    deferred.flush()
    check(onDisk() == 2 && !deferred.hasPendingWrite, "flush writes only the newest deferred document")
    deferred.saveSoon(entries(5), delay: 30)
    try! deferred.save(entries(3))
    deferred.flush()
    check(onDisk() == 3, "an immediate save supersedes an older deferred one, which is never written over it")
    deferred.saveSoon(entries(4), delay: 0.05)
    let waitUntil = Date().addingTimeInterval(3)
    while onDisk() != 4 && Date() < waitUntil { usleep(20_000) }
    check(onDisk() == 4, "a deferred save is written by itself shortly after")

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
