import Foundation

/// The media row the sidebar offers, as the WebKit app's mini player does: the most recently playing page that is not on
/// screen, while it plays or after it was paused from the row. `ChromiumMediaTracker` owns which page that is; the native shell
/// adds the page's title and Chromium's own mute state when it publishes the row.
struct ChromiumMediaPlayer: Codable, Equatable {
    var browser: Int
    var playing: Bool
    var hasVideo: Bool
}

/// What each page's media is doing, as its media events last reported. Pages are Chromium browser identifiers; nothing is
/// persisted and a closed or navigated page is forgotten.
struct ChromiumMediaTracker {
    struct Entry: Equatable {
        var activity: MediaActivity
        var lastPlayedAt: Date?
        var held = false
    }
    static let maxPages = 512
    private(set) var entries: [Int: Entry] = [:]

    /// A page's report (the parsed JSON of the script's object). False when it is not the expected booleans.
    @discardableResult
    mutating func report(_ body: Any, browser: Int, now: Date = Date()) -> Bool {
        guard let activity = MediaActivity(report: body), entries[browser] != nil || entries.count < Self.maxPages else { return false }
        var entry = entries[browser] ?? Entry(activity: .none)
        if activity.playing { entry.lastPlayedAt = now; entry.held = false }
        entry.activity = activity
        entries[browser] = entry
        return true
    }

    mutating func forget(_ browser: Int) { entries[browser] = nil }
    /// Play or pause from the row keeps the row in place while paused.
    mutating func toggled(_ browser: Int) {
        guard let playing = entries[browser]?.activity.playing else { return }
        entries[browser]?.held = playing
    }
    /// Closing the row lets it go.
    mutating func dismissed(_ browser: Int) { entries[browser]?.held = false }

    /// Which of `browsers` have media playing right now, for the mute button on their sidebar rows.
    func playing(in browsers: [Int]) -> [Int] {
        browsers.filter { entries[$0]?.activity.playing == true }
    }

    /// The page the row offers among `browsers` (a window's pages), never one of the `visible` ones.
    func player(in browsers: [Int], visible: Set<Int>) -> ChromiumMediaPlayer? {
        browsers.compactMap { id in entries[id].map { (id: id, entry: $0) } }
            .filter { !visible.contains($0.id) && $0.entry.activity.hasMedia && ($0.entry.activity.playing || $0.entry.held) }
            .max { ($0.entry.lastPlayedAt ?? .distantPast) < ($1.entry.lastPlayedAt ?? .distantPast) }
            .map { ChromiumMediaPlayer(browser: $0.id, playing: $0.entry.activity.playing, hasVideo: $0.entry.activity.hasVideo) }
    }
}

/// The page script for Chromium: the shared media script, reporting through CEF's message router (`flareQuery`, main frame only),
/// plus Picture in Picture through the page's own `requestPictureInPicture` (Chrome's native player). Picture in Picture needs a
/// user action, so the native shell evaluates `pip()` as one.
enum ChromiumMediaScript {
    static let source = MediaPageScript.source(
        report: "m => window.flareQuery({ request: JSON.stringify(Object.assign({ flareMedia: true }, m)), onSuccess: () => {}, onFailure: () => {} })",
        extras: """
          // Pages that were already playing when the script arrived report once now; later changes come from events.
          const playing = all().find(e => !e.paused && !e.ended);
          if (playing) state.last = playing;
          post();
          // Opens Chrome's Picture in Picture window for the playing (or last played) video, or closes it.
          // 'opened', 'closed' or 'none' when no video can use it.
          state.pip = async () => {
            if (document.pictureInPictureElement) { await document.exitPictureInPicture(); return 'closed'; }
            const current = all().filter(e => e.tagName === 'VIDEO' && !e.paused && !e.ended)[0]
              || (state.last && state.last.isConnected && state.last.tagName === 'VIDEO' ? state.last : null);
            if (!current || !document.pictureInPictureEnabled || current.disablePictureInPicture) return 'none';
            await current.requestPictureInPicture();
            return 'opened';
          };
          // Automatic Picture in Picture: enter only (a playing video, when none is open) or leave only.
          state.pipTo = async (on) => {
            if (!on) {
              if (document.pictureInPictureElement) { await document.exitPictureInPicture(); return 'closed'; }
              return 'none';
            }
            if (document.pictureInPictureElement) return 'none';
            const current = all().filter(e => e.tagName === 'VIDEO' && !e.paused && !e.ended)[0];
            if (!current || !document.pictureInPictureEnabled || current.disablePictureInPicture) return 'none';
            await current.requestPictureInPicture();
            return 'opened';
          };
        """)
}

/// The Media Library model for this data root: one, shared by the Library, Downloads and captures, so a picture saved from a
/// capture shows in an open Library at once.
@MainActor
enum ChromiumMediaLibrary {
    /// The data root the browser windows use; set by the native shell when the layout connection starts.
    static var directory: URL?
    private static var shared: (directory: URL, media: MediaModel)?

    static func model(directory: URL) -> MediaModel {
        if let shared, shared.directory == directory { return shared.media }
        let created = MediaModel(store: DocumentStore<MediaDocument>(directory: directory))
        shared = (directory, created)
        return created
    }
}
