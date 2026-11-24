import Foundation

enum SitePermission: String, Codable, CaseIterable { case ask, block
    var title: String { self == .ask ? "Ask" : "Block" }
}
/// What a page is doing with the camera and microphone right now, as WebKit reports it.
struct CaptureActivity: Equatable {
    enum Use: Equatable { case off, active, muted }
    var camera = Use.off
    var microphone = Use.off

    var isCapturing: Bool { camera != .off || microphone != .off }

    /// "Camera and microphone in use", "Microphone muted", …
    var summary: String? {
        func word(_ use: Use) -> String { use == .muted ? "muted" : "in use" }
        switch (camera, microphone) {
        case (.off, .off): return nil
        case (.off, let mic): return "Microphone \(word(mic))"
        case (let cam, .off): return "Camera \(word(cam))"
        case (let cam, let mic) where cam == mic: return "Camera and microphone \(word(cam))"
        case (let cam, let mic): return "Camera \(word(cam)), microphone \(word(mic))"
        }
    }
}

struct SitePreference: Codable, Equatable {
    var camera = SitePermission.ask
    var microphone = SitePermission.ask
    /// nil follows the app's Picture in Picture setting.
    var automaticPiP: Bool?
    var javaScriptEnabled: Bool?
    var zoom: Double?
    /// The answer to the site's notification request; nil until the user has answered.
    var notifications: NotificationPermission?
    var translation: PageTranslationPreference?
    init() {}
    private enum CodingKeys: String, CodingKey { case camera, microphone, automaticPiP = "pictureInPicture", javaScriptEnabled, zoom, notifications, translation }
    /// Before the app-wide setting, `automaticPiP: false` was written for every saved site as the default, so only
    /// `true` there was a choice.
    private enum LegacyKeys: String, CodingKey { case automaticPiP }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        camera = try c.decodeIfPresent(SitePermission.self, forKey: .camera) ?? .ask
        microphone = try c.decodeIfPresent(SitePermission.self, forKey: .microphone) ?? .ask
        automaticPiP = try c.decodeIfPresent(Bool.self, forKey: .automaticPiP)
            ?? decoder.container(keyedBy: LegacyKeys.self).decodeIfPresent(Bool.self, forKey: .automaticPiP).flatMap { $0 ? true : nil }
        javaScriptEnabled = try c.decodeIfPresent(Bool.self, forKey: .javaScriptEnabled)
        zoom = try c.decodeIfPresent(Double.self, forKey: .zoom)
        notifications = try? c.decodeIfPresent(NotificationPermission.self, forKey: .notifications)
        translation = (try? c.decodeIfPresent(PageTranslationPreference.self, forKey: .translation))?.sanitized
    }
    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(camera, forKey: .camera)
        try c.encode(microphone, forKey: .microphone)
        try c.encodeIfPresent(automaticPiP, forKey: .automaticPiP)
        try c.encodeIfPresent(javaScriptEnabled, forKey: .javaScriptEnabled)
        try c.encodeIfPresent(zoom, forKey: .zoom)
        try c.encodeIfPresent(notifications, forKey: .notifications)
        try c.encodeIfPresent(translation?.sanitized, forKey: .translation)
    }
    /// The choices that differ from the defaults, for a list of remembered site settings ("Camera: Block · Zoom 125%").
    var savedSummary: String? {
        var parts: [String] = []
        if let translation { parts.append("Translate: \(translation.target)") }
        if camera == .block { parts.append("Camera: Block") }
        if microphone == .block { parts.append("Microphone: Block") }
        if let notifications { parts.append("Notifications: \(notifications.title)") }
        if let javaScriptEnabled { parts.append("JavaScript: \(javaScriptEnabled ? "On" : "Off")") }
        if let zoom { parts.append("Zoom \(Int((zoom * 100).rounded()))%") }
        if let automaticPiP { parts.append("Picture in Picture: \(automaticPiP ? "On" : "Off")") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func capturePermission(camera wantsCamera: Bool, microphone wantsMicrophone: Bool) -> SitePermission {
        (wantsCamera && camera == .block) || (wantsMicrophone && microphone == .block) ? .block : .ask
    }
}
struct SitePreferencesDocument: VersionedDocument {
    static let fileName = "sites.json"
    static let currentVersion = 1
    var version = currentVersion
    var sites: [String: SitePreference] = [:]
    /// Removed Profiles whose local choices still need an acknowledged clear.
    var pendingProfileClears: [UUID]? = nil
    func sanitized() -> SitePreferencesDocument {
        var out = SitePreferencesDocument()
        let pending = Array(Set(pendingProfileClears ?? [])).sorted { $0.uuidString < $1.uuidString }
        out.pendingProfileClears = pending.isEmpty ? nil : pending
        for (key, var value) in sites {
            guard case .success(let origin) = WebOrigin.parse(key), origin.description == key else { continue }
            value.translation = value.translation?.sanitized
            value.zoom = value.zoom.flatMap { $0.isFinite ? min(3, max(0.5, $0)) : nil }
            out.sites[key] = value
        }
        return out
    }
}
