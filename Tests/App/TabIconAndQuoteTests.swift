import AppKit
import JavaScriptCore

// Windowless: pure logic behind the per-tab icon menu, Copy as Quote with the page's selection and the Site Style
// picker's isolated-world bridge. Nothing here opens Chromium.

@MainActor
func runTabIconAndQuoteTests() {
    // Every icon the menu offers is one the session store would keep as given, and none is offered twice.
    check(!TabIconChoice.common.isEmpty && TabIconChoice.valid == TabIconChoice.common, "every icon in the tab icon menu passes the store's own check")
    check(Set(TabIconChoice.common).count == TabIconChoice.common.count, "no icon is offered twice")

    // Copy as Quote carries the selected words and a link that highlights them; without a selection it is the plain quote.
    typealias Actions = ChromiumClipboardActions
    let page = "https://example.com/article"
    if case .success(let quote) = Actions.link(address: page, title: "Article", format: .quote, selection: "hello brave world") {
        check(quote.hasPrefix("> hello brave world\n> — Article ") && quote.contains("#:~:text=hello%20brave%20world"), "a quote with a selection carries the words and a text-fragment link")
    } else { check(false, "a quote with a selection is produced") }
    check(Actions.link(address: page, title: "Article", format: .quote, selection: "") == Actions.link(address: page, title: "Article", format: .quote),
          "an empty selection gives the plain quote")
    check(Actions.link(address: page, title: "Article", format: .address, selection: "ignored") == Actions.link(address: page, title: "Article", format: .address),
          "only the quote format reads the selection")

    // Rows 44 and 45: the picker reports through the isolated world's binding, never through a page-world function.
    let script = BoostPicker.source(bridge: .devToolsBinding(function: BoostPicker.binding, token: "T-gap"))
    check(script.contains("window.\(BoostPicker.binding)") && script.contains("sendQuery(JSON.stringify(message))") && script.contains("T-gap"),
          "the isolated-world picker calls its binding with a JSON string and its token")
    check(!script.contains("flareQuery") && !script.contains("webkit") && !script.contains("eval(") && !script.contains("innerHTML"),
          "it uses neither the router, the WebKit handler, eval nor markup")
    check(BoostPicker.binding == "flarePickBinding", "the binding name native code registers is the one the script reads")

    // An expanded split keeps what it replaced, so Restore works after a restart.
    let (a, b, c) = (UUID(), UUID(), UUID())
    let split = SplitNode.branch(SplitBranch(id: UUID(), axis: .horizontal, children: [.leaf(a), .leaf(b), .leaf(c)], weights: [1, 1, 1]))
    if let expanded = SplitExpansion.expanding(split, toward: b) {
        check(SplitExpansion.current(restore: split, expanded: expanded) == SplitExpansion(restore: split, expanded: expanded), "a saved expansion is recognised from its two layouts")
        check(SplitExpansion.current(restore: split, expanded: split) == nil, "an unexpanded layout is no expansion")
        let dragged = expanded.settingWeights([0.4, 1, 0.3], branch: { if case .branch(let branch) = split { return branch.id }; return UUID() }())
        check(dragged.map { SplitExpansion.current(restore: split, expanded: $0) == nil } == true, "a divider dragged after expanding ends the expansion")
        let workspace = UUID()
        var group = SplitGroup(id: UUID(), workspaceID: workspace, root: expanded, restoreRoot: split)
        check(group.expansion?.restore == split, "a group reports its saved expansion")
        let encoded = try? JSONEncoder().encode(SplitDocument(groups: [group]))
        let decoded = encoded.flatMap { try? JSONDecoder().decode(SplitDocument.self, from: $0) }
        check(decoded?.groups.first?.restoreRoot == split, "the restore layout survives saving and loading")
        check(decoded?.sanitized().groups.first?.restoreRoot == split, "sanitizing keeps the restore layout of an unchanged group")
        group.restoreRoot = SplitNode.leaf(a)
        check(group.expansion == nil, "a restore layout of other panes is ignored")
    } else { check(false, "a three-pane split expands") }

    // The notification bridge's messages, the shim and the presenter's rules.
    check(ChromiumNotificationEnvelope.parse("{\"id\":3,\"message\":{\"type\":\"request\"}}") == ChromiumNotificationEnvelope(id: 3, message: .requestPermission),
          "a permission request parses with its request number")
    let show = ChromiumNotificationEnvelope.parse("{\"id\":4,\"message\":{\"type\":\"show\",\"id\":\"n1\",\"title\":\"Hi\",\"body\":\"There\",\"tag\":\"t\"}}")
    check(show?.kind == 2 && show?.message == .show(id: "n1", title: "Hi", body: "There", tag: "t"), "a show message keeps its fields")
    check(ChromiumNotificationEnvelope.parse("{\"id\":0,\"message\":{\"type\":\"request\"}}") == nil && ChromiumNotificationEnvelope.parse("nonsense") == nil
          && ChromiumNotificationEnvelope.parse("{\"id\":1,\"message\":{\"type\":\"other\"}}") == nil, "malformed requests are dropped")
    check(ChromiumNotificationEnvelope.parse(String(repeating: " ", count: ChromiumNotificationEnvelope.maxPayload + 1)) == nil, "an oversized payload is dropped")
    let shim = ChromiumNotificationShim.source
    check(shim.contains(ChromiumNotificationShim.binding) && !shim.contains("webkit.messageHandlers") && shim.contains("window !== window.top"), "the Chromium shim reads its binding, not WebKit's handler, and only runs in the main frame")
    check(WebNotificationScript.source(table: [:]).contains("window.webkit.messageHandlers.flareNotifications"), "the WebKit script still uses its message handler")
    check(ChromiumNotificationShim.update(origin: "https://a.example", decision: "allow").contains("\"https:\\/\\/a.example\":\"granted\"")
          && ChromiumNotificationShim.update(origin: "https://a.example", decision: "deny").contains("denied")
          && !ChromiumNotificationShim.update(origin: "https://a.example", decision: "ask").contains("a.example"), "the page learns its own origin's saved answer; Ask is the default")
    MainActor.assumeIsolated {
        let presenter = ChromiumNotificationPresenter()
        presenter.recording = true
        let start = Date(timeIntervalSince1970: 1000)
        var outcomes: [ChromiumNotificationPresenter.Outcome] = []
        for index in 0..<6 { outcomes.append(presenter.show(origin: "https://a.example", browser: 1, id: "n\(index)", title: "T", body: "", tag: "", now: start)) }
        check(outcomes.prefix(5).allSatisfy { $0 == .shown } && outcomes[5] == .limited, "a site gets five notifications per ten seconds")
        check(presenter.show(origin: "https://b.example", browser: 2, id: "x", title: "T", body: "", tag: "", now: start) == .shown, "the limit is per site")
        check(presenter.show(origin: "https://a.example", browser: 1, id: "late", title: "T", body: "", tag: "", now: start.addingTimeInterval(11)) == .shown, "the limit lifts after ten seconds")
        check(presenter.recorded.count == 7 && presenter.recorded.first?.origin == "https://a.example", "test mode records instead of posting")
        presenter.withdraw(origin: "https://a.example", browser: 1, id: "n0", tag: "")
        check(presenter.recorded.count == 6, "closing a recorded notification removes it")
        check(ChromiumNotificationPresenter.identifier(origin: "https://a.example", browser: 1, id: "n1", tag: "t") == ChromiumNotificationPresenter.identifier(origin: "https://a.example", browser: 2, id: "n9", tag: "t"),
              "a tag makes a site's update replace its earlier notification")
    }

    // The full export names its folder from the save panel.
    let exportRoot = FileManager.default.temporaryDirectory.appendingPathComponent("flare-gap2-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: exportRoot, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: exportRoot) }
    let model = BrowserModel.fresh()
    if let first = try? DataExport.export(workspaces: model.workspaces, dataDirectory: nil, to: exportRoot, folderName: "My Flare Backup"),
       let second = try? DataExport.export(workspaces: model.workspaces, dataDirectory: nil, to: exportRoot, folderName: "My Flare Backup") {
        check(first.folder.lastPathComponent == "My Flare Backup" && second.folder.lastPathComponent == "My Flare Backup 2", "the chosen name is used and never replaces an earlier export")
        check(FileManager.default.fileExists(atPath: first.folder.appendingPathComponent("Bookmarks.html").path) && (try? PortableData.verify(first.folder)) != nil, "the export holds bookmarks and a manifest that verifies")
    } else { check(false, "an export with a chosen folder name succeeds") }

    // The site-search editor's edit rules (shared SiteSearch validation, one list, unique keywords).
    func refusal(_ result: Result<[SiteSearch], FailureReason>) -> FailureReason? { if case .failure(let reason) = result { return reason }; return nil }
    let seeded = SiteSearch.defaults
    let added = ChromiumSiteSearchEdit.apply(name: "Docs", keyword: "DOC", template: "https://docs.example.com/?q=%s", editing: nil, to: seeded)
    check((try? added.get())?.last?.keyword == "doc" && (try? added.get())?.count == seeded.count + 1, "a valid search is added with a lowercase keyword")
    check(refusal(ChromiumSiteSearchEdit.apply(name: "X", keyword: "x", template: "https://example.com/?q=", editing: nil, to: seeded)) != nil, "an address without %s is refused")
    check(refusal(ChromiumSiteSearchEdit.apply(name: "X", keyword: "x", template: "ftp://example.com/?q=%s", editing: nil, to: seeded)) != nil, "a non-http address is refused")
    check(refusal(ChromiumSiteSearchEdit.apply(name: "X", keyword: "yt", template: "https://example.com/?q=%s", editing: nil, to: seeded)) != nil, "a keyword already in use is refused")
    let target = seeded[0]
    let edited = ChromiumSiteSearchEdit.apply(name: "Video", keyword: target.keyword, template: "https://video.example.com/?q=%s", editing: target.id, to: seeded)
    check((try? edited.get())?.count == seeded.count && (try? edited.get())?.first?.name == "Video" && (try? edited.get())?.first?.id == target.id, "editing replaces the entry in place and may keep its own keyword")
    check(ChromiumSiteSearchEdit.remove(target.id, from: seeded).count == seeded.count - 1, "removing drops only that entry")
    let full = (0..<SiteSearch.maxCount).map { SiteSearch(name: "S\($0)", keyword: "k\($0)", template: "https://e.example/?q=%s") }
    check(refusal(ChromiumSiteSearchEdit.apply(name: "More", keyword: "more", template: "https://e.example/?q=%s", editing: nil, to: full)) != nil, "a full list refuses another entry")
    // A saved list reaches the command bar's matcher without a relaunch: the same list is what the palette reads.
    if let list = try? added.get() { check(SiteSearch.match("doc swift", in: list)?.query == "swift", "an added keyword matches in the command bar") }

    // Tab order rules.
    check(ChromiumKeyLoop.step(from: 0, count: 3, backwards: false) == 1 && ChromiumKeyLoop.step(from: 2, count: 3, backwards: false) == 0, "Tab wraps from the last stop to the first")
    check(ChromiumKeyLoop.step(from: 0, count: 3, backwards: true) == 2, "Shift-Tab wraps from the first stop to the last")
    check(ChromiumKeyLoop.step(from: nil, count: 3, backwards: false) == 0 && ChromiumKeyLoop.step(from: nil, count: 3, backwards: true) == 2, "an unknown position enters at an end")
    check(ChromiumKeyLoop.step(from: 0, count: 0, backwards: false) == nil, "an empty loop has no stop")
    check(ChromiumKeyLoop.paletteTab(query: "yt", first: ("siteSearch", "site:ABC"), selection: 0, count: 2, backwards: false) == .completeKeyword("yt "), "Tab after a bare keyword starts the search")
    check(ChromiumKeyLoop.paletteTab(query: "yt cats", first: ("siteSearch", "site:ABC:cats"), selection: 0, count: 2, backwards: false) == .select(1), "Tab with a query walks the results")
    check(ChromiumKeyLoop.paletteTab(query: "yt ", first: ("siteSearch", "site:ABC"), selection: 1, count: 2, backwards: false) == .select(0), "Tab after the space does not complete again")
    check(ChromiumKeyLoop.paletteTab(query: "yt", first: ("siteSearch", "site:ABC"), selection: 0, count: 2, backwards: true) == .select(1), "Shift-Tab walks back and never completes")
    check(ChromiumKeyLoop.paletteTab(query: "x", first: nil, selection: 0, count: 0, backwards: false) == .none, "Tab with no results keeps focus without acting")

    // Delete Profile: the refusal names the open windows, and each data outcome has its own sentence.
    check(ChromiumProfileRemoval.blocker(name: "Work", openWindows: 0) == nil, "a profile with no open window may be deleted")
    check(ChromiumProfileRemoval.blocker(name: "Work", openWindows: 1)?.contains("1 window") == true, "one open window is named in the refusal")
    check(ChromiumProfileRemoval.blocker(name: "Work", openWindows: 3)?.contains("3 windows") == true, "several open windows are counted in the refusal")
    check(ChromiumProfileRemoval.report(name: "Work", data: .removed).contains("were removed"), "removed data is reported as removed")
    check(ChromiumProfileRemoval.report(name: "Work", data: .deferred).contains("next time Flare starts"), "data held by a live context is reported as deferred")
    check(ChromiumProfileRemoval.report(name: "Work", data: .failed("busy")).contains("busy"), "a failed data removal carries its reason")
    check(ChromiumProfileRemoval.report(name: "Work", data: .noFolder) != ChromiumProfileRemoval.report(name: "Work", data: .removed), "no folder is not reported as removed data")

    runEngineAdoptionTests()
}

// Engine adoption (cef-patches 0017, 0018): the pure rules. No engine runs; the native calls are not exercised here.
@MainActor
private func runEngineAdoptionTests() {
    typealias Ledger = ChromiumDownloadLedger
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("flare-engine-adopt-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    func event(_ item: UInt32, _ state: ChromiumDownloadEvent.State, _ path: String, url: String? = nil, received: Int64 = 0, resumable: Bool = false) -> ChromiumDownloadEvent {
        ChromiumDownloadEvent(scope: "default", item: item, state: state, path: path, url: url, received: received, total: 100, resumable: resumable)
    }
    let folders = [URL(fileURLWithPath: "/tmp", isDirectory: true)]
    func engine(_ guid: String, _ id: UInt32, _ path: String, url: String? = nil, state: String = "interrupted", paused: Bool = false, canResume: Bool = true,
                info: ChromiumResumeInfo?? = nil) -> ChromiumResumableDownload {
        let engineInfo = info ?? ChromiumResumeInfo(targetPath: path, path: path + ".crdownload", receivedBytes: 40, totalBytes: 100, fileBytes: 40, canResume: canResume, reasonIfNot: canResume ? nil : "no_validators")
        return ChromiumResumableDownload(guid: guid, id: id, url: url, path: path, targetPath: nil, state: state, paused: paused, canResume: canResume, received: 40, total: 100, startTime: 1_700_000_000, info: engineInfo)
    }

    // A session leaves a paused and a running download; the relaunch lists both as Retry only.
    let before = Ledger(store: DocumentStore(directory: directory))
    let paused = before.apply(event(1, .paused, "/tmp/a.bin", url: "https://example.com/a.bin", received: 40))
    let running = before.apply(event(2, .progress, "/tmp/b.bin", url: "https://example.com/b.bin", received: 10))
    let done = before.apply(event(3, .complete, "/tmp/c.bin", url: "https://example.com/c.bin"))
    _ = before.apply(event(4, .progress, "/tmp/d.bin", url: "https://example.com/d.bin", received: 5))
    let after = Ledger(store: DocumentStore(directory: directory))
    check(paused != nil && running != nil && done != nil && after.records.count == 4, "four entries survive the relaunch")
    check(after.records.filter { $0.detail == Ledger.pausedAtQuitDetail }.count == 1 && after.records.filter { $0.detail == DownloadLog.interruptedDetail }.count == 2, "the relaunch lists the paused one as Retry and the running ones as interrupted")

    // Merge rules.
    check(after.mergeResumable([engine("g-none", 9, "/tmp/never.bin", canResume: false)], scope: "default", folders: folders) == 0 && after.records.count == 4, "a download the engine cannot continue is not merged and keeps Retry")
    check(after.mergeResumable([engine("g-run", 9, "/tmp/z.bin", state: "progress", paused: false)], scope: "default", folders: folders) == 0, "a download that is already running is not offered for Resume")
    check(after.mergeResumable([engine("g-rel", 9, "relative/path.bin")], scope: "default", folders: folders) == 0, "an item without an absolute path is not merged")
    let changed = after.mergeResumable([engine("g-a", 21, "/tmp/a.bin", url: "https://example.com/a.bin", state: "progress", paused: true),
                                        engine("g-b", 22, "/tmp/other-name.bin", url: "https://example.com/b.bin"),
                                        engine("g-new", 23, "/tmp/new.bin", url: "https://example.com/new.bin")], scope: "default", folders: folders)
    check(changed == 3 && after.records.count == 5, "two relaunch entries become Resume entries (by path, by address) and an unknown download is added once")
    let byName = Dictionary(uniqueKeysWithValues: after.rows().map { ($0.filename, $0) })
    check(byName["a.bin"]?.detail == Ledger.engineResumeDetail && byName["a.bin"]?.canResume == true && byName["a.bin"]?.canRetry == false, "a matched entry says Interrupted — Resume and offers Resume instead of Retry")
    check(byName["b.bin"]?.detail == Ledger.engineResumeDetail && byName["b.bin"]?.canResume == true, "an entry is matched by its source address when the path differs")
    check(byName["new.bin"]?.state == "failed" && byName["new.bin"]?.canResume == true && byName["new.bin"]?.detail == Ledger.engineResumeDetail, "an engine-only download is listed as Interrupted — Resume")
    check(byName["c.bin"]?.state == "completed" && byName["c.bin"]?.canResume == false, "a completed entry is left alone")
    check(after.mergeResumable([engine("g-a", 21, "/tmp/a.bin", url: "https://example.com/a.bin", state: "progress", paused: true)], scope: "default", folders: folders) == 0 && after.records.count == 5, "polling the engine again changes nothing")
    guard let aid = byName["a.bin"]?.id, let bid = byName["b.bin"]?.id else { check(false, "the merged entries have ids"); return }
    check(after.native("resume", aid) == ChromiumDownloadNative(action: "resume", scope: "default", item: 21, guid: "g-a") && after.isEngineHeld(aid), "Resume carries the engine's guid and item")
    check(!after.canPause(aid) && !after.canCancel(aid), "an engine-held entry offers neither Pause nor Cancel")

    // Resuming: status events move the entry through the usual ledger rules, keeping the guid.
    after.apply(event(21, .progress, "/tmp/a.bin", url: "https://example.com/a.bin", received: 60))
    check(after.record(aid)?.state == .inProgress && after.record(aid)?.detail == nil && after.progress[aid] == 0.6, "resume progress is shown as a normal download")
    check(after.native("resume", aid)?.guid == "g-a" && !after.canPause(aid) && !after.canCancel(aid), "a resumed engine download still has no live pause or cancel")
    after.apply(event(21, .interrupted, "/tmp/a.bin", received: 60, resumable: true))
    check(after.record(aid)?.state == .failed && after.canResume(aid), "a resumed download that stops again can be resumed again")
    after.apply(event(21, .progress, "/tmp/a.bin", received: 80))
    after.apply(event(21, .complete, "/tmp/a.bin", received: 100))
    check(after.record(aid)?.state == .completed && after.native("resume", aid) == nil && after.mergeResumable([engine("g-a", 21, "/tmp/a.bin")], scope: "default", folders: folders) == 0, "a completed resume ends the entry and is not merged again")

    // Removal never asks the engine to cancel (it has no export for it) and a later poll does not bring the entry back.
    check(after.remove([bid]).isEmpty && after.record(bid) == nil, "removing an engine-held entry sends no cancel step")
    check(after.mergeResumable([engine("g-b", 22, "/tmp/other-name.bin", url: "https://example.com/b.bin")], scope: "default", folders: folders) == 0 && after.record(bid) == nil, "a removed entry stays removed")
    // A retry path stays for what the engine does not return.
    let kept = after.records.first { $0.detail == DownloadLog.interruptedDetail }
    check(kept.map { after.canRetry($0.id) && !after.canResume($0.id) } == true, "an entry the engine does not return keeps Retry")
    // Resume is offered only for a continuation whose target lies inside the planned download folder.
    func offer(_ item: ChromiumResumableDownload, _ roots: [URL]? = nil) -> ChromiumResumeOffer { ChromiumResumeOffer.decide(item, folders: roots ?? folders) }
    check(offer(engine("o1", 1, "/tmp/ok/a.bin")) == .resume, "a continuable download inside the folder is offered Resume")
    check(offer(engine("o2", 2, "/tmp/a.bin", canResume: false)) == .retry(reason: "no_validators"), "the engine's reason_if_not is kept when it cannot continue")
    check(offer(engine("o3", 3, "/private/etc/a.bin")) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a target outside the folder stays Retry")
    check(offer(engine("o4", 4, "/tmp2/a.bin")) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a sibling folder sharing the name prefix is outside")
    check(offer(engine("o5", 5, "/tmp/../etc/a.bin")) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a .. escape is outside")
    check(offer(engine("o6", 6, "/tmp")) == .retry(reason: ChromiumResumeOffer.outsideFolder), "the folder itself is not a file inside it")
    check(offer(engine("o7", 7, "relative/a.bin")) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a relative target is refused")
    check(offer(engine("o8", 8, "/tmp/a.bin", info: .some(nil))) == .retry(reason: "no_resume_info"), "a missing engine answer stays Retry")
    check(ChromiumResumeOffer.decide(engine("o8b", 8, "/tmp/a.bin", info: .some(nil)), folders: folders, listingOnly: true) == .resume, "the test-folder listing mode decides from the listing and the folder rule")
    check(ChromiumResumeOffer.decide(engine("o8c", 8, "/private/etc/a.bin", info: .some(nil)), folders: folders, listingOnly: true) == .retry(reason: ChromiumResumeOffer.outsideFolder), "the listing mode keeps the folder rule")
    check(offer(engine("o9", 9, "/tmp/a.bin"), []) == .retry(reason: ChromiumResumeOffer.outsideFolder), "no known folder denies")
    let partialOutside = ChromiumResumeInfo(targetPath: "/tmp/a.bin", path: "/private/etc/a.crdownload", receivedBytes: 1, totalBytes: 2, fileBytes: 1, canResume: true, reasonIfNot: nil)
    check(offer(engine("o10", 10, "/tmp/a.bin", info: partialOutside)) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a partial file outside the folder stays Retry")
    check(offer(engine("o11", 11, "/tmp/a.bin", canResume: true), [URL(fileURLWithPath: "/tmp/other", isDirectory: true)]) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a target outside the test folder stays Retry")
    // The asynchronous engine answer as the native side forwards it (whole-number counts).
    func decoded(_ json: String) -> ChromiumResumeInfo? { try? JSONDecoder().decode(ChromiumResumeInfo.self, from: Data(json.utf8)) }
    let yes = decoded(#"{"target_path":"/tmp/ok/a.bin","path":"/tmp/ok/a.bin.crdownload","received_bytes":6094848,"total_bytes":16777216,"file_bytes":6094848,"can_resume":true,"reason_if_not":""}"#)
    check(yes?.canResume == true && yes?.fileBytes == 6094848, "the asynchronous resume answer decodes")
    check(offer(engine("o14", 14, "/tmp/ok/a.bin", info: yes)) == .resume, "an examined continuation inside the folder is offered Resume")
    let noValidators = decoded(#"{"target_path":"/tmp/ok/a.bin","path":"/tmp/ok/a.bin.crdownload","received_bytes":100,"total_bytes":200,"file_bytes":100,"can_resume":false,"reason_if_not":"no_validators"}"#)
    check(offer(engine("o15", 15, "/tmp/ok/a.bin", info: noValidators)) == .retry(reason: "no_validators"), "a download without validators stays Retry with the engine's reason")
    let unchecked = ChromiumResumeInfo(targetPath: "/tmp/ok/a.bin", path: "/tmp/ok/a.bin.crdownload", receivedBytes: 100, totalBytes: 200, fileBytes: ChromiumResumeInfo.fileBytesUnchecked, canResume: true, reasonIfNot: nil)
    check(offer(engine("o16", 16, "/tmp/ok/a.bin", info: unchecked)) == .retry(reason: "file_not_checked"), "an answer that did not examine the partial file is never a yes")
    check(offer(engine("o17", 17, "/tmp/ok/a.bin", canResume: false, info: yes)) == .retry(reason: "engine_not_resumable"), "the listing must also say the item is resumable")
    let link = directory.appendingPathComponent("escape")
    try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try? FileManager.default.createSymbolicLink(at: link, withDestinationURL: URL(fileURLWithPath: "/private/etc", isDirectory: true))
    check(offer(engine("o12", 12, link.appendingPathComponent("a.bin").path), [directory]) == .retry(reason: ChromiumResumeOffer.outsideFolder), "a symbolic link leading out of the folder is outside")
    check(offer(engine("o13", 13, directory.appendingPathComponent("a.bin").path), [directory]) == .resume, "a target inside a symlinked temp folder is inside it")
    let chosen = directory.appendingPathComponent("chosen", isDirectory: true)
    try? FileManager.default.createDirectory(at: chosen, withIntermediateDirectories: true)
    var custom = AppSettings(); custom.downloadFolder = chosen.path
    let test = URL(fileURLWithPath: "/tmp/test-dir", isDirectory: true)
    check(ChromiumDownloads.resumeFolders(settings: custom, fallback: test, testFolder: true) == [test], "under the test folder only that folder is allowed, whatever the settings choose")
    check(ChromiumDownloads.resumeFolders(settings: custom, fallback: nil, testFolder: false).first?.path == chosen.path, "otherwise the profile's chosen folder is the one")
    check(ChromiumDownloads.resumeFolders(settings: AppSettings(), fallback: test, testFolder: false) == [test], "with no chosen folder the profile's default folder is the one")
    // A refused item keeps its Retry entry, with the reason, and a note for the tooltip.
    let denied = Ledger(store: nil)
    denied.apply(event(40, .progress, "/tmp/deny.bin", url: "https://example.com/deny.bin", received: 5))
    check(denied.mergeResumable([engine("g-deny", 40, "/etc/deny.bin", url: "https://example.com/deny.bin")], scope: "default", folders: folders) == 0 && denied.rows().allSatisfy { !$0.canResume }, "a download outside the folder is not merged as Resume")
    // Items arrive as the engine writes them.
    let json = Data(#"[{"guid":"g","id":5,"url":"https://e.example/x","path":"/tmp/x.crdownload","targetPath":"/tmp/x","state":"interrupted","paused":false,"canResume":true,"received":10,"total":-1,"reason":"NETWORK_FAILED","startTime":1.7e9}]"#.utf8)
    let decoded = try? JSONDecoder().decode([ChromiumResumableDownload].self, from: json)
    check(decoded?.first?.location == "/tmp/x" && decoded?.first?.offersResume == true && decoded?.first?.total == -1, "the engine's JSON decodes and prefers the planned target path")

    // Site Style JavaScript registered twice (DevTools main frame, engine all frames) runs once per document.
    func document() -> JSContext {
        let context = JSContext()!
        context.exceptionHandler = { _, value in fatalError("the wrapper itself threw: \(value?.toString() ?? "?")") }
        context.evaluateScript("""
        var location = { origin: "https://example.com", protocol: "https:" }; var runs = 0; var console = { error: function () {} };
        var __marks = []; var performance = { mark: function (n) { __marks.push(n); }, getEntriesByName: function (n) { return __marks.filter(function (m) { return m === n; }); } };
        """)
        return context
    }
    func runs(_ context: JSContext) -> Int { Int(context.evaluateScript("runs").toInt32()) }
    let site = Boost(id: UUID(), name: "Once", origin: "https://example.com", css: "", enabled: true, js: "runs += 1;", runsScript: true)
    let frame = document()
    frame.evaluateScript(BoostDocumentStart.source(for: site))
    frame.evaluateScript(BoostDocumentStart.source(for: site))
    check(runs(frame) == 1, "the same Site Style registered through both routes runs once in a document")
    let other = document()
    other.evaluateScript(BoostDocumentStart.source(for: site))
    check(runs(other) == 1, "another document runs it again")
    var edited = site; edited.js = "runs += 10;"
    frame.evaluateScript(BoostDocumentStart.source(for: edited))
    check(runs(frame) == 11 && BoostDocumentStart.guardMark(for: edited) != BoostDocumentStart.guardMark(for: site), "an edited Site Style still runs once in a document that ran its old text")
    check(BoostDocumentStart.guardMark(for: site) == BoostDocumentStart.guardMark(for: site), "the guard mark is stable for one Site Style")
    // A run that failed (the DevTools route runs before the document element exists) leaves no mark, so the later route still runs it.
    let early = Boost(id: UUID(), name: "Early", origin: "https://example.com", css: "", enabled: true, js: "if (runs === 0) { runs += 100; throw new Error('no document element yet'); } runs += 1;", runsScript: true)
    let late = document()
    late.evaluateScript(BoostDocumentStart.source(for: early))
    late.evaluateScript(BoostDocumentStart.source(for: early))
    late.evaluateScript(BoostDocumentStart.source(for: early))
    check(runs(late) == 101, "a Site Style that failed early runs again once, then not at all")
    let bare = JSContext()!
    bare.exceptionHandler = { _, value in fatalError("the wrapper itself threw: \(value?.toString() ?? "?")") }
    bare.evaluateScript("var location = { origin: \"https://example.com\", protocol: \"https:\" }; var runs = 0; var console = { error: function () {} };")
    bare.evaluateScript(BoostDocumentStart.source(for: site))
    check(runs(bare) == 1, "a page without a performance timeline still runs the Site Style")

    // Model settings UI. Tidy Tabs sanity rules over the model's answer (the Chromium app asks for the 30% cut-off).
    let tabs = (1...10).map { TabRecord(id: UUID(), url: "https://s\($0).example/", title: "Tab \($0)") }
    func tidy(_ json: String) -> [TopicTidying.Group]? { TopicTidying.parse(json, tabs: tabs, maxBadFraction: TopicTidying.maxBadFraction) }
    let clean = tidy(#"{"groups":[{"label":"A","tabs":[1,2,3,4,5]},{"label":"B","tabs":[6,7,8,9,10]}]}"#)
    check(clean?.map(\.label) == ["A", "B"] && clean?.flatMap(\.ids) == tabs.map(\.id), "a grouping naming every tab once is accepted as it is")
    let partial = tidy(#"{"groups":[{"label":"A","tabs":[1,2,3]},{"label":"B","tabs":[4,5,6]}]}"#)
    check(partial?.map(\.label) == ["A", "B", "Other"] && partial?.last?.ids == tabs[6...].map(\.id), "tabs the model left out go to Other")
    let flatIDs = partial?.flatMap(\.ids) ?? []
    check(Set(flatIDs).count == flatIDs.count && flatIDs.count == tabs.count, "every tab appears exactly once")
    check(tidy(#"{"groups":[{"label":"A","tabs":[1,2,3,4,5,6]},{"label":"B","tabs":[6,7,8,9,10,10]}]}"#) != nil, "two repeated numbers out of ten tabs (20%) are tolerated")
    check(tidy(#"{"groups":[{"label":"A","tabs":[1,2,3,4]},{"label":"B","tabs":[4,5,6,7,1]}]}"#) != nil, "two repeats (20%) are tolerated")
    check(tidy(#"{"groups":[{"label":"A","tabs":[1,2,3,3,2]},{"label":"B","tabs":[4,4,5,5,6]}]}"#) == nil, "repeats over 30% of the tabs make the answer unusable")
    check(tidy(#"{"groups":[{"label":"A","tabs":[1,2,11,12]},{"label":"B","tabs":[3,4,0,-1,5]}]}"#) == nil, "unknown tab numbers over 30% make it unusable")
    check(tidy(#"{"groups":[{"label":"A","tabs":[1,2.5,"x",true,null]},{"label":"B","tabs":[5,6]}]}"#) == nil, "non-integer, text and boolean tab numbers count as invalid")
    check(TopicTidying.parse(#"{"groups":[{"label":"A","tabs":[1,2,3,3,2]},{"label":"B","tabs":[4,4,5,5,6]}]}"#, tabs: tabs) != nil, "without the cut-off the shared parser repairs as before (WebKit)")
    let empties = tidy(#"{"groups":[{"label":"A","tabs":[]},{"label":"  ","tabs":[1,2]},{"label":"B","tabs":[1,2,3]},{"label":"C","tabs":[4,5,6]}]}"#)
    check(empties?.allSatisfy { !$0.ids.isEmpty && !$0.label.isEmpty } == true && empties?.map(\.label) == ["B", "C", "Other"], "a group with no tabs or an empty name is dropped, its tabs falling to Other")
    let longName = String(repeating: "x", count: 90)
    let named = tidy(#"{"groups":[{"label":"\#(longName)","tabs":[1,2,3,4,5]},{"label":"B","tabs":[6,7,8,9,10]}]}"#)
    check(named?.allSatisfy { $0.label.count <= 40 } == true && named?.first?.label.count == 40, "group names are at most 40 characters")
    check(tidy(#"{"groups":[{"label":"A","tabs":[1,2,3,4,5,6,7,8,9,10]}]}"#)?.count == 1 && tidy(#"{"groups":[{"label":"A","tabs":[1]}]}"#) == nil, "one group is fine only when it holds every tab")
    check(tidy("not json") == nil && tidy(#"{"group1":[1,2]}"#) == nil, "an answer without groups is unusable")

    // Tidy Tabs by title: small models miscount a numbered list, so the answer names tabs by title and Flare maps them back.
    let titled = ["Chess Opening Theory: The Sicilian Defense", "Jupiter and Its Moons: A Telescope Guide", "New Tab", "How to Cook Authentic Spaghetti Carbonara", "Swift Concurrency: async await and actors", "Swift Concurrency: async await and actors"]
        .map { TabRecord(id: UUID(), url: $0 == "New Tab" ? nil : "http://127.0.0.1:1/x", title: $0) }
    func byTitle(_ json: String) -> [TopicTidying.Group]? { TopicTidying.parse(json, tabs: titled, maxBadFraction: TopicTidying.maxBadFraction) }
    check(TopicTidying.prompt(titled) == "Tabs:\n" + titled.map { "- " + $0.title }.joined(separator: "\n"), "the prompt lists the tab titles one per line, no numbers or addresses")
    let keyed = byTitle(#"{"Chess":["Chess Opening Theory: The Sicilian Defense"],"Space":["Jupiter and Its Moons: A Telescope Guide"],"Cooking":["How to Cook Authentic Spaghetti Carbonara"],"Code":["Swift Concurrency: async await and actors","Swift Concurrency: async await and actors"]}"#)
    check(keyed?.map(\.label) == ["Chess", "Space", "Cooking", "Code", "Other"] && keyed?.last?.ids == [titled[2].id], "a reply keyed by topic name maps titles to tabs, groups in tab order, the untouched tab to Other")
    check(keyed?.first(where: { $0.label == "Code" })?.ids == [titled[4].id, titled[5].id], "two tabs with the same title are matched one each, in order")
    let shaped = byTitle(#"{"group1":{"label":"Fun","tabs":["chess opening theory the sicilian defense"]},"group2":{"label":"Sky","tabs":["Jupiter and Its Moons"]},"group3":{"label":"Food","tabs":["- How to Cook Authentic Spaghetti Carbonara (127.0.0.1)"]}}"#)
    check(shaped?.map(\.label) == ["Fun", "Sky", "Food", "Other"] && shaped?[1].ids == [titled[1].id] && shaped?[2].ids == [titled[3].id], "numbered groups with label and tabs, case and punctuation, a leading dash, a trailing site and a title prefix all map back")
    check(byTitle(#"{"groups":[{"label":"A","tabs":["Chess Opening Theory: The Sicilian Defense",3]},{"label":"B","tabs":["4"]}]}"#)?.map(\.ids.count) == [2, 1, 3], "numbers and digit text still name tabs")
    check(byTitle(#"{"A":["Totally Different Page","Another Missing One"],"B":["Chess Opening Theory: The Sicilian Defense"]}"#) == nil, "titles that match no tab over 30% of the tabs make the answer unusable")
    check(TopicTidying.match("Swift", displays: titled.map(TopicTidying.display), used: []) == nil, "one word of a long title is not a match")

    // Refine pinned titles: entries are read one by one when the model breaks the surrounding JSON.
    let pinsLong = [SavedPage(id: UUID(), url: "https://docs.example.com/a", title: "Swift Concurrency: async await and actors in practice"), SavedPage(id: UUID(), url: "https://docs.example.com/b", title: "Chess Opening Theory: The Sicilian Defense Explained")]
    let broken = #"{"titles":[{"n":1,"name":"Swift Concurrency"}],[{"n":2,"name":"Chess Sicilian"}]}"#
    let refinedNames = TitleRefinement.parse(broken, pages: pinsLong)
    check(refinedNames?[pinsLong[0].id] == "Swift Concurrency" && refinedNames?[pinsLong[1].id] == "Chess Sicilian", "a reply with broken array nesting still yields each well-formed entry")
    check(TitleRefinement.parse(#"{"titles":[{"n":1,"name":"Swift Rust"}]}"#, pages: pinsLong) == nil && TitleRefinement.parse("nothing", pages: pinsLong) == nil, "an invented word or no entries is still refused")

    // Space hover preview rows: capped, favorites then pinned pages then tabs, no folders, no addresses.
    var crowded = Workspace(id: UUID(), name: "Crowded", icon: nil, color: .gray, pinTree: [], tabs: [])
    crowded.tabs = (1...15).map { TabRecord(id: UUID(), url: "https://site\($0).example/page", title: "Tab \($0)") }
    let spaceHover = ChromiumSpaceHover(crowded)
    check(spaceHover.rows.count == ChromiumSpaceHover.limit && spaceHover.more == 3 && spaceHover.name == "Crowded" && spaceHover.rows.first?.title == "Tab 1", "a Space's hover list shows the first twelve pages and counts the rest")
    check(spaceHover.rows.first?.origin == "https://site1.example" && !(String(data: (try? JSONEncoder().encode(spaceHover)) ?? Data(), encoding: .utf8) ?? "").contains("/page"), "hover rows carry the site origin for its icon, never a page address")

    // The element picker listens on the window in the capture phase, ahead of the page's document-level listeners.
    let pick = BoostPicker.source(bridge: .devToolsBinding(function: "f", token: "t"))
    check(pick.contains(#"listen(g, "click", onClick, true)"#) && !pick.contains("listen(document,"), "the picker's capture listeners sit on the window, not the document")

    // Model settings UI. The Assistant section's endpoint rule and check outcomes.
    func endpointRefusal(_ raw: String) -> String? { if case .failure(let reason) = ChromiumAssistantRules.endpoint(raw) { return reason.description }; return nil }
    check(endpointRefusal("http://127.0.0.1:11434") == nil && endpointRefusal("http://localhost:11434") == nil && endpointRefusal("http://[::1]:11434") == nil && endpointRefusal("") == nil,
          "loopback http endpoints (and the empty default) are accepted")
    check({ if case .success(let value) = ChromiumAssistantRules.endpoint("") { return value == AssistantDefaults.endpoint }; return false }(), "an empty endpoint is stored as the default")
    check(endpointRefusal("https://api.groq.com/openai/v1") == nil, "an https provider endpoint (bring your own API) is accepted")
    check(endpointRefusal("http://192.168.1.5:11434")?.contains("127.0.0.1") == true && endpointRefusal("http://example.com")?.contains("allowed") == true, "a non-loopback host is refused with the reason")
    check(endpointRefusal("http://user:pw@127.0.0.1")?.contains("credentials") == true && endpointRefusal("http://127.0.0.1:99999") != nil && endpointRefusal("http://127.0.0.1/x?y=1") != nil, "credentials, a bad port and a query are refused")
    let installedModels = ["qwen2.5:3b", "qwen3:14b"]
    check(ChromiumAssistantRules.status(model: "qwen2.5:3b", result: .success(installedModels)) == .connected(model: "qwen2.5:3b"), "an installed model reads as Connected")
    check(ChromiumAssistantRules.status(model: "llama3.2", result: .success(installedModels)) == .notInstalled(model: "llama3.2", installed: installedModels), "a missing model reads as Model not installed")
    check(ChromiumAssistantRules.status(model: "qwen3", result: .success(["qwen3:latest"])) == .connected(model: "qwen3"), "a bare name finds its :latest tag")
    check(ChromiumAssistantRules.status(model: "x", result: .success([])) == .noModels, "a server with no models says so")
    check(ChromiumAssistantRules.status(model: "x", result: .failure(.unreachable)) == .unreachable(AssistantError.unreachable.errorDescription ?? ""), "a closed port reads as Cannot reach server")
    check(ChromiumAssistantStatus.unreachable("x").text?.hasPrefix("Cannot reach server") == true && ChromiumAssistantStatus.notInstalled(model: "m", installed: ["a"]).text?.hasPrefix("Model not installed") == true
            && ChromiumAssistantStatus.connected(model: "m").text?.hasPrefix("Connected") == true, "the three states read as the settings window words them")
    check(ChromiumAssistantStatus.notInstalled(model: "m", installed: ["a"]).kind == .warning && ChromiumAssistantStatus.unreachable("").kind == .error && ChromiumAssistantStatus.connected(model: "m").kind == .success, "each state has its own notice kind")
    check({ if case .failure = ChromiumAssistantRules.model("") { return true }; return false }(), "an empty model name is refused")
    // The model object: editing the address forgets a check; editing the model re-reads the last list; saving goes through the owner.
    var stored = (endpoint: "http://127.0.0.1:11434", model: "llama3.2")
    var saves = 0
    let access = ChromiumAssistantAccess(load: { stored }, save: { endpoint, model in saves += 1; stored = (endpoint, model); return nil },
                                         installed: { _ in .success(installedModels) })
    let assistant = ChromiumAssistantModel(access: access)
    check(assistant.endpoint == stored.endpoint && assistant.model == "llama3.2" && assistant.status == .unchecked, "the section opens on the stored values")
    assistant.endpoint = "http://example.com"; assistant.save()
    check(saves == 0 && assistant.canSave == false && assistant.endpointProblem != nil, "a non-loopback endpoint cannot be saved")
    assistant.endpoint = "http://127.0.0.1:11434"
    assistant.pick("qwen2.5:3b"); assistant.save()
    check(saves == 1 && stored.model == "qwen2.5:3b" && assistant.saved, "a picked model is saved through the owner")

    // Saved window frames reopen on a connected screen.
    let main: [Double] = [0, 0, 1440, 875], second: [Double] = [1440, 100, 1920, 1000]
    check(ChromiumWindowPlacement.placed([175, 51, 1157, 734], onScreens: [main]) == [175, 51, 1157, 734], "a frame fully on a screen is kept exactly")
    check(ChromiumWindowPlacement.placed([1500, 150, 800, 600], onScreens: [main, second]) == [1500, 150, 800, 600], "a frame on the second screen is kept")
    check(ChromiumWindowPlacement.placed([1500, 150, 800, 600], onScreens: [main]) == [640, 150, 800, 600], "a frame whose display is gone is moved onto the remaining screen")
    check(ChromiumWindowPlacement.placed([-300, -200, 1000, 700], onScreens: [main]) == [0, 0, 1000, 700], "a frame hanging off the corner is pulled inside")
    check(ChromiumWindowPlacement.placed([100, 100, 3000, 2000], onScreens: [main]) == [0, 0, 1440, 875], "a frame larger than the screen is shrunk to it")
    check(ChromiumWindowPlacement.placed([1300, 100, 800, 600], onScreens: [main, second]) == [1440, 100, 800, 600], "a straddling frame goes to the screen holding most of it")
    check(ChromiumWindowPlacement.placed([175, 251, 1157, 734], onScreens: []) == nil && ChromiumWindowPlacement.placed([1, 2, 3], onScreens: [main]) == nil
            && ChromiumWindowPlacement.placed([0, 0, 50, 50], onScreens: [main]) == nil && ChromiumWindowPlacement.placed([.nan, 0, 800, 600], onScreens: [main]) == nil, "no screens or an invalid saved frame place nothing")
}
