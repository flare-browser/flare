import Foundation

/// What a page can ask for that Flare decides per site in the Chromium preview, as the WebKit app does: camera and
/// microphone (Ask or Block) and notifications (Ask, Allow or Block). Location is a request WebKit's site settings never
/// covered; Flare's Chromium preview always refuses it rather than leaving it to Chrome's own prompt.
enum ChromiumSiteRequest: String, CaseIterable { case camera, microphone, notifications, geolocation }

enum ChromiumSiteDecision: String { case allow, deny, ask }

enum ChromiumSitePermissionPolicy {
    /// The answer to a request for `kinds` from a page whose saved choices are `preference`. Anything that is not a clearly
    /// allowed or askable request is refused: no kinds, an address that is not a web origin, location, or notifications
    /// asked for together with something else.
    static func decision(_ preference: SitePreference, kinds: Set<ChromiumSiteRequest>, hasWebOrigin: Bool) -> ChromiumSiteDecision {
        guard hasWebOrigin, !kinds.isEmpty, !kinds.contains(.geolocation) else { return .deny }
        if kinds.contains(.notifications) {
            guard kinds == [.notifications] else { return .deny }
            switch preference.notifications {
            case .allow?: return .allow
            case .block?: return .deny
            case nil: return .ask
            }
        }
        return preference.capturePermission(camera: kinds.contains(.camera), microphone: kinds.contains(.microphone)) == .block ? .deny : .ask
    }

    /// Applies one choice to a site's saved preference: "camera" and "microphone" take ask or block; "notifications" takes
    /// ask (forget the answer), allow or block. Nil means it was applied; otherwise the reason it was refused.
    static func choose(_ kind: String, value: String, in preference: inout SitePreference) -> FailureReason? {
        switch kind {
        case "camera", "microphone":
            guard let chosen = SitePermission(rawValue: value) else { return FailureReason("Choose Ask or Block.") }
            if kind == "camera" { preference.camera = chosen } else { preference.microphone = chosen }
        case "notifications":
            if value == "ask" { preference.notifications = nil; return nil }
            guard let chosen = NotificationPermission(rawValue: value) else { return FailureReason("Choose Ask, Allow or Block.") }
            preference.notifications = chosen
        default: return FailureReason("Choose camera, microphone or notifications.")
        }
        return nil
    }
}

/// One site's permission choices as the preview shows and reports them.
struct ChromiumSitePermissions: Codable, Equatable {
    var origin: String?
    var camera: String
    var microphone: String
    var notifications: String
    /// Always "block": see `ChromiumSiteRequest`.
    var geolocation = "block"
    /// For a decision request: "allow", "deny" or "ask".
    var decision: String?
    /// For a read: whether leaving this site's video tab opens Picture in Picture (the site's own choice, else Flare's setting).
    var automaticPiP: Bool?

    init(origin: String?, _ preference: SitePreference, decision: ChromiumSiteDecision? = nil) {
        self.origin = origin
        camera = preference.camera.rawValue
        microphone = preference.microphone.rawValue
        notifications = preference.notifications?.rawValue ?? "ask"
        self.decision = decision?.rawValue
    }
}
