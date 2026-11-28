import AppKit
import Foundation

/// Downloads in the Chromium preview. Chromium's handler reports each download item; this ledger turns those reports into
/// the same `DownloadRecord`s the WebKit app keeps (`DownloadLog`), decides where a download goes with the shared
/// `DownloadDestination` rules, and answers the Downloads panel's actions. It never starts or stops a transfer itself:
/// actions that need Chromium come back as `ChromiumDownloadNative` steps for the native shell to run.

/// One reported moment of a Chromium download item. `scope` names the Chromium profile that owns the item ("private" for
/// a private window, a profile ID, or "default"), because item numbers are only unique within one profile.
struct ChromiumDownloadEvent: Decodable, Equatable {
    enum State: String, Decodable { case progress, paused, complete, canceled, interrupted }
    var scope: String
    var item: UInt32
    var state: State
    /// Where Chromium says the file is now (a temporary file while it downloads).
    var path: String
    /// Where Flare planned the file to end up, when Flare chose it.
    var target: String? = nil
    var url: String? = nil
    var received: Int64 = 0
    /// -1 when the server did not say.
    var total: Int64 = -1
    /// Chromium's interrupt reason code.
    var reason: Int? = nil
    /// Chromium still holds the item and can continue it.
    var resumable = false
}

/// One interrupted or paused download the patched engine kept across a restart (`flare_download_resumable`, cef-patches 0018).
/// `guid` is stable across restarts; `id` is only unique within the profile's download manager.
struct ChromiumResumableDownload: Decodable, Equatable {
    var guid: String
    var id: UInt32
    var url: String? = nil
    var path: String
    var targetPath: String? = nil
    /// "interrupted", "progress" (with `paused`), or another engine state, which is not merged.
    var state: String
    var paused = false
    var canResume = false
    var received: Int64 = 0
    /// -1 when the server did not say.
    var total: Int64 = -1
    /// Seconds since 1970.
    var startTime: Double? = nil

    /// What `flare_download_resume_info_async` said about continuing it (cef-patches 0019); the native side attaches it to each item.
    var info: ChromiumResumeInfo? = nil

    /// Where the file is, preferring the planned target over the partial file.
    var location: String { [targetPath, path].compactMap { $0 }.first { $0.hasPrefix("/") } ?? "" }
    /// Only a download that is stopped and that the engine lists as continuable is a candidate for Resume; `ChromiumResumeOffer`
    /// decides whether it is offered.
    var offersResume: Bool { canResume && (state == "interrupted" || (state == "progress" && paused)) && location.hasPrefix("/") }
}

/// The engine's answer for one restored download (`flare_download_resume_info_async`, cef-patches 0019).
struct ChromiumResumeInfo: Decodable, Equatable {
    /// `file_bytes` of an answer that did not examine the partial file (the engine's synchronous export); it is never a yes.
    static let fileBytesUnchecked: Int64 = -2

    var targetPath: String? = nil
    var path: String? = nil
    var receivedBytes: Int64 = 0
    var totalBytes: Int64 = -1
    /// The partial file's size on disk, -1 when absent, `fileBytesUnchecked` when it was not examined.
    var fileBytes: Int64 = -1
    /// True only for a real byte-range continuation.
    var canResume = false
    var reasonIfNot: String? = nil

    enum CodingKeys: String, CodingKey {
        case targetPath = "target_path", path, receivedBytes = "received_bytes", totalBytes = "total_bytes"
        case fileBytes = "file_bytes", canResume = "can_resume", reasonIfNot = "reason_if_not"
    }
}

/// Whether a restored download is offered "Resume" or stays "Retry". A resumed download continues into the engine's saved target,
/// so Resume is offered only when the engine says it is a byte-range continuation AND the target (and the partial file) lies
/// inside the folder Flare plans downloads into. Anything else, including a missing answer, stays Retry: a resumed download must
/// never be able to write outside the configured folder.
enum ChromiumResumeOffer: Equatable {
    case resume
    /// Retry, with the reason (the engine's `reason_if_not`, or Flare's own) for the tooltip and log.
    case retry(reason: String)

    static let outsideFolder = "target_outside_download_folder"

    /// `folders` is the folder download planning uses for the profile: Flare's chosen folder, else the default folder; with
    /// `--flare-test-download-dir`, only that folder. Empty means no folder is known, which denies.
    /// `listingOnly` is a runtime-check mode (`--flare-test-engine-resume-unchecked`, only with a test folder): with no engine answer it decides
    /// from the listing (`canResume`, which is also true when the engine would restart from byte 0) and the same folder rule.
    static func decide(_ item: ChromiumResumableDownload, folders: [URL], listingOnly: Bool = false) -> ChromiumResumeOffer {
        let files: [String]
        if let info = item.info {
            guard info.canResume else { return .retry(reason: info.reasonIfNot?.isEmpty == false ? info.reasonIfNot! : "engine_cannot_resume") }
            guard info.fileBytes != ChromiumResumeInfo.fileBytesUnchecked else { return .retry(reason: "file_not_checked") }
            guard item.canResume else { return .retry(reason: "engine_not_resumable") }
            guard let target = info.targetPath else { return .retry(reason: outsideFolder) }
            files = [target] + [info.path].compactMap { $0 }.filter { !$0.isEmpty }
        } else {
            guard listingOnly else { return .retry(reason: "no_resume_info") }
            guard item.canResume else { return .retry(reason: "engine_not_resumable") }
            files = [item.targetPath ?? item.path, item.path]
        }
        guard !folders.isEmpty else { return .retry(reason: outsideFolder) }
        return files.filter { !$0.isEmpty }.allSatisfy({ isInside($0, folders: folders) }) ? .resume : .retry(reason: outsideFolder)
    }

    /// True when the absolute `path`, with symbolic links and `..` resolved, is below one of `folders`.
    static func isInside(_ path: String, folders: [URL]) -> Bool {
        guard path.hasPrefix("/"), !path.contains("\0") else { return false }
        // The file may not exist yet, so resolve its folder (and the file itself when it is there).
        let url = URL(fileURLWithPath: path)
        let resolvedFile = url.deletingLastPathComponent().resolvingSymlinksInPath().appendingPathComponent(url.lastPathComponent)
        let target = (FileManager.default.fileExists(atPath: path) ? resolvedFile.resolvingSymlinksInPath() : resolvedFile).pathComponents
        return folders.contains { folder in
            let base = folder.resolvingSymlinksInPath().pathComponents
            return !base.isEmpty && target.count > base.count && Array(target.prefix(base.count)) == base
        }
    }
}

/// Chromium work the layout owner cannot do itself.
struct ChromiumDownloadNative: Encodable, Equatable {
    var action: String
    var scope: String
    var item: UInt32 = 0
    var url: String? = nil
    /// Set for a download the engine kept across a restart: it is resumed and followed by this identifier, not by a live callback.
    var guid: String? = nil
}

struct ChromiumDownloadFailure: Error, Equatable { var message: String }

/// Where a download goes, as the layout decides it. `intervene` is false when no Flare setting applies and Chromium should
/// keep its own destination.
struct ChromiumDownloadPlan: Encodable, Equatable {
    var path: String
    var ask: Bool
    var intervene: Bool
    /// Flare's own folder or "ask" choice decided this (rather than only Tidy Downloads, which leaves Chrome's prompt choice alone).
    var explicit: Bool
    var folder: String
    /// A chosen folder was set but no longer exists, so the default folder is used (as in the WebKit app).
    var fellBack: Bool
    var tidied: Bool
}

struct ChromiumDownloadRow: Encodable, Equatable {
    var id: UUID
    var filename: String
    var path: String
    var sourceURL: String?
    var state: String
    var detail: String?
    var progress: Double
    var canPause: Bool
    var canResume: Bool
    var canRetry: Bool
    var canCancel: Bool
    var exists: Bool
    /// Why the engine's Resume is not offered for a restored download (tooltip text), when it is not.
    var note: String? = nil
}

/// Opening and revealing files. Runtime checks run with `simulated` set, so nothing opens an app or a Finder window.
var chromiumDownloadFilesSimulated = false

final class ChromiumDownloadLedger {
    /// CEF hands out a resume callback (`CefDownloadItemCallback`) only for items of the running session, and the layout keeps no
    /// resume data, so a download paused at quit comes back as interrupted; Retry restarts it from its saved address.
    static let pausedAtQuitDetail = "Interrupted — Retry"
    /// An entry the engine still holds after a restart (cef-patches 0018): Resume continues the partial file.
    static let engineResumeDetail = "Interrupted — Resume"
    /// What an entry says after a relaunch found it paused or running at quit.
    static let relaunchDetails: Set<String> = [pausedAtQuitDetail, DownloadLog.interruptedDetail]
    /// `guid` is set for a download the engine kept across a restart. It has no live pause or cancel callback, so only Resume applies.
    private struct Handle: Equatable { var scope: String; var item: UInt32; var resumable: Bool; var guid: String? = nil }

    private(set) var records: [DownloadRecord]
    private(set) var progress: [UUID: Double] = [:]
    private var live: [String: UUID] = [:]
    private var handles: [UUID: Handle] = [:]
    /// Keys of items whose entry was removed; their later reports are ignored until they end.
    private var ignored: Set<String> = []
    /// Source address of a retried download → the entry its new item continues.
    private var restarting: [String: UUID] = [:]
    /// Source addresses of retries cancelled before Chromium reported their new item: that item is cancelled when it appears.
    private var cancelledRestarts: Set<String> = []
    /// Engine downloads already merged, by guid, so polling the engine again changes nothing.
    private var merged: [String: UUID] = [:]
    /// Why a restored download stays Retry (the engine's reason or the folder rule), by entry; memory only.
    private var retryNotes: [UUID: String] = [:]
    private let store: DocumentStore<DownloadLog>?
    private let clock: () -> Date
    private var lastNotified = Date.distantPast
    var onChange: (() -> Void)?
    var onProblem: ((String) -> Void)?
    private(set) var loadProblem: String?

    init(store: DocumentStore<DownloadLog>?, clock: @escaping () -> Date = { Date() }) {
        self.store = store
        self.clock = clock
        switch store?.load() ?? .none {
        case .loaded(let log):
            let now = clock()
            // Nothing from an earlier launch is still held by Chromium, so a paused entry can only be retried.
            records = log.afterRelaunch(now: now).records.map { record in
                guard record.state == .paused else { return record }
                var out = record
                out.state = .failed; out.finishedAt = now; out.detail = Self.pausedAtQuitDetail
                return out
            }
        case .unreadable(let reason):
            records = []
            loadProblem = "Your downloads list couldn't be read (\(reason)). It is kept as a copy before Flare saves a new one."
        case .none: records = []
        }
    }

    var isEmpty: Bool { records.isEmpty }
    func record(_ id: UUID) -> DownloadRecord? { records.first { $0.id == id } }
    func retryNote(_ id: UUID) -> String? { retryNotes[id] }
    func reservedPaths() -> Set<String> { Set(records.filter { $0.state == .inProgress }.map(\.path)) }

    // MARK: Reports from Chromium

    /// True when `event` is the first report of a download whose Retry was cancelled before it started: the caller cancels
    /// the item, and its later reports are ignored.
    func takeCancelledRestart(_ event: ChromiumDownloadEvent) -> Bool {
        let key = "\(event.scope)/\(event.item)"
        guard !cancelledRestarts.isEmpty, live[key] == nil, !ignored.contains(key),
              let source = event.url.flatMap(URL.init(string:)).flatMap(SessionSanitizer.persistableURL),
              cancelledRestarts.remove(source) != nil else { return false }
        let ends = event.state == .complete || event.state == .canceled || (event.state == .interrupted && !event.resumable)
        if !ends { ignored.insert(key) }
        return true
    }

    @discardableResult
    func apply(_ event: ChromiumDownloadEvent) -> UUID? {
        let key = "\(event.scope)/\(event.item)"
        let ends = event.state == .complete || event.state == .canceled || (event.state == .interrupted && !event.resumable)
        if ignored.contains(key) {
            if ends { ignored.remove(key) }
            return nil
        }
        let now = clock()
        let location = event.state == .complete ? event.path : (event.target ?? event.path)
        let source = event.url.flatMap(URL.init(string:)).flatMap(SessionSanitizer.persistableURL)
        var id = live[key]
        var changed = false
        if id == nil {
            guard location.hasPrefix("/") else { return nil }
            if let source, let continuing = restarting.removeValue(forKey: source), records.contains(where: { $0.id == continuing }) {
                id = continuing
            } else {
                let created = UUID()
                records.append(DownloadRecord(id: created, filename: (location as NSString).lastPathComponent, sourceURL: source, path: location,
                                              startedAt: now, finishedAt: nil, state: .inProgress, detail: nil))
                let dropped = DownloadLog.trim(&records, keeping: Set(live.values).union([created]))
                if dropped > 0 { onProblem?(DownloadLog.trimmedMessage(dropped)) }
                id = created
            }
            live[key] = id
            changed = true
        }
        guard let id, let index = records.firstIndex(where: { $0.id == id }) else { return nil }
        let before = records[index]
        var next = before
        if location.hasPrefix("/") { next.path = location; next.filename = (location as NSString).lastPathComponent }
        next.detail = nil
        switch event.state {
        case .complete: next.state = .completed
        case .canceled: next.state = .cancelled
        case .paused: next.state = .paused
        case .progress: next.state = .inProgress
        case .interrupted:
            // The user's own stop (or Chromium shutting down) is a cancellation, not a failure.
            if let code = event.reason, code == 40 || code == 41 { next.state = .cancelled }
            else { next.state = .failed; next.detail = Self.describe(event.reason) }
        }
        let stopped = next.state == .completed || next.state == .cancelled || next.state == .failed
        next.finishedAt = stopped ? (before.state == next.state ? before.finishedAt ?? now : now) : nil
        records[index] = next
        if next != before { changed = true }
        switch event.state {
        case .progress:
            handles[id] = Handle(scope: event.scope, item: event.item, resumable: false, guid: handles[id]?.guid)
            let fraction = event.total > 0 ? min(1, max(0, Double(event.received) / Double(event.total))) : 0
            progress[id] = fraction
        case .paused:
            handles[id] = Handle(scope: event.scope, item: event.item, resumable: true, guid: handles[id]?.guid)
            progress[id] = nil
        case .interrupted where event.resumable:
            handles[id] = Handle(scope: event.scope, item: event.item, resumable: true, guid: handles[id]?.guid)
            progress[id] = nil
        default:
            handles[id] = nil; progress[id] = nil; live[key] = nil
        }
        if changed {
            // Progress alone is not saved; a new entry or any change to one is.
            save()
            notify(force: true)
        } else if event.state == .progress {
            notify(force: false)
        }
        return id
    }

    private static func describe(_ reason: Int?) -> String {
        // The engine's status for a download it kept across a restart names the reason as text, not as a code.
        guard let reason else { return "The download was interrupted." }
        switch reason {
        case 2: return "Flare can’t write to that folder."
        case 3: return "There isn’t enough disk space."
        case 5: return "The file name is too long."
        case 20...24: return "The network connection failed."
        case 30...39: return "The website refused or couldn’t finish the download."
        case let code: return "The download was interrupted (code \(code))."
        }
    }

    private func notify(force: Bool) {
        let now = clock()
        guard force || now.timeIntervalSince(lastNotified) >= 0.2 else { return }
        lastNotified = now
        onChange?()
    }

    // MARK: What can be done

    func canPause(_ id: UUID) -> Bool { record(id)?.state == .inProgress && handles[id] != nil && handles[id]?.guid == nil }
    func canResume(_ id: UUID) -> Bool {
        guard let record = record(id), let handle = handles[id] else { return false }
        return handle.resumable && (record.state == .paused || record.state == .failed)
    }
    func canCancel(_ id: UUID) -> Bool {
        guard let record = record(id) else { return false }
        // The engine offers no cancel for a download it kept across a restart, so a resumed one runs to its end.
        if handles[id]?.guid != nil && record.state == .inProgress { return false }
        return record.state == .paused || record.state == .inProgress
    }
    /// Retry is offered for stopped downloads that came from a web address.
    func canRetry(_ id: UUID) -> Bool {
        guard let record = record(id), [.failed, .cancelled, .paused].contains(record.state) else { return false }
        return record.sourceURL.flatMap(URL.init(string:)) != nil
    }

    func native(_ action: String, _ id: UUID) -> ChromiumDownloadNative? {
        handles[id].map { ChromiumDownloadNative(action: action, scope: $0.scope, item: $0.item, guid: $0.guid) }
    }

    /// True when the entry's download is held by the engine across a restart rather than by a live callback.
    func isEngineHeld(_ id: UUID) -> Bool { handles[id]?.guid != nil }

    // MARK: Downloads the engine kept across a restart

    /// Merges what `flare_download_resumable` returned for `scope` as "Interrupted — Resume" entries. Returns how many entries
    /// were added or changed. `folders` is where downloads of the profile may be written (see `ChromiumResumeOffer`).
    ///
    /// - A guid already merged changes nothing, so the engine can be polled repeatedly while its history loads.
    /// - Only stopped downloads the engine can continue are candidates (`offersResume`), and only those `ChromiumResumeOffer`
    ///   accepts are merged; a refused one keeps "Interrupted — Retry" and its reason (`retryNote`).
    /// - An entry the relaunch turned into "Interrupted — Retry" for the same file (its path, else its source address) becomes
    ///   the Resume entry instead of being listed twice. Any other download is added as a new failed entry.
    /// - An item that cannot be told apart from an entry already holding a live download of this session is not touched.
    @discardableResult
    func mergeResumable(_ items: [ChromiumResumableDownload], scope: String, folders: [URL], listingOnly: Bool = false) -> Int {
        var changes = 0
        let now = clock()
        for item in items where item.offersResume && merged[item.guid] == nil {
            let key = "\(scope)/\(item.id)"
            if ignored.contains(key) || live[key] != nil { continue }
            let location = item.location
            let source = item.url.flatMap(URL.init(string:)).flatMap(SessionSanitizer.persistableURL)
            let candidates = records.indices.filter { records[$0].state == .failed && Self.relaunchDetails.contains(records[$0].detail ?? "")
                                                       && handles[records[$0].id] == nil }
            let index = candidates.first { records[$0].path == location || records[$0].path == item.path }
                ?? candidates.first { source != nil && records[$0].sourceURL == source }
            if case .retry(let reason) = ChromiumResumeOffer.decide(item, folders: folders, listingOnly: listingOnly) {
                if let index, retryNotes[records[index].id] != reason { retryNotes[records[index].id] = reason; changes += 1 }
                continue
            }
            let id: UUID
            if let index {
                id = records[index].id
                records[index].detail = Self.engineResumeDetail
                records[index].finishedAt = records[index].finishedAt ?? now
            } else {
                id = UUID()
                let started = item.startTime.map { Date(timeIntervalSince1970: $0) } ?? now
                records.append(DownloadRecord(id: id, filename: (location as NSString).lastPathComponent, sourceURL: source, path: location,
                                              startedAt: started, finishedAt: now, state: .failed, detail: Self.engineResumeDetail))
                let dropped = DownloadLog.trim(&records, keeping: Set(live.values).union([id]))
                if dropped > 0 { onProblem?(DownloadLog.trimmedMessage(dropped)) }
            }
            retryNotes[id] = nil
            handles[id] = Handle(scope: scope, item: item.id, resumable: true, guid: item.guid)
            live[key] = id
            merged[item.guid] = id
            progress[id] = nil
            changes += 1
        }
        if changes > 0 { save(); notify(force: true) }
        return changes
    }

    // MARK: Actions

    /// Marks a stopped entry as downloading again and returns the address to start. The next item for that address
    /// continues this entry instead of adding one.
    func beginRetry(_ id: UUID) -> String? {
        guard canRetry(id), let index = records.firstIndex(where: { $0.id == id }), let source = records[index].sourceURL else { return nil }
        records[index].state = .inProgress; records[index].detail = nil; records[index].finishedAt = nil
        restarting[source] = id
        save(); notify(force: true)
        return source
    }

    /// The restart could not begin: the entry goes back to failed.
    func failRetry(_ id: UUID, detail: String) {
        guard let index = records.firstIndex(where: { $0.id == id }), records[index].state == .inProgress else { return }
        restarting = restarting.filter { $0.value != id }
        records[index].state = .failed; records[index].finishedAt = clock(); records[index].detail = detail
        save(); notify(force: true)
    }

    /// The entry a restarted download for `address` will continue.
    func continuation(for address: String) -> DownloadRecord? {
        guard let source = URL(string: address).flatMap(SessionSanitizer.persistableURL), let id = restarting[source] else { return nil }
        return record(id)
    }

    func markCancelled(_ id: UUID) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return }
        // A Retry still waiting for its first report: its item must not bring the entry back when it starts.
        if handles[id] == nil, let source = records[index].sourceURL, restarting[source] == id {
            restarting[source] = nil
            cancelledRestarts.insert(source)
        }
        handles[id] = nil; progress[id] = nil
        records[index].state = .cancelled; records[index].finishedAt = clock(); records[index].detail = nil
        save(); notify(force: true)
    }

    /// Removes entries that are not downloading, never deleting files. Items Chromium still holds for them (paused
    /// ones) are returned so the caller can end them.
    @discardableResult
    func remove(_ ids: Set<UUID>) -> [ChromiumDownloadNative] {
        var natives: [ChromiumDownloadNative] = []
        let removable = Set(records.filter { ids.contains($0.id) && $0.state != .inProgress }.map(\.id))
        for id in removable {
            if let handle = handles.removeValue(forKey: id) {
                // The engine has no live callback for a download it kept across a restart, so there is nothing to cancel.
                // (Its guid stays merged for the session so a later poll does not list it again.)
                if handle.guid == nil { natives.append(ChromiumDownloadNative(action: "cancel", scope: handle.scope, item: handle.item)) }
                let key = "\(handle.scope)/\(handle.item)"
                live[key] = nil
                ignored.insert(key)
            }
            progress[id] = nil; retryNotes[id] = nil
            restarting = restarting.filter { $0.value != id }
        }
        records.removeAll { removable.contains($0.id) }
        save(); notify(force: true)
        return natives
    }

    func clearFinished() -> [ChromiumDownloadNative] {
        remove(Set(records.filter { $0.state != .inProgress }.map(\.id)))
    }

    /// A private session ended: its entries go, and anything still reporting is ignored.
    func discardAll() {
        for (key, _) in live { ignored.insert(key) }
        records = []; progress = [:]; live = [:]; handles = [:]; restarting = [:]; cancelledRestarts = []; merged = [:]; retryNotes = [:]
        notify(force: true)
    }

    func rows() -> [ChromiumDownloadRow] {
        records.reversed().map { record in
            ChromiumDownloadRow(id: record.id, filename: record.filename, path: record.path, sourceURL: record.sourceURL,
                                state: record.state.rawValue, detail: record.detail, progress: progress[record.id] ?? 0,
                                canPause: canPause(record.id), canResume: canResume(record.id),
                                canRetry: canRetry(record.id) && !canResume(record.id), canCancel: canCancel(record.id),
                                exists: FileManager.default.fileExists(atPath: record.path),
                                note: retryNotes[record.id])
        }
    }

    // MARK: Saving

    func save() {
        guard let store else { return }
        do { if let kept = try store.save(DownloadLog(records: records)) { onProblem?("The previous downloads list was preserved at \(kept.path).") } }
        catch { onProblem?("Couldn't save your downloads list: \(error.localizedDescription)") }
    }
}

/// The saved list and the memory-only list of private windows, and the decisions around them.
final class ChromiumDownloads {
    /// Nothing from a private window is written to disk, as in the WebKit app; the list ends with the private session.
    static let privateScope = "private"
    let saved: ChromiumDownloadLedger
    let session = ChromiumDownloadLedger(store: nil)

    init(directory: URL) {
        saved = ChromiumDownloadLedger(store: DocumentStore(directory: directory))
        for ledger in [saved, session] {
            ledger.onChange = { [weak ledger] in NotificationCenter.default.post(name: .chromiumDownloadsDidChange, object: ledger) }
        }
    }

    func ledger(isPrivate: Bool) -> ChromiumDownloadLedger { isPrivate ? session : saved }
    func ledger(holding id: UUID) -> ChromiumDownloadLedger? {
        saved.record(id) != nil ? saved : session.record(id) != nil ? session : nil
    }

    /// Where a download goes. `settings` are Flare's settings as they apply to the profile (private windows: Flare's own).
    /// `fallback` replaces the user's Downloads folder (runtime checks only). A restarted download keeps its entry's place.
    func plan(suggested: String, tidyName: String?, url: String?, settings: AppSettings, fallback: URL?, isPrivate: Bool) -> ChromiumDownloadPlan {
        let ledger = ledger(isPrivate: isPrivate)
        let defaultFolder = fallback ?? DownloadDestination.systemFolder()
        if let url, let record = ledger.continuation(for: url) {
            let old = URL(fileURLWithPath: record.path)
            let destination = FileManager.default.fileExists(atPath: old.path)
                ? DownloadDestination.unique(in: old.deletingLastPathComponent(), suggested: old.lastPathComponent, reserved: ledger.reservedPaths().subtracting([record.path]))
                : old
            return ChromiumDownloadPlan(path: destination.path, ask: false, intervene: true, explicit: true, folder: destination.deletingLastPathComponent().path,
                                        fellBack: false, tidied: false)
        }
        let placement = settings.downloadPlacement
        let folder = DownloadDestination.folder(for: placement, fallback: defaultFolder)
        let name = tidyName ?? suggested
        let destination = DownloadDestination.unique(in: folder, suggested: name, reserved: ledger.reservedPaths())
        return ChromiumDownloadPlan(path: destination.path, ask: placement.askWhere,
                                    intervene: tidyName != nil || placement.folder != nil || placement.askWhere,
                                    explicit: placement.folder != nil || placement.askWhere, folder: folder.path, fellBack: placement.folder != nil && folder != placement.folder, tidied: tidyName != nil)
    }

    /// The folders a restored download may continue in: the folder `plan` would choose for the profile (Flare's chosen folder while it
    /// exists, else the default one), or only the test folder under `--flare-test-download-dir`, which overrides every setting.
    static func resumeFolders(settings: AppSettings, fallback: URL?, testFolder: Bool) -> [URL] {
        if testFolder { return fallback.map { [$0] } ?? [] }
        return [DownloadDestination.folder(for: settings.downloadPlacement, fallback: fallback ?? DownloadDestination.systemFolder())]
    }

    struct Outcome: Equatable {
        var natives: [ChromiumDownloadNative] = []
        var file: String? = nil
    }

    /// Carries out a Downloads action on a record, or on every stopped record for "clear". Chromium-side steps are returned.
    func perform(_ action: String, record id: UUID?, isPrivate: Bool) throws -> Outcome {
        if action == "clear" { return Outcome(natives: ledger(isPrivate: isPrivate).clearFinished()) }
        guard let id, let ledger = ledger(holding: id), let record = ledger.record(id) else {
            throw ChromiumDownloadFailure(message: "That download is no longer in the list.")
        }
        switch action {
        case "pause":
            guard ledger.canPause(id), let step = ledger.native("pause", id) else { throw ChromiumDownloadFailure(message: "This download can’t be paused now.") }
            return Outcome(natives: [step])
        case "resume":
            guard ledger.canResume(id), let step = ledger.native("resume", id) else {
                throw ChromiumDownloadFailure(message: "Chromium can’t continue this download. Retry starts it again.")
            }
            // Resuming an engine-held download follows it by status polling, which reports through the usual events.
            return Outcome(natives: [step])
        case "cancel":
            guard ledger.canCancel(id) else { throw ChromiumDownloadFailure(message: "This download has already ended.") }
            if let step = ledger.native("cancel", id) { return Outcome(natives: [step]) }
            ledger.markCancelled(id)
            return Outcome()
        case "retry":
            guard let source = ledger.beginRetry(id) else { throw ChromiumDownloadFailure(message: "This download has no web address to start again from.") }
            let scope = isPrivate || ledger === session ? Self.privateScope : "saved"
            return Outcome(natives: [ChromiumDownloadNative(action: "retry", scope: scope, url: source)])
        case "retryUnavailable":
            ledger.failRetry(id, detail: "The download could not be started again.")
            return Outcome()
        case "remove":
            guard record.state != .inProgress else { throw ChromiumDownloadFailure(message: "Cancel the download before removing it.") }
            return Outcome(natives: ledger.remove([id]))
        case "open":
            guard record.state == .completed, FileManager.default.fileExists(atPath: record.path) else {
                throw ChromiumDownloadFailure(message: "The file is no longer where Flare saved it.")
            }
            if !chromiumDownloadFilesSimulated { NSWorkspace.shared.open(URL(fileURLWithPath: record.path)) }
            return Outcome(file: record.path)
        case "reveal":
            guard FileManager.default.fileExists(atPath: record.path) else { throw ChromiumDownloadFailure(message: "The file is no longer where Flare saved it.") }
            if !chromiumDownloadFilesSimulated { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: record.path)]) }
            return Outcome(file: record.path)
        default:
            throw ChromiumDownloadFailure(message: "Unknown download action.")
        }
    }
}

extension Notification.Name {
    /// A download list changed; the object is its `ChromiumDownloadLedger`.
    static let chromiumDownloadsDidChange = Notification.Name("FlareChromiumDownloadsDidChange")
}
