import AppKit
import UserNotifications

// Web notifications in the Chromium app, presented by Flare: the shared Notification API script (`WebNotificationScript`)
// replaces `window.Notification` in the main frame, and its requests reach Flare through a DevTools binding. Native code
// decides permission with the site-permission owner (the same Allow/Block/Ask answer as every other request) and only
// then calls this presenter, which applies the five-per-ten-seconds limit per site, shows the notification, and routes a
// click back to the sending page. Service-worker notifications still use Chrome's own delivery.

enum ChromiumNotificationShim {
    static let binding = "flareNotifyBinding"

    /// The page-side bridge: sends `{id, message}` JSON through the binding and resolves the promise when native code replies
    /// through `__flareNotifyReply`. Absent (nil) in subframes and where the binding does not exist.
    static var bridge: String {
        """
        (function () {
          if (window !== window.top) return null;
          var send = window.\(binding);
          if (typeof send !== "function") return null;
          var pending = {}, next = 0;
          Object.defineProperty(window, "__flareNotifyReply", { value: function (id, ok, value) {
            var entry = pending[id];
            if (!entry) return;
            delete pending[id];
            if (ok) entry.resolve(value); else entry.reject(new Error("Notification request refused"));
          } });
          return { postMessage: function (message) {
            return new Promise(function (resolve, reject) {
              var id = ++next;
              pending[id] = { resolve: resolve, reject: reject };
              try { send(JSON.stringify({ id: id, message: message })); } catch (error) { delete pending[id]; reject(error); }
            });
          } };
        })()
        """
    }

    /// Registered once per page, at document start, in the page's own world.
    static var source: String { WebNotificationScript.source(table: [:], available: true, bridge: bridge) }

    /// The Notification.permission the page should see for its own origin: "granted", "denied" or "default".
    static func update(origin: String, decision: String) -> String {
        let value: String
        switch decision {
        case "allow": value = "granted"
        case "deny": value = "denied"
        default: return WebNotificationScript.update(table: [:])
        }
        return WebNotificationScript.update(table: [origin: value])
    }
}

/// One binding call: the page's request number and its parsed message. Anything malformed is dropped.
struct ChromiumNotificationEnvelope: Equatable {
    static let maxPayload = 16 * 1024
    var id: Int
    var message: WebNotificationMessage

    static func parse(_ payload: String) -> ChromiumNotificationEnvelope? {
        guard payload.utf8.count <= maxPayload, let data = payload.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let id = (object["id"] as? NSNumber)?.intValue, id > 0,
              let body = object["message"], let message = WebNotificationMessage.parse(body) else { return nil }
        return ChromiumNotificationEnvelope(id: id, message: message)
    }

    /// 1 request, 2 show, 3 close (the values native code switches on).
    var kind: Int32 {
        switch message {
        case .requestPermission: return 1
        case .show: return 2
        case .close: return 3
        }
    }
}

@MainActor
final class ChromiumNotificationPresenter: NSObject, UNUserNotificationCenterDelegate {
    static let shared = ChromiumNotificationPresenter()

    struct Record: Equatable { var origin: String; var browser: Int; var id: String; var title: String; var body: String; var tag: String }

    /// Test switch (`--flare-test-notifications`): notifications are recorded and never posted to the system.
    var recording = false
    private(set) var recorded: [Record] = []
    private var limiter = WebNotificationLimiter()
    private var authorized: Bool?
    /// The system identifier each shown notification went out under, by origin, page and the page's own id: a tagged one is
    /// filed under its tag, so `close()` (which names only the id) finds it here.
    private var postedIdentifiers: [String: String] = [:]
    var clicked: ((Int, String) -> Void)?

    static var canNotify: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    /// The system identifier: one notification per tag, so a site's update replaces its earlier one.
    static func identifier(origin: String, browser: Int, id: String, tag: String) -> String {
        "\(origin)|\(tag.isEmpty ? "\(browser)-\(id)" : tag)"
    }

    enum Outcome: Equatable { case shown, limited, unavailable }

    /// The caller has already confirmed the site's saved answer is Allow.
    func show(origin: String, browser: Int, id: String, title: String, body: String, tag: String, now: Date = Date()) -> Outcome {
        guard limiter.allow(origin, at: now) else { return .limited }
        if recording {
            recorded.append(Record(origin: origin, browser: browser, id: id, title: title, body: body, tag: tag))
            fputs("Flare: notification recorded \(origin) \(title)\n", stderr)
            return .shown
        }
        guard Self.canNotify else { return .unavailable }
        if postedIdentifiers.count >= 1000 { postedIdentifiers.removeAll() }
        postedIdentifiers["\(origin)|\(browser)|\(id)"] = Self.identifier(origin: origin, browser: browser, id: id, tag: tag)
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        let post = {
            let content = UNMutableNotificationContent()
            content.title = title
            content.subtitle = URL(string: origin)?.host ?? origin
            content.body = body
            content.userInfo = ["flareBrowser": browser, "flareNotification": id]
            center.add(UNNotificationRequest(identifier: Self.identifier(origin: origin, browser: browser, id: id, tag: tag), content: content, trigger: nil))
        }
        if authorized == true { post(); return .shown }
        // Asked again each time (a change in System Settings takes effect), but a refusal already known is reported as one.
        let refused = authorized == false
        center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self.authorized = granted
                    if granted { post() }
                }
            }
        }
        return refused ? .unavailable : .shown
    }

    func withdraw(origin: String, browser: Int, id: String, tag: String) {
        recorded.removeAll { $0.origin == origin && $0.browser == browser && $0.id == id }
        guard !recording, Self.canNotify else { return }
        let posted = postedIdentifiers.removeValue(forKey: "\(origin)|\(browser)|\(id)")
        let identifier = posted ?? Self.identifier(origin: origin, browser: browser, id: id, tag: tag)
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let browser = (info["flareBrowser"] as? NSNumber)?.intValue, id = info["flareNotification"] as? String
        DispatchQueue.main.async {
            MainActor.assumeIsolated {
                NSApp.activate(ignoringOtherApps: true)
                if let browser, let id { self.clicked?(browser, id) }
            }
            completionHandler()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }
}

// MARK: C entry points for the native shell (main thread only)

private func notificationText(_ text: UnsafePointer<CChar>?) -> String? { text.map { String(cString: $0) } }

/// 0 invalid, 1 request, 2 show, 3 close; `id` receives the page's request number.
@_cdecl("FlareNotificationInspect")
public func flareNotificationInspect(_ payload: UnsafePointer<CChar>?, _ id: UnsafeMutablePointer<Int64>?) -> Int32 {
    guard let text = notificationText(payload), let envelope = ChromiumNotificationEnvelope.parse(text) else { return 0 }
    id?.pointee = Int64(envelope.id)
    return envelope.kind
}

/// Shows a notification the site's saved Allow already covers. 0 shown, 1 limited, 2 refused.
@_cdecl("FlareNotificationShow")
public func flareNotificationShow(_ payload: UnsafePointer<CChar>?, _ origin: UnsafePointer<CChar>?, _ browser: Int32) -> Int32 {
    guard Thread.isMainThread, let text = notificationText(payload), let origin = notificationText(origin),
          let envelope = ChromiumNotificationEnvelope.parse(text), case .show(let id, let title, let body, let tag) = envelope.message else { return 2 }
    switch MainActor.assumeIsolated({ ChromiumNotificationPresenter.shared.show(origin: origin, browser: Int(browser), id: id, title: title, body: body, tag: tag) }) {
    case .shown: return 0
    case .limited: return 1
    case .unavailable: return 2
    }
}

@_cdecl("FlareNotificationClose")
public func flareNotificationClose(_ payload: UnsafePointer<CChar>?, _ origin: UnsafePointer<CChar>?, _ browser: Int32) {
    guard Thread.isMainThread, let text = notificationText(payload), let origin = notificationText(origin),
          let envelope = ChromiumNotificationEnvelope.parse(text), case .close(let id) = envelope.message else { return }
    MainActor.assumeIsolated { ChromiumNotificationPresenter.shared.withdraw(origin: origin, browser: Int(browser), id: id, tag: "") }
}

/// The script every page registers at document start (free with FlareLayoutFreeString).
@_cdecl("FlareNotificationShimSource")
public func flareNotificationShimSource() -> UnsafeMutablePointer<CChar>? { strdup(ChromiumNotificationShim.source) }

/// The script that tells a page its own origin's permission; `decision` is allow, deny or ask (free with FlareLayoutFreeString).
@_cdecl("FlareNotificationPermissionScript")
public func flareNotificationPermissionScript(_ origin: UnsafePointer<CChar>?, _ decision: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard let origin = notificationText(origin), let decision = notificationText(decision) else { return nil }
    return strdup(ChromiumNotificationShim.update(origin: origin, decision: decision))
}

public typealias FlareNotificationClickCallback = @convention(c) (Int32, UnsafePointer<CChar>?) -> Void

@_cdecl("FlareNotificationConfigure")
public func flareNotificationConfigure(_ recording: Bool, _ click: FlareNotificationClickCallback?) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated {
        ChromiumNotificationPresenter.shared.recording = recording
        ChromiumNotificationPresenter.shared.clicked = click.map { callback in { browser, id in id.withCString { callback(Int32(browser), $0) } } }
        if !recording, ChromiumNotificationPresenter.canNotify { UNUserNotificationCenter.current().delegate = ChromiumNotificationPresenter.shared }
    }
}

/// Test hook: the notifications recorded so far, as a JSON array (free with FlareLayoutFreeString).
@_cdecl("FlareNotificationRecorded")
public func flareNotificationRecorded() -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread else { return nil }
    let rows = MainActor.assumeIsolated { ChromiumNotificationPresenter.shared.recorded }.map {
        ["origin": $0.origin, "browser": $0.browser, "id": $0.id, "title": $0.title, "body": $0.body, "tag": $0.tag] as [String: Any]
    }
    let data = (try? JSONSerialization.data(withJSONObject: rows)) ?? Data("[]".utf8)
    return strdup(String(decoding: data, as: UTF8.self))
}
