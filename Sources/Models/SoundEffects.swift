import AppKit

/// Flare's interface sounds and trackpad taps. Both are opt-in settings and both defer to macOS: sounds play only when
/// "Play user interface sound effects" is on, and the trackpad decides whether a tap can be felt.
@MainActor
enum SoundEffects {
    enum Cue { case success, failure }

    /// macOS Sound settings ▸ "Play user interface sound effects" (on when unset).
    static var systemAllowsInterfaceSounds: Bool {
        UserDefaults(suiteName: "com.apple.systemsound")?.object(forKey: "com.apple.sound.uiaudio.enabled") as? Bool ?? true
    }

    static func soundName(_ cue: Cue) -> NSSound.Name { cue == .success ? "Pop" : "Funk" }

    /// The cues played, newest last; read by tests instead of listening.
    private(set) static var played: [Cue] = []

    static func play(_ cue: Cue) {
        guard systemAllowsInterfaceSounds else { return }
        played.append(cue)
        if played.count > 20 { played.removeFirst(played.count - 20) }
        guard let sound = NSSound(named: soundName(cue))?.copy() as? NSSound else { return }
        sound.volume = 0.35
        sound.play()
    }

    /// A light tap while a dragged tab moves over a new place.
    static func reorderTap() {
        NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
    }
}
