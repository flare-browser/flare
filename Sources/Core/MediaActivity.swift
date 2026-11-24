import Foundation

/// What a page's media is doing, as last reported by its own media events. `hasMedia` means there is an element the
/// browser can play or pause (one is playing, or one played earlier and is still in the page).
struct MediaActivity: Equatable {
    var playing = false
    var hasMedia = false
    var hasVideo = false
    var muted = false

    static let none = MediaActivity()

    /// Parses a report posted by the page script. Anything that is not the expected dictionary of booleans is refused.
    init?(report: Any) {
        guard let body = report as? [String: Any],
              let playing = body["playing"] as? Bool, let hasMedia = body["hasMedia"] as? Bool,
              let hasVideo = body["hasVideo"] as? Bool, let muted = body["muted"] as? Bool else { return nil }
        self.init(playing: playing, hasMedia: hasMedia || playing, hasVideo: hasVideo, muted: muted)
    }

    init(playing: Bool = false, hasMedia: Bool = false, hasVideo: Bool = false, muted: Bool = false) {
        self.playing = playing
        self.hasMedia = hasMedia
        self.hasVideo = hasVideo
        self.muted = muted
    }
}

/// The engine-neutral half of Flare's media page script: it listens to media events, remembers the element last played, reports
/// booleans through `report` (a JavaScript function expression taking one object) and offers `toggle` and `pause`. Each engine
/// adds its own commands as `extras`, which run in the same closure and can use `state`, `all` and `post`. The script only
/// ever reports booleans; page text never reaches it or leaves it.
enum MediaPageScript {
    static func source(report: String, extras: String) -> String {
        """
        (() => {
          if (window.__flareMedia) return;
          const state = { last: null, muted: false };
          window.__flareMedia = state;
          const all = () => Array.from(document.querySelectorAll('video,audio'));
          const post = () => {
            const playing = all().filter(e => !e.paused && !e.ended);
            const last = state.last && state.last.isConnected ? state.last : null;
            const current = playing[0] || last;
            (\(report))({
              playing: playing.length > 0, hasMedia: !!current, hasVideo: !!current && current.tagName === 'VIDEO', muted: state.muted });
          };
          for (const type of ['play', 'playing', 'pause', 'ended', 'emptied']) {
            document.addEventListener(type, e => {
              const el = e.target;
              if (!(el instanceof HTMLMediaElement)) return;
              if (type === 'play' || type === 'playing') { state.last = el; if (state.muted) el.muted = true; }
              post();
            }, true);
          }
          state.toggle = () => {
            const playing = all().filter(e => !e.paused && !e.ended);
            if (playing.length) playing.forEach(e => e.pause());
            else if (state.last && state.last.isConnected) state.last.play().catch(() => {});
            return true;
          };
          state.pause = () => { all().forEach(e => e.pause()); return true; };
        \(extras)
        })();
        """
    }
}
