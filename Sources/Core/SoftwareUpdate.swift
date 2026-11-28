import CryptoKit
import Foundation

// Software updates without a server of Flare's own. The website's `downloads/release.json` is the feed and names the
// release ZIP (on the website, or attached to a GitHub release of the website's repository). A release is trusted only
// when its Ed25519 signature verifies against the public key built into this app; the private key stays on the
// maintainer's Mac. Pure logic only: fetching and installing live in `App/Services/SoftwareUpdater.swift`.

/// What `release.json` says about the current build. Unknown fields are ignored.
struct UpdateManifest: Codable, Equatable {
    var version: String
    var minimumMacOS: String
    var sizeBytes: Int
    var sha256: String
    /// The ZIP: a path relative to the website root, or an https address on an allowed release host.
    var url: String
    var buildDate: String?
    /// Base64 Ed25519 signature over `SoftwareUpdate.signedMessage(for:)`.
    var signature: String?
}

enum SoftwareUpdate {
    static let defaultFeed = URL(string: "https://flare-browser.github.io/downloads/release.json")!
    static let website = URL(string: "https://flare-browser.github.io/")!
    /// Release ZIPs may also come from GitHub releases of the website's repository (GitHub Pages can't hold large files).
    static let releaseHost = "github.com"
    static let releasePath = "/flare-browser/flare/releases/download/"
    /// Raw Ed25519 public key. Its private half is `~/.config/flare/update-signing-key.pem` on the maintainer's Mac.
    static let publicKey = "ZgGeQRzv1thAlveczvKy5HfL0A8JSVLGWvFfrzvnkS0="
    /// ZIPs larger than this are refused: the feed's stated size before downloading (it is not signed, so only a first
    /// check), and the downloaded file itself before it is checksummed or unpacked.
    static let maxArchiveBytes = 600 * 1024 * 1024

    /// `FLARE_UPDATE_FEED` points a development build at a local feed.
    static var feed: URL {
        if let override = ProcessInfo.processInfo.environment["FLARE_UPDATE_FEED"], let url = URL(string: override),
           url.scheme == "https" || url.host == "127.0.0.1" || url.host == "localhost" { return url }
        return defaultFeed
    }

    /// The exact bytes the release signature covers: a fixed prefix, then version, archive address and checksum.
    static func signedMessage(for manifest: UpdateManifest) -> Data {
        Data("flare-update-v1\n\(manifest.version)\n\(manifest.url)\n\(manifest.sha256.lowercased())\n".utf8)
    }

    static func hasValidSignature(_ manifest: UpdateManifest, publicKey: String = publicKey) -> Bool {
        guard let signature = manifest.signature.flatMap({ Data(base64Encoded: $0) }),
              let raw = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
        return key.isValidSignature(signature, for: signedMessage(for: manifest))
    }

    /// Dotted numeric versions: "1.10.0" is newer than "1.9.3". Missing parts count as zero; anything else is unreadable.
    static func compare(_ a: String, _ b: String) -> ComparisonResult? {
        func parts(_ text: String) -> [Int]? {
            let pieces = text.split(separator: ".", omittingEmptySubsequences: false)
            guard !pieces.isEmpty, pieces.count <= 4 else { return nil }
            let numbers = pieces.compactMap { $0.allSatisfy(\.isNumber) && !$0.isEmpty ? Int($0) : nil }
            return numbers.count == pieces.count ? numbers : nil
        }
        guard var x = parts(a), var y = parts(b) else { return nil }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        for (l, r) in zip(x, y) where l != r { return l < r ? .orderedAscending : .orderedDescending }
        return .orderedSame
    }

    enum Decision: Equatable {
        case upToDate
        /// A newer, signed release this Mac can run, with the absolute ZIP address.
        case available(UpdateManifest, archive: URL)
        /// Newer, but this macOS is too old for it.
        case needsNewerMacOS(String)
        /// The feed answered with something Flare won't install (unsigned, tampered, or pointing elsewhere).
        case untrusted(String)
    }

    /// Where a manifest's ZIP lives, or nil when it points anywhere but Flare's website or its release downloads.
    static func archiveURL(_ path: String, feed: URL) -> URL? {
        guard !path.contains("..") else { return nil }
        // The feed is `<site>/downloads/release.json`; relative paths are relative to `<site>/`, as install.sh reads them.
        let site = feed.deletingLastPathComponent().deletingLastPathComponent()
        guard let url = URL(string: path, relativeTo: site)?.absoluteURL else { return nil }
        if url.scheme == feed.scheme, url.host == feed.host, url.port == feed.port { return url }
        if url.scheme == "https", url.host == releaseHost, url.port == nil, url.path.hasPrefix(releasePath) { return url }
        return nil
    }

    static func decide(_ manifest: UpdateManifest, feed: URL, currentVersion: String,
                       systemVersion: OperatingSystemVersion = ProcessInfo.processInfo.operatingSystemVersion,
                       publicKey: String = publicKey) -> Decision {
        guard let order = compare(manifest.version, currentVersion) else { return .untrusted("The release has an unreadable version.") }
        guard order == .orderedDescending else { return .upToDate }
        guard hasValidSignature(manifest, publicKey: publicKey) else {
            return .untrusted("The release isn't signed with Flare's release key, so it wasn't installed.")
        }
        guard manifest.sha256.count == 64, manifest.sha256.allSatisfy(\.isHexDigit) else { return .untrusted("The release has no valid checksum.") }
        guard manifest.sizeBytes > 0, manifest.sizeBytes <= maxArchiveBytes else { return .untrusted("The release size is out of range.") }
        guard let archive = archiveURL(manifest.url, feed: feed) else { return .untrusted("The release points outside Flare's website.") }
        let system = "\(systemVersion.majorVersion).\(systemVersion.minorVersion).\(systemVersion.patchVersion)"
        if let needed = compare(manifest.minimumMacOS, system), needed == .orderedDescending {
            return .needsNewerMacOS(manifest.minimumMacOS)
        }
        return .available(manifest, archive: archive)
    }

    static func sha256Hex(of file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Why the running copy can't replace itself, or nil when it can.
    static func installProblem(bundle: URL, fileManager: FileManager = .default) -> String? {
        if bundle.path.contains("/AppTranslocation/") {
            return "Move Flare to your Applications folder and open it from there, then check again."
        }
        guard bundle.pathExtension == "app" else { return "This copy of Flare isn't an app bundle." }
        let parent = bundle.deletingLastPathComponent().path
        guard fileManager.isWritableFile(atPath: parent), fileManager.isWritableFile(atPath: bundle.path) else {
            return "Flare can't write to \((parent as NSString).abbreviatingWithTildeInPath). Download the new version from the website instead."
        }
        return nil
    }

    /// A small shell script that waits for Flare to quit, swaps the bundle (restoring the old one if the copy fails),
    /// and reopens it. Arguments: the running process id, the verified new bundle, the installed bundle, "open" or "".
    static let replaceScript = """
    #!/bin/sh
    set -u
    pid="$1"; new="$2"; target="$3"; reopen="${4:-}"
    i=0
    while kill -0 "$pid" 2>/dev/null; do
      i=$((i + 1)); [ "$i" -gt 600 ] && exit 1
      sleep 0.1
    done
    old="$target.updating-$$"
    mv "$target" "$old" || exit 1
    if ditto "$new" "$target"; then
      rm -rf "$old"
    else
      rm -rf "$target"; mv "$old" "$target"; exit 1
    fi
    xattr -dr com.apple.quarantine "$target" 2>/dev/null
    [ "$reopen" = open ] && open "$target"
    exit 0
    """
}
