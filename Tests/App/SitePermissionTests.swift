import Foundation

// Per-site camera, microphone and notification choices through the layout bridge the native permission
// handler calls. No Chromium, no network, and nothing here reaches an operating-system prompt.

func runChromiumSitePermissionTests(root: URL) {
    let dir = root.appendingPathComponent("site-permissions", isDirectory: true)
    var owner: Bridge? = Bridge(dir)
    let site = "https://camera.example.com/room?x=1"
    func fields(_ extra: [String: Any]) -> [String: Any] { ["url": site].merging(extra) { $1 } }
    func info(_ reply: [String: Any]) -> [String: Any] { reply["sitePermissions"] as? [String: Any] ?? [:] }
    func decide(_ kinds: String, _ extra: [String: Any] = [:]) -> String? { info(owner!.request("decideSitePermission", UUID(), fields(["name": kinds].merging(extra) { $1 })))["decision"] as? String }
    func set(_ kind: String, _ value: String, _ extra: [String: Any] = [:]) -> [String: Any] { owner!.request("setSitePermission", UUID(), fields(["name": kind, "value": value].merging(extra) { $1 })) }
    func read(_ extra: [String: Any] = [:]) -> [String: Any] { info(owner!.request("sitePermissions", UUID(), fields(extra))) }

    // Policy: unanswered requests ask, and anything unclear is refused.
    check(decide("camera") == "ask" && decide("microphone") == "ask" && decide("camera,microphone") == "ask" && decide("notifications") == "ask", "a site with no saved choice is asked")
    check(decide("geolocation") == "deny" && decide("camera,geolocation") == "deny", "location is always refused")
    check(decide("") == "deny" && decide("camera,bogus") == "deny" && decide("bogus") == "deny", "an empty or unknown request is refused, never treated as absent")
    check(decide("notifications,camera") == "deny", "notifications asked together with something else are refused")
    check(info(owner!.request("decideSitePermission", UUID(), ["url": "file:///etc/passwd", "name": "camera"]))["decision"] as? String == "deny"
          && info(owner!.request("decideSitePermission", UUID(), ["url": "chrome://settings", "name": "notifications"]))["decision"] as? String == "deny"
          && info(owner!.request("decideSitePermission", UUID(), ["name": "camera"]))["decision"] as? String == "deny", "a page without a web origin is refused")
    check(ChromiumSitePermissionPolicy.decision(SitePreference(), kinds: [], hasWebOrigin: true) == .deny && ChromiumSitePermissionPolicy.decision(SitePreference(), kinds: [.camera], hasWebOrigin: false) == .deny, "the policy refuses an empty request and a missing origin")

    // Choices: the origin is exact, camera and microphone block independently, and notifications keep Allow and Block.
    check(set("camera", "block")["ok"] as? Bool == true && decide("camera") == "deny" && decide("microphone") == "ask" && decide("camera,microphone") == "deny", "blocking the camera refuses camera requests, alone or with the microphone")
    check(read()["camera"] as? String == "block" && read()["origin"] as? String == "https://camera.example.com" && read()["geolocation"] as? String == "block", "the choices are read back under the page's exact origin")
    check(decide("camera", ["url": "https://camera.example.com:8443/"]) == "ask" && decide("camera", ["url": "http://camera.example.com/"]) == "ask" && decide("camera", ["url": "https://other.example.com/"]) == "ask", "another port, scheme or host keeps its own choice")
    check(decide("camera", ["url": "https://user:secret@camera.example.com/"]) == "deny", "an address with credentials is refused rather than guessed")
    _ = set("camera", "ask")
    check(decide("camera") == "ask", "Ask again lets the site request")
    check(set("notifications", "allow")["ok"] as? Bool == true && decide("notifications") == "allow", "an allowed notification request is answered at once")
    check(set("notifications", "block")["ok"] as? Bool == true && decide("notifications") == "deny", "a blocked notification request is refused")
    check(set("notifications", "ask")["ok"] as? Bool == true && decide("notifications") == "ask" && read()["notifications"] as? String == "ask", "Ask forgets the notification answer")
    check(code(set("notifications", "grant")) == "request" && code(set("camera", "allow")) == "request" && code(set("location", "allow")) == "request" && code(set("camera", "block", ["url": "about:blank"])) == "request", "an unknown answer or permission, or a page with no web origin, is refused")

    // Scope: profiles keep independent answers, private windows keep nothing on disk.
    let profile = id(owner!.request("createProfile", UUID(), ["name": "Work"]))
    _ = set("notifications", "allow")
    _ = set("camera", "block")
    _ = set("notifications", "allow", ["profile": profile.uuidString])
    check(decide("notifications", ["profile": profile.uuidString]) == "allow" && decide("camera", ["profile": profile.uuidString]) == "ask", "a profile's notification answer is its own; the Default camera block does not reach it")
    let other = id(owner!.request("createProfile", UUID(), ["name": "Home"]))
    check(decide("notifications", ["profile": other.uuidString]) == "ask", "another profile is not granted by a different profile's Allow")
    check(set("notifications", "allow", ["isPrivate": true])["ok"] as? Bool == true && decide("notifications", ["isPrivate": true]) == "allow", "a private window keeps its answers for the session")
    check(decide("camera", ["isPrivate": true]) == "ask", "a private window does not see the Default window's saved block")
    check(exists(dir.appendingPathComponent("sites.json")) && exists(dir.appendingPathComponent("profile-settings").appendingPathComponent(profile.uuidString.lowercased()).appendingPathComponent("sites.json")), "Default and profile answers are saved in their own files")
    let defaultFile = String(decoding: bytes(dir.appendingPathComponent("sites.json")) ?? Data(), as: UTF8.self)
    check(defaultFile.contains("camera.example.com"), "the Default file holds the Default window's answers")
    let privateAnswers = ((try? FileManager.default.subpathsOfDirectory(atPath: dir.path)) ?? []).filter { $0.hasSuffix("sites.json") }
    check(privateAnswers.count == 2, "a private window's answers wrote no file")

    // Persistence and cleanup.
    owner = nil
    owner = Bridge(dir)
    check(read()["camera"] as? String == "block" && decide("notifications") == "allow" && decide("notifications", ["profile": profile.uuidString]) == "allow", "saved answers are read after a restart")
    check(decide("notifications", ["isPrivate": true]) == "ask", "a private window's answers do not survive a restart")
    check(ok(owner!.request("forgetSite", UUID(), fields([:]))) && read()["camera"] as? String == "ask" && decide("notifications") == "ask", "Forget This Site clears the site's answers")
    check(ok(owner!.request("deleteProfile", UUID(), ["id": profile.uuidString])), "a profile with no window is removed")
    owner = nil
    owner = Bridge(dir)
    check(decide("notifications", ["profile": profile.uuidString]) == "ask", "a removed profile's answers are gone with it")

    // A damaged file never turns into an answer, and the original is kept.
    let damaged = root.appendingPathComponent("site-permissions-damaged", isDirectory: true)
    try? FileManager.default.createDirectory(at: damaged, withIntermediateDirectories: true)
    write("{ not json", to: damaged.appendingPathComponent("sites.json"))
    var broken: Bridge? = Bridge(damaged)
    let askedBroken = info(broken!.request("decideSitePermission", UUID(), fields(["name": "camera"])))["decision"] as? String
    check(askedBroken == "ask" && info(broken!.request("setSitePermission", UUID(), fields(["name": "camera", "value": "block"])))["camera"] as? String == "block", "an unreadable file starts clean and is replaced by the first saved choice")
    check(files(in: damaged).contains { $0 != "sites.json" && String(decoding: bytes(damaged.appendingPathComponent($0)) ?? Data(), as: UTF8.self) == "{ not json" }, "the unreadable original is kept before the first save")
    broken = nil
    owner = nil
}
