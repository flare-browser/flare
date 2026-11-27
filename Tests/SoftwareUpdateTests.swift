import CryptoKit
import Foundation

func runSoftwareUpdateTests(root: URL) {
    check(SoftwareUpdate.compare("1.10.0", "1.9.3") == .orderedDescending, "update versions compare numerically")
    check(SoftwareUpdate.compare("1.0", "1.0.0") == .orderedSame, "missing version parts count as zero")
    check(SoftwareUpdate.compare("1.1.0-beta", "1.0.0") == nil && SoftwareUpdate.compare("", "1") == nil, "unreadable versions are refused")

    let key = Curve25519.Signing.PrivateKey()
    let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
    let feed = URL(string: "https://flare-browser.github.io/flare/downloads/release.json")!
    func manifest(_ version: String = "1.1.0", url: String = "downloads/Flare-1.1.0-macOS-arm64.zip", minimum: String = "13.0") -> UpdateManifest {
        UpdateManifest(version: version, minimumMacOS: minimum, sizeBytes: 200_000_000, sha256: String(repeating: "ab", count: 32),
                       url: url, buildDate: nil, signature: nil)
    }
    func signed(_ m: UpdateManifest) -> UpdateManifest {
        var m = m
        m.signature = (try? key.signature(for: SoftwareUpdate.signedMessage(for: m)))?.base64EncodedString()
        return m
    }
    let mac = OperatingSystemVersion(majorVersion: 14, minorVersion: 0, patchVersion: 0)
    func decide(_ m: UpdateManifest, current: String = "1.0.0") -> SoftwareUpdate.Decision {
        SoftwareUpdate.decide(m, feed: feed, currentVersion: current, systemVersion: mac, publicKey: publicKey)
    }
    let good = signed(manifest())
    check(decide(good) == .available(good, archive: URL(string: "https://flare-browser.github.io/flare/downloads/Flare-1.1.0-macOS-arm64.zip")!),
          "a newer signed release resolves its ZIP from the website root")
    let release = signed(manifest(url: "https://github.com/flare-browser/flare/releases/download/v1.1.0/Flare-1.1.0-macOS-arm64.zip"))
    if case .available = decide(release) {} else { check(false, "a signed release may come from the website repository's GitHub releases") }
    check(decide(good, current: "1.1.0") == .upToDate && decide(good, current: "2.0.0") == .upToDate, "same or older release is up to date")
    if case .untrusted = decide(manifest()) {} else { check(false, "an unsigned release is refused") }
    var tampered = good; tampered.sha256 = String(repeating: "cd", count: 32)
    if case .untrusted = decide(tampered) {} else { check(false, "a changed checksum breaks the signature") }
    var renumbered = good; renumbered.version = "9.0.0"
    if case .untrusted = decide(renumbered) {} else { check(false, "a changed version breaks the signature") }
    for address in ["https://evil.example/Flare.zip", "https://github.com/someone/else/releases/download/v1/Flare.zip", "../../x.zip",
                    "http://github.com/flare-browser/flare/releases/download/v1/Flare.zip"] {
        if case .untrusted = decide(signed(manifest(url: address))) {} else { check(false, "a signed release can't point to \(address)") }
    }
    check(decide(signed(manifest(minimum: "15.0"))) == .needsNewerMacOS("15.0"), "a release for a newer macOS isn't offered for install")
    if case .untrusted = SoftwareUpdate.decide(good, feed: feed, currentVersion: "1.0.0", systemVersion: mac) {} else {
        check(false, "a release signed by another key is refused by the built-in key")
    }
    let json = #"{"version":"1.1.0","minimumMacOS":"13.0","sizeBytes":5,"sha256":"aa","url":"x.zip","extra":true}"#
    check((try? JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8)))?.version == "1.1.0", "the manifest ignores unknown fields")

    let file = root.appendingPathComponent("update-hash.bin")
    try? Data("abc".utf8).write(to: file)
    check((try? SoftwareUpdate.sha256Hex(of: file)) == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", "ZIP checksum is SHA-256")
    check(SoftwareUpdate.installProblem(bundle: URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/Flare.app")) != nil,
          "a translocated copy asks to be moved to Applications")

    // The replace script swaps the bundle once the given process has exited.
    let apps = root.appendingPathComponent("update-apps", isDirectory: true)
    let installed = apps.appendingPathComponent("Flare.app", isDirectory: true)
    let fresh = root.appendingPathComponent("update-new/Flare.app", isDirectory: true)
    for (dir, text) in [(installed, "old"), (fresh, "new")] {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? Data(text.utf8).write(to: dir.appendingPathComponent("marker"))
    }
    check(SoftwareUpdate.installProblem(bundle: installed) == nil, "a writable bundle can update itself")
    let script = root.appendingPathComponent("replace.sh")
    try? SoftwareUpdate.replaceScript.write(to: script, atomically: true, encoding: .utf8)
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = [script.path, "999999", fresh.path, installed.path, ""]
    try? process.run()
    process.waitUntilExit()
    check(process.terminationStatus == 0, "the replace script finishes")
    check((try? String(contentsOf: installed.appendingPathComponent("marker"), encoding: .utf8)) == "new", "the installed bundle is replaced")
    check((try? FileManager.default.contentsOfDirectory(atPath: apps.path)) == ["Flare.app"], "no backup copy is left behind")
}
