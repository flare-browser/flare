import AppKit

/// Flare ▸ Check for Updates…. Talks only to the feed in `SoftwareUpdate.feed`, with an ephemeral session (no cookies,
/// no cache) and nothing about the person in the request. Files this app downloads carry no quarantine flag, so an
/// update opens without the Gatekeeper prompt a browser download gets; the Ed25519 signature, the ZIP's checksum and the
/// bundle's code signature are what it trusts instead.
@MainActor
final class SoftwareUpdater {
    static let shared = SoftwareUpdater()
    private var busy = false
    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 30
        return URLSession(configuration: configuration)
    }()
    private var currentVersion: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    func check(interactive: Bool) {
        guard !busy else { return }
        busy = true
        let feed = SoftwareUpdate.feed
        Task {
            let decision: SoftwareUpdate.Decision
            do {
                let (data, response) = try await session.data(from: feed)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                decision = SoftwareUpdate.decide(try JSONDecoder().decode(UpdateManifest.self, from: data), feed: feed, currentVersion: currentVersion)
            } catch {
                busy = false
                if interactive { show("Couldn’t check for updates", "Flare couldn’t reach \(feed.host ?? "the website"). Check your connection and try again.") }
                return
            }
            busy = false
            switch decision {
            case .upToDate:
                if interactive { show("You’re up to date", "Flare \(currentVersion) is the latest version.") }
            case .needsNewerMacOS(let minimum):
                if interactive { show("A new version needs macOS \(minimum)", "Update macOS to install it. This version keeps working.") }
            case .untrusted(let reason):
                if interactive { show("Update not installed", reason) }
            case .available(let manifest, let archive):
                offer(manifest, archive: archive)
            }
        }
    }

    private func offer(_ manifest: UpdateManifest, archive: URL) {
        let alert = NSAlert()
        alert.messageText = "Flare \(manifest.version) is available"
        let size = ByteCountFormatter.string(fromByteCount: Int64(manifest.sizeBytes), countStyle: .file)
        alert.informativeText = "You have \(currentVersion). The update is \(size). Flare restarts to finish, and your tabs and Spaces come back as they were."
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "What’s New")
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn: install(manifest, archive: archive)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(SoftwareUpdate.website.appendingPathComponent("changes/"))
        default: break
        }
    }

    private struct UpdateError: Error { let message: String; init(_ message: String) { self.message = message } }

    private func install(_ manifest: UpdateManifest, archive: URL) {
        let bundle = Bundle.main.bundleURL
        if let problem = SoftwareUpdate.installProblem(bundle: bundle) { failed(problem); return }
        busy = true
        Task {
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("flare-update-\(UUID().uuidString)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let (downloaded, response) = try await session.download(from: archive)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw UpdateError("The download didn’t finish.") }
                let zip = work.appendingPathComponent("update.zip")
                try FileManager.default.moveItem(at: downloaded, to: zip)
                let bytes = (try? FileManager.default.attributesOfItem(atPath: zip.path)[.size] as? NSNumber)?.intValue ?? Int.max
                guard bytes <= SoftwareUpdate.maxArchiveBytes else { throw UpdateError("The download is larger than any Flare release, so it wasn’t installed.") }
                guard try SoftwareUpdate.sha256Hex(of: zip) == manifest.sha256.lowercased() else {
                    throw UpdateError("The download doesn’t match its signed checksum, so it wasn’t installed.")
                }
                let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
                try await run("/usr/bin/ditto", ["-x", "-k", zip.path, unpacked.path], failure: "The download couldn’t be unpacked.")
                guard let app = try FileManager.default.contentsOfDirectory(at: unpacked, includingPropertiesForKeys: nil)
                    .first(where: { $0.pathExtension == "app" }) else { throw UpdateError("The download has no app inside.") }
                try await run("/usr/bin/codesign", ["--verify", "--deep", "--strict", app.path], failure: "The downloaded app didn’t pass its signature check.")
                guard Bundle(url: app)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
                    throw UpdateError("The download is a different app, so it wasn’t installed.")
                }
                let script = work.appendingPathComponent("replace.sh")
                try SoftwareUpdate.replaceScript.write(to: script, atomically: true, encoding: .utf8)
                let helper = Process()
                helper.executableURL = URL(fileURLWithPath: "/bin/sh")
                helper.arguments = [script.path, String(ProcessInfo.processInfo.processIdentifier), app.path, bundle.path, "open"]
                try helper.run()
                busy = false
                // Flare's own quit saves the window session first; if quitting is cancelled, the helper gives up after a minute.
                NSApp.terminate(nil)
            } catch {
                try? FileManager.default.removeItem(at: work)
                failed((error as? UpdateError)?.message ?? "The update couldn’t be installed (\(error.localizedDescription)).")
            }
        }
    }

    private func run(_ tool: String, _ arguments: [String], failure: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: tool)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { finished in
                finished.terminationStatus == 0 ? continuation.resume() : continuation.resume(throwing: UpdateError(failure))
            }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
    }

    private func failed(_ message: String) {
        busy = false
        let alert = NSAlert()
        alert.messageText = "Update not installed"
        alert.informativeText = message
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Open Website")
        if alert.runModal() == .alertSecondButtonReturn { NSWorkspace.shared.open(SoftwareUpdate.website) }
    }

    private func show(_ title: String, _ message: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}

/// Flare ▸ Check for Updates… (engine.mm).
@_cdecl("FlareLayoutCheckForUpdates")
public func FlareLayoutCheckForUpdates() {
    MainActor.assumeIsolated { SoftwareUpdater.shared.check(interactive: true) }
}
