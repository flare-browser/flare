import Foundation

@MainActor
func runSitePreferencesTests(root: URL) {
    check(PageAddress.label(URL(string: "https://user:pass@example.com:8443/path?q=1"), full: false) == "example.com:8443", "compact address keeps port and omits credentials/path")
    check(PageAddress.label(URL(string: "https://user:pass@example.com/path?q=1"), full: true) == "https://example.com/path?q=1", "full address removes credentials and preserves URL query")
    check(PageAddress.label(nil, full: false) == "Search or enter address", "blank address label")
    let directory = freshDirectory(root, "sites")
    let model = SitePreferencesModel(store: DocumentStore(directory: directory))
    let a = URL(string: "https://example.com/a")!
    let b = URL(string: "https://example.com/b")!
    check(model.values(for: a) == SitePreference(), "new sites use defaults")
    check(!model.update(for: URL(string: "file:///tmp/a")) { $0.zoom = 2 }, "local pages cannot acquire web site settings")
    check(model.update(for: a) { $0.camera = .block; $0.automaticPiP = true; $0.zoom = 1.5; $0.javaScriptEnabled = false }, "site settings save")
    check(model.values(for: b) == model.values(for: a), "settings apply to exact origin across paths")
    for url in ["http://example.com/a", "https://example.com:8443/a", "https://other.example.com/a"] {
        check(model.values(for: URL(string: url)) == SitePreference(), "site preference origin isolation: \(url)")
    }
    let restored = SitePreferencesModel(store: DocumentStore(directory: directory))
    check(restored.values(for: b) == model.values(for: a), "site settings survive relaunch")
    let decode = { (json: String) in try? JSONDecoder().decode(SitePreference.self, from: Data(json.utf8)) }
    check(decode(#"{"camera":"ask","microphone":"ask","automaticPiP":false}"#)?.automaticPiP == nil, "a legacy default-off PiP value follows the app setting")
    check(decode(#"{"camera":"ask","microphone":"ask","automaticPiP":true}"#)?.automaticPiP == true, "a legacy PiP opt-in is kept")
    var blocked = SitePreference(); blocked.automaticPiP = false
    check(decode(String(decoding: try! JSONEncoder().encode(blocked), as: UTF8.self))?.automaticPiP == false, "an explicit PiP opt-out survives a save")
    check(decode("{}") == SitePreference(), "a site entry without fields uses defaults")
    check(restored.values(for: a).capturePermission(camera: true, microphone: false) == .block, "camera block denies camera")
    check(restored.values(for: a).capturePermission(camera: false, microphone: true) == .ask, "camera block does not deny microphone")
    check(restored.values(for: a).capturePermission(camera: true, microphone: true) == .block, "combined capture blocked if either device blocked")
    restored.reset(for: a)
    check(SitePreferencesModel(store: DocumentStore(directory: directory)).values(for: a) == SitePreference(), "reset removes persisted override")
    var bad = SitePreferencesDocument()
    var value = SitePreference(); value.zoom = 100
    bad.sites["https://example.com"] = value
    bad.sites["https://EXAMPLE.com/path"] = value
    check(bad.sanitized().sites.count == 1 && bad.sanitized().sites["https://example.com"]?.zoom == 3, "document rejects noncanonical identities and bounds zoom")
    let damagedDirectory = freshDirectory(root, "sites-damaged")
    let file = damagedDirectory.appendingPathComponent("sites.json")
    let original = Data("{broken".utf8); try! original.write(to: file)
    let damaged = SitePreferencesModel(store: DocumentStore(directory: damagedDirectory))
    check(damaged.error != nil && bytes(file) == original, "unreadable settings reported without write")
    check(damaged.update(for: a) { $0.microphone = .block }, "editing damaged settings preserves original before save")
    check(files(in: damagedDirectory).contains { $0 != "sites.json" && bytes(damagedDirectory.appendingPathComponent($0)) == original }, "damaged site file kept byte for byte")
    let failedDirectory = freshDirectory(root, "sites-failed")
    let failed = SitePreferencesModel(store: DocumentStore(directory: failedDirectory))
    try! FileManager.default.removeItem(at: failedDirectory)
    try! Data("obstruction".utf8).write(to: failedDirectory)
    check(!failed.update(for: a) { $0.camera = .block }, "failed site save is reported")
    check(failed.error != nil && failed.values(for: a) == SitePreference(), "failed site save leaves memory unchanged")
}
