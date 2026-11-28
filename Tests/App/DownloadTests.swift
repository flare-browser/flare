import Foundation

// Downloads in the Chromium preview, through the same layout bridge the native shell calls. No Chromium, no network, and
// every file lives under the test's temporary directory; opening and revealing are simulated.

private func event(_ scope: String, _ item: Int, _ state: String, path: String, target: String? = nil, url: String? = nil,
                   received: Int = 0, total: Int = 100, reason: Int? = nil, resumable: Bool = false) -> [String: Any] {
    var out: [String: Any] = ["scope": scope, "item": item, "state": state, "path": path, "received": received, "total": total, "resumable": resumable]
    if let target { out["target"] = target }
    if let url { out["url"] = url }
    if let reason { out["reason"] = reason }
    return out
}

func runChromiumDownloadTests(root: URL) {
    chromiumDownloadFilesSimulated = true
    let dir = root.appendingPathComponent("downloads", isDirectory: true)
    let files = freshDirectory(root, "download-files")
    let defaultFolder = freshDirectory(files, "Default Downloads")
    let chosen = freshDirectory(files, "Chosen")
    var owner: Bridge? = Bridge(dir)
    let window = UUID()
    let space = model(owner!.request("openWindow", window)).selectedWorkspaceID

    func plan(_ name: String = "report.pdf", _ extra: [String: Any] = [:]) -> [String: Any] {
        var fields: [String: Any] = ["name": name, "path": defaultFolder.path]
        for (key, value) in extra { fields[key] = value }
        return owner!.request("downloadPlan", window, fields)["download"] as? [String: Any] ?? [:]
    }
    func rows(_ isPrivate: Bool = false) -> [[String: Any]] { owner!.request("downloads", window, ["isPrivate": isPrivate])["downloads"] as? [[String: Any]] ?? [] }
    func send(_ fields: [String: Any]) { _ = owner!.request("downloadEvent", window, ["download": fields]) }
    func act(_ action: String, _ id: String?, _ isPrivate: Bool = false) -> [String: Any] {
        var fields: [String: Any] = ["name": action, "isPrivate": isPrivate]
        if let id { fields["id"] = id }
        return owner!.request("downloadAction", window, fields)
    }

    // The chosen folder and "ask where to save", applied by the plan the CEF handler follows.
    var base = plan()
    check(base["intervene"] as? Bool == false && base["path"] as? String == defaultFolder.appendingPathComponent("report.pdf").path
          && base["ask"] as? Bool == false && base["fellBack"] as? Bool == false, "with no setting chosen Chromium keeps its own destination")
    check(base["explicit"] as? Bool == false, "with no Flare choice Chrome's own prompt preference is left alone")
    check(ok(owner!.request("setSetting", window, ["name": "downloadFolder", "value": chosen.path])), "Flare's download folder can be chosen")
    base = plan()
    check(base["intervene"] as? Bool == true && base["explicit"] as? Bool == true && base["path"] as? String == chosen.appendingPathComponent("report.pdf").path, "a chosen folder receives the download and Flare's choice decides the prompt")
    try? Data("old".utf8).write(to: chosen.appendingPathComponent("report.pdf"))
    check(plan()["path"] as? String == chosen.appendingPathComponent("report (1).pdf").path, "an existing file is never replaced")
    let missing = files.appendingPathComponent("Gone", isDirectory: true)
    _ = owner!.request("setSetting", window, ["name": "downloadFolder", "value": missing.path])
    base = plan()
    check(base["fellBack"] as? Bool == true && base["path"] as? String == defaultFolder.appendingPathComponent("report.pdf").path && base["intervene"] as? Bool == true,
          "a folder that no longer exists falls back to the default folder")
    let notFolder = files.appendingPathComponent("a file")
    try? Data().write(to: notFolder)
    _ = owner!.request("setSetting", window, ["name": "downloadFolder", "value": notFolder.path])
    check(plan()["fellBack"] as? Bool == true, "a file in place of the folder falls back too")
    check(DownloadDestination.folder(for: DownloadPlacement(folder: missing), fallback: defaultFolder) == defaultFolder
          && DownloadDestination.folder(for: DownloadPlacement(folder: chosen), fallback: defaultFolder) == chosen, "the WebKit app resolves its folder with the same rule")
    check(code(owner!.request("setSetting", window, ["name": "downloadFolder", "value": "relative/path"])) == "request", "a relative folder is refused")
    check(plan()["fellBack"] as? Bool == true, "a refused choice changes nothing")
    _ = owner!.request("setSetting", window, ["name": "downloadFolder", "value": chosen.path])
    check(plan("a/../../escape.txt")["path"] as? String == chosen.appendingPathComponent("escape.txt").path, "a suggested name cannot leave the folder")
    check(ok(owner!.request("setSetting", window, ["name": "askWhereToSave", "value": "true"])) && plan()["ask"] as? Bool == true && plan()["intervene"] as? Bool == true,
          "ask where to save each file is passed to the handler")
    check(code(owner!.request("setSetting", window, ["name": "askWhereToSave", "value": "maybe"])) == "request", "an unclear ask choice is refused")
    check(code(owner!.request("setSetting", window, ["name": "searchEngine", "value": "google"])) == "request", "Flare's own search engine is not changed from here")
    _ = owner!.request("setSetting", window, ["name": "askWhereToSave"])
    check(plan()["ask"] as? Bool == false, "clearing the choice turns asking off")
    owner = nil
    owner = Bridge(dir)
    _ = owner!.request("openWindow", window)
    check(plan()["path"] as? String == chosen.appendingPathComponent("report (1).pdf").path, "the folder survives owner restart")
    let infoFlare = owner!.request("profileSettings", window)["settingsInfo"] as? [String: Any]
    check((infoFlare?["flare"] as? [String: Any])?["downloadFolder"] as? String == chosen.path, "the settings readout reports Flare's folder")

    // A profile's own choices apply to its windows' downloads; private windows use Flare's.
    let work = UUID(uuidString: owner!.request("createProfile", window, ["name": "Work"])["id"] as! String)!
    let workFolder = freshDirectory(files, "Work")
    check(ok(owner!.request("setSetting", window, ["name": "downloadFolder", "value": workFolder.path, "profile": work.uuidString])), "a profile can choose a download folder")
    check(plan("w.txt", ["profile": work.uuidString])["path"] as? String == workFolder.appendingPathComponent("w.txt").path, "the profile's windows download into its folder")
    check(plan("w.txt")["path"] as? String == chosen.appendingPathComponent("w.txt").path, "Default windows keep Flare's folder")
    check(plan("w.txt", ["profile": work.uuidString, "isPrivate": true])["path"] as? String == chosen.appendingPathComponent("w.txt").path, "private windows ignore the profile's folder")
    _ = owner!.request("setSetting", window, ["name": "askWhereToSave", "value": "true", "profile": work.uuidString])
    check(plan("w.txt", ["profile": work.uuidString])["ask"] as? Bool == true && plan("w.txt")["ask"] as? Bool == false, "a profile chooses whether to ask for its own windows")
    _ = owner!.request("setSetting", window, ["name": "downloadFolder", "profile": work.uuidString])
    check(plan("w.txt", ["profile": work.uuidString])["path"] as? String == chosen.appendingPathComponent("w.txt").path, "clearing a profile's folder follows Flare again")
    _ = owner!.request("setSetting", window, ["name": "downloadFolder", "value": workFolder.path, "profile": work.uuidString])
    check(code(owner!.request("setSetting", window, ["name": "downloadFolder", "value": "x", "profile": work.uuidString])) == "request"
          && code(owner!.request("setSetting", window, ["name": "downloadFolder", "value": "/x", "profile": UUID().uuidString])) == "profile"
          && code(owner!.request("setSetting", window, ["name": "autoArchive", "value": "sometimes", "profile": work.uuidString])) == "request", "bad profile choices are refused")
    // Search engine, suggestions and document app follow the profile too.
    _ = owner!.request("assignProfile", window, ["id": space.uuidString, "profile": work.uuidString])
    check(ok(owner!.request("setSetting", window, ["name": "searchEngine", "value": "kagi", "profile": work.uuidString]))
          && ok(owner!.request("setSetting", window, ["name": "searchSuggestions", "value": "false", "profile": work.uuidString]))
          && ok(owner!.request("setSetting", window, ["name": "documentApp", "value": "word", "profile": work.uuidString])), "a profile can choose search, suggestions and document app")
    func resolved(_ extra: [String: Any]) -> String? {
        var fields: [String: Any] = ["name": "swift concurrency"]
        for (key, value) in extra { fields[key] = value }
        return owner!.request("resolveAddress", window, fields)["address"] as? String
    }
    let inWork = resolved(["profile": work.uuidString]), inDefault = resolved([:]), inPrivate = resolved(["profile": work.uuidString, "isPrivate": true])
    check(inWork?.contains("kagi.com") == true && inDefault?.contains("kagi.com") != true && inDefault == inPrivate, "typed searches use the profile's engine; Default and private windows use Flare's")
    check(owner!.request("palette", window, ["name": "swift concurrency"])["suggestionURL"] == nil, "a profile with suggestions off sends no typed text")
    check(owner!.request("newDocument", window)["address"] as? String == "https://word.new", "the profile's document app opens for its windows")
    check(((owner!.request("profileSettings", window, ["profile": work.uuidString])["settingsInfo"] as? [String: Any])?["effective"] as? [String: Any])?["searchEngine"] as? String == "kagi",
          "the settings readout reports what applies in the profile")
    _ = owner!.request("setSetting", window, ["name": "searchEngine", "profile": work.uuidString])
    check(resolved(["profile": work.uuidString]) == inDefault, "clearing the engine follows Flare again")
    _ = owner!.request("assignProfile", window, ["id": space.uuidString])
    _ = owner!.request("setSetting", window, ["name": "downloadFolder", "value": workFolder.path, "profile": work.uuidString])

    // The list the handler feeds.
    let source = "http://127.0.0.1:9/file.bin"
    let tempPath = chosen.appendingPathComponent("Unconfirmed 1.crdownload").path
    let finalPath = chosen.appendingPathComponent("file.bin").path
    send(event("default", 1, "progress", path: tempPath, target: finalPath, url: source, received: 25, total: 100))
    var list = rows()
    check(list.count == 1 && list[0]["state"] as? String == "inProgress" && list[0]["filename"] as? String == "file.bin" && list[0]["progress"] as? Double == 0.25
          && list[0]["canPause"] as? Bool == true && list[0]["canCancel"] as? Bool == true, "a running download is listed with its progress and planned name")
    check((plan("file.bin")["path"] as? String) == chosen.appendingPathComponent("file (1).bin").path, "a running download reserves its destination")
    try? Data("done".utf8).write(to: URL(fileURLWithPath: finalPath))
    send(event("default", 1, "complete", path: finalPath, url: source, received: 100))
    list = rows()
    check(list.count == 1 && list[0]["state"] as? String == "completed" && list[0]["path"] as? String == finalPath && list[0]["exists"] as? Bool == true, "a finished download is completed at its final path")
    let first = list[0]["id"] as! String
    check(act("open", first)["downloadFile"] as? String == finalPath && act("reveal", first)["downloadFile"] as? String == finalPath, "Open and Reveal name the file without opening anything in tests")
    check(code(act("pause", first)) == "download" && code(act("open", UUID().uuidString)) == "download", "a finished download cannot be paused and a missing one cannot be opened")
    // Failed and cancelled.
    send(event("default", 2, "progress", path: chosen.appendingPathComponent("b.bin").path, url: source + "2", received: 5, total: 100))
    send(event("default", 2, "interrupted", path: chosen.appendingPathComponent("b.bin").path, url: source + "2", reason: 22))
    send(event("default", 3, "progress", path: chosen.appendingPathComponent("c.bin").path, url: source + "3", received: 5, total: 100))
    send(event("default", 3, "canceled", path: chosen.appendingPathComponent("c.bin").path, url: source + "3"))
    send(event("default", 4, "progress", path: chosen.appendingPathComponent("d.bin").path, url: source + "4", received: 5, total: 100))
    send(event("default", 4, "interrupted", path: chosen.appendingPathComponent("d.bin").path, url: source + "4", reason: 40))
    var byName: [String: [String: Any]] { Dictionary(rows().map { ($0["filename"] as! String, $0) }, uniquingKeysWith: { newest, _ in newest }) }
    check(byName["b.bin"]?["state"] as? String == "failed" && (byName["b.bin"]?["detail"] as? String)?.contains("network") == true, "an interrupted download fails with a reason")
    check(byName["c.bin"]?["state"] as? String == "cancelled" && byName["d.bin"]?["state"] as? String == "cancelled", "a cancelled download, or one the user stopped, is cancelled rather than failed")
    check(rows().count == 4 && rows().first?["filename"] as? String == "d.bin", "the list is newest first")
    check(act("remove", byName["c.bin"]?["id"] as? String)["ok"] as? Bool == true && rows().count == 3 && FileManager.default.fileExists(atPath: finalPath), "Remove Entry drops the entry and never the file")
    send(event("default", 5, "progress", path: chosen.appendingPathComponent("e.bin").path, url: source + "5", received: 5, total: 100))
    check(code(act("remove", byName["e.bin"]?["id"] as? String)) == "download", "a running download cannot be removed")
    let cleared = act("clear", nil)
    check(ok(cleared) && rows().count == 1 && rows()[0]["filename"] as? String == "e.bin", "Clear Finished Entries keeps running downloads")
    check(FileManager.default.fileExists(atPath: finalPath), "clearing the list leaves downloaded files alone")
    send(event("default", 5, "complete", path: chosen.appendingPathComponent("e.bin").path, url: source + "5"))
    // The list survives restart; an unfinished one becomes failed.
    send(event("default", 6, "progress", path: chosen.appendingPathComponent("f.bin").path, url: source + "6", received: 5, total: 100))
    owner = nil
    owner = Bridge(dir)
    _ = owner!.request("openWindow", window)
    check(byName["e.bin"]?["state"] as? String == "completed" && byName["f.bin"]?["state"] as? String == "failed"
          && (byName["f.bin"]?["detail"] as? String) == DownloadLog.interruptedDetail, "the list survives restart and an unfinished download is shown as failed")
    check((try? Data(contentsOf: dir.appendingPathComponent("downloads.json")))?.isEmpty == false, "the list is saved as Flare's downloads document")

    // Private windows record in memory only.
    send(event("private", 1, "progress", path: chosen.appendingPathComponent("p.bin").path, url: source + "p", received: 5, total: 100))
    send(event("private", 1, "complete", path: chosen.appendingPathComponent("p.bin").path, url: source + "p"))
    check(rows(true).count == 1 && rows(true)[0]["filename"] as? String == "p.bin" && !rows().contains { $0["filename"] as? String == "p.bin" }, "a private window sees its own list apart from the saved one")
    let saved = (try? String(contentsOf: dir.appendingPathComponent("downloads.json"), encoding: .utf8)) ?? ""
    check(!saved.contains("p.bin") && !saved.contains(source + "p"), "nothing from a private window is written to disk")
    check(plan("p.txt", ["profile": work.uuidString, "isPrivate": true])["path"] as? String == chosen.appendingPathComponent("p.txt").path, "a private download follows Flare's settings, not a profile's")
    _ = owner!.request("privateDownloadsEnded", window)
    check(rows(true).isEmpty, "the private list ends with the private session")

    // Retention: the oldest stopped entries go, running ones stay.
    let ledger = ChromiumDownloadLedger(store: nil)
    for n in 0..<(DownloadLog.maxRecords + 5) {
        ledger.apply(ChromiumDownloadEvent(scope: "x", item: UInt32(n), state: .complete, path: "/tmp/flare-download-\(n)"))
    }
    check(ledger.records.count == DownloadLog.maxRecords && ledger.records.last?.filename == "flare-download-\(DownloadLog.maxRecords + 4)", "the list keeps 1,000 recent entries")

    // Pause, resume, retry. Chromium steps come back for the native shell.
    let item = "default"
    let pausePath = chosen.appendingPathComponent("slow.bin").path
    send(event(item, 10, "progress", path: pausePath, url: source + "slow", received: 10))
    let slow = byName["slow.bin"]?["id"] as? String
    let pause = act("pause", slow)
    check((pause["downloadNatives"] as? [[String: Any]])?.first.map { $0["action"] as? String == "pause" && $0["item"] as? Int == 10 && $0["scope"] as? String == item } == true, "Pause asks Chromium to pause that item")
    send(event(item, 10, "paused", path: pausePath, url: source + "slow", received: 10))
    check(byName["slow.bin"]?["state"] as? String == "paused" && byName["slow.bin"]?["canResume"] as? Bool == true && byName["slow.bin"]?["canPause"] as? Bool == false, "a paused download offers Resume")
    check(((act("resume", slow)["downloadNatives"] as? [[String: Any]])?.first?["action"] as? String) == "resume", "Resume asks Chromium to continue that item")
    send(event(item, 10, "progress", path: pausePath, url: source + "slow", received: 40))
    check(byName["slow.bin"]?["state"] as? String == "inProgress" && byName["slow.bin"]?["progress"] as? Double == 0.4 && rows().filter { $0["filename"] as? String == "slow.bin" }.count == 1, "a resumed download continues in the same entry")
    send(event(item, 10, "interrupted", path: pausePath, url: source + "slow", reason: 22, resumable: true))
    check(byName["slow.bin"]?["state"] as? String == "failed" && byName["slow.bin"]?["canResume"] as? Bool == true, "an interrupted download that Chromium can continue offers Resume")
    send(event(item, 10, "progress", path: pausePath, url: source + "slow", received: 70))
    send(event(item, 10, "complete", path: pausePath, url: source + "slow", received: 100))
    check(byName["slow.bin"]?["state"] as? String == "completed" && byName["slow.bin"]?["canResume"] as? Bool == false, "a finished download offers nothing to resume")
    // A download Chromium cannot continue is retried from its address into the same entry.
    send(event(item, 11, "progress", path: chosen.appendingPathComponent("again.bin").path, url: source + "again", received: 10))
    send(event(item, 11, "interrupted", path: chosen.appendingPathComponent("again.bin").path, url: source + "again", reason: 31))
    let again = byName["again.bin"]?["id"] as? String
    check(byName["again.bin"]?["canResume"] as? Bool == false && byName["again.bin"]?["canRetry"] as? Bool == true, "an interrupted download Chromium cannot continue offers Retry")
    let before = rows().count
    let retry = act("retry", again)
    check((retry["downloadNatives"] as? [[String: Any]])?.first.map { $0["action"] as? String == "retry" && $0["url"] as? String == source + "again" } == true && byName["again.bin"]?["state"] as? String == "inProgress", "Retry restarts the download from its address")
    check(plan("again.bin", ["url": source + "again"])["path"] as? String == chosen.appendingPathComponent("again.bin").path, "the restarted download keeps its entry's file name")
    send(event(item, 12, "progress", path: chosen.appendingPathComponent("Unconfirmed 2.crdownload").path, url: source + "again", received: 10))
    send(event(item, 12, "complete", path: chosen.appendingPathComponent("again.bin").path, url: source + "again"))
    check(rows().count == before && byName["again.bin"]?["state"] as? String == "completed", "the retried download completes in the same entry")
    send(event(item, 13, "progress", path: chosen.appendingPathComponent("never.bin").path, url: source + "never", received: 1))
    send(event(item, 13, "interrupted", path: chosen.appendingPathComponent("never.bin").path, url: source + "never", reason: 31))
    let never = byName["never.bin"]?["id"] as? String
    _ = act("retry", never)
    _ = act("retryUnavailable", never)
    check(byName["never.bin"]?["state"] as? String == "failed" && byName["never.bin"]?["detail"] as? String != nil, "a retry that cannot start leaves the entry failed")
    // A Retry cancelled before Chromium reports its new item stays cancelled: that item is cancelled as soon as it appears.
    send(event(item, 21, "progress", path: chosen.appendingPathComponent("late.bin").path, url: source + "late", received: 1))
    send(event(item, 21, "interrupted", path: chosen.appendingPathComponent("late.bin").path, url: source + "late", reason: 31))
    let late = byName["late.bin"]?["id"] as? String
    _ = act("retry", late)
    check(act("cancel", late)["downloadNatives"] == nil && byName["late.bin"]?["state"] as? String == "cancelled", "cancelling a Retry before it starts")
    let lateCount = rows().count
    let lateItem = event(item, 22, "progress", path: chosen.appendingPathComponent("Unconfirmed 9.crdownload").path, url: source + "late", received: 1)
    check(owner!.request("downloadEvent", window, ["download": lateItem])["downloadCancel"] as? Bool == true, "the retried item is cancelled when it appears")
    send(event(item, 22, "progress", path: chosen.appendingPathComponent("Unconfirmed 9.crdownload").path, url: source + "late", received: 2))
    send(event(item, 22, "canceled", path: chosen.appendingPathComponent("Unconfirmed 9.crdownload").path, url: source + "late"))
    check(byName["late.bin"]?["state"] as? String == "cancelled" && rows().count == lateCount, "and the entry stays cancelled, with no new row")
    send(event(item, 23, "progress", path: chosen.appendingPathComponent("other.bin").path, url: source + "late", received: 1))
    check(byName["other.bin"]?["state"] as? String == "inProgress", "a later download of that address is not cancelled")
    // Removing a paused download ends it in Chromium and ignores its later reports.
    send(event(item, 14, "progress", path: chosen.appendingPathComponent("gone.bin").path, url: source + "gone", received: 1))
    send(event(item, 14, "paused", path: chosen.appendingPathComponent("gone.bin").path, url: source + "gone", received: 1))
    let removal = act("remove", byName["gone.bin"]?["id"] as? String)
    check((removal["downloadNatives"] as? [[String: Any]])?.first?["action"] as? String == "cancel" && byName["gone.bin"] == nil, "removing a paused download cancels it in Chromium")
    send(event(item, 14, "canceled", path: chosen.appendingPathComponent("gone.bin").path, url: source + "gone"))
    check(byName["gone.bin"] == nil, "its late report does not bring the entry back")
    send(event(item, 15, "progress", path: chosen.appendingPathComponent("kept.bin").path, url: source + "kept", received: 1))
    send(event(item, 15, "paused", path: chosen.appendingPathComponent("kept.bin").path, url: source + "kept", received: 1))
    owner = nil
    owner = Bridge(dir)
    _ = owner!.request("openWindow", window)
    check(byName["kept.bin"]?["state"] as? String == "failed" && byName["kept.bin"]?["canResume"] as? Bool == false && byName["kept.bin"]?["canRetry"] as? Bool == true
          && (byName["kept.bin"]?["detail"] as? String) == ChromiumDownloadLedger.pausedAtQuitDetail, "a download paused at quit can only be retried after restart: Chromium keeps no resume data")
    send(event(item, 16, "progress", path: chosen.appendingPathComponent("cancel.bin").path, url: source + "cancel", received: 1))
    check(((act("cancel", byName["cancel.bin"]?["id"] as? String)["downloadNatives"] as? [[String: Any]])?.first?["action"] as? String) == "cancel", "Cancel asks Chromium to cancel that item")
    send(event(item, 16, "canceled", path: chosen.appendingPathComponent("cancel.bin").path, url: source + "cancel"))
    check(byName["cancel.bin"]?["state"] as? String == "cancelled" && byName["cancel.bin"]?["canRetry"] as? Bool == true, "a cancelled download offers Retry")
    owner = nil

    MainActor.assumeIsolated { runChromiumDownloadPanelTests(root: root) }
}

/// The Downloads window's model and the Profile Settings window's model, without opening a window.
@MainActor
private func runChromiumDownloadPanelTests(root: URL) {
    // The list the window shows is the ledger's, newest first, filtered by the same search the WebKit Library uses.
    let ledger = ChromiumDownloadLedger(store: nil)
    for (n, name) in ["alpha.zip", "beta.pdf", "gamma.txt"].enumerated() {
        ledger.apply(ChromiumDownloadEvent(scope: "default", item: UInt32(n), state: .complete, path: "/tmp/flare-panel/\(name)", url: "http://127.0.0.1/\(name)"))
    }
    let model = ChromiumDownloadsModel(ledger: ledger)
    check(model.visible.map(\.filename) == ["gamma.txt", "beta.pdf", "alpha.zip"], "the Downloads window lists the ledger newest first")
    model.query = "beta"
    check(model.visible.map(\.filename) == ["beta.pdf"], "the Downloads window filters by name, path or address")
    model.query = ""
    ledger.apply(ChromiumDownloadEvent(scope: "default", item: 9, state: .complete, path: "/tmp/flare-panel/delta.bin"))
    check(model.records.count == 3, "the window keeps what it showed until it is told to reload")
    model.reload()
    check(model.records.count == 4 && model.records.last?.filename == "delta.bin", "reloading shows the new download")
    let media = MediaModel(store: nil)
    let shelf = RecentFilesShelf(media: media, downloads: model, settings: SettingsModel(store: nil)) {}
    _ = shelf.body
    check(true, "the recent-files shelf takes the Chromium downloads list (rendering is not exercised without a window)")

    // Profile Settings: a form edit becomes one setSetting per changed choice; resetting clears them all.
    let profile = UUID()
    var chosen = ProfileSettings(searchEngine: .kagi, downloadFolder: "/Volumes/Work", askWhereToSave: true)
    var sent: [String] = []
    let settingsModel = ChromiumProfileSettingsModel(load: {
        ChromiumProfileSettingsData(profiles: [BrowserProfile(id: profile, name: "Work", icon: nil, settings: chosen.isEmpty ? nil : chosen)], flare: AppSettings())
    }, set: { id, key, value in
        sent.append("\(key)=\(value ?? "nil")")
        if id != profile { return "no such profile" }
        if let reason = chosen.choose(key, value: value) { return reason.description }
        return nil
    })
    check(settingsModel.selected == profile && settingsModel.current?.settings == chosen, "Profile Settings starts on the first profile with its own choices")
    settingsModel.apply { $0.searchSuggestions = false; $0.documentApp = .notion }
    check(sent == ["searchSuggestions=false", "documentApp=notion"] && chosen.searchSuggestions == false && chosen.documentApp == .notion, "an edit sends only the choices that changed")
    sent = []
    settingsModel.apply { $0.downloadFolder = nil }
    check(sent == ["downloadFolder=nil"] && chosen.downloadFolder == nil, "choosing Same as Flare clears that choice")
    sent = []
    settingsModel.apply { $0 = ProfileSettings() }
    check(Set(sent) == ["searchEngine=nil", "searchSuggestions=nil", "askWhereToSave=nil", "documentApp=nil"] && chosen.isEmpty, "Use Flare's Settings clears every choice the preview applies")
    sent = []
    settingsModel.apply { $0.downloadFolder = "relative" }
    check(settingsModel.problem != nil && chosen.downloadFolder == nil, "a refused choice is shown and changes nothing")
    var autoArchive = ProfileSettings(autoArchive: .days30)
    check(autoArchive.changes(to: ProfileSettings()).map { "\($0.key.rawValue)=\($0.value ?? "nil")" } == ["autoArchive=nil"]
          && ProfileSettings().changes(to: autoArchive).first?.value == "days30", "Auto-Archive is sent and cleared like the other choices")
    autoArchive.choose("searchEngine", value: "kagi")
    check(autoArchive.chosenValue(.searchEngine) == "kagi" && autoArchive.choose("nonsense", value: "x") != nil, "choose and the changes it is diffed from agree on the keys")
}

