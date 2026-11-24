import Foundation

// Web notifications. WebKit's public API gives an app no way to grant the Notification permission, so Flare provides
// the Notification API itself: a page-world script answers `Notification.permission` from the user's saved choice,
// sends `requestPermission()` and `new Notification()` to Flare, and Flare asks the user once per site and shows allowed
// notifications through macOS. Flare re-checks the permission for the sending frame's own origin; the page script is
// only the page's interface, never the authority.

enum NotificationPermission: String, Codable, CaseIterable {
    case allow, block

    var title: String { self == .allow ? "Allow" : "Block" }
    /// The Notification.permission value pages see.
    var webValue: String { self == .allow ? "granted" : "denied" }
}

/// One message from a page.
enum WebNotificationMessage: Equatable {
    case requestPermission
    case show(id: String, title: String, body: String, tag: String)
    case close(id: String)

    static let maxTitle = 200
    static let maxBody = 1_000
    static let maxIdentifier = 64

    static func parse(_ body: Any) -> WebNotificationMessage? {
        guard let object = body as? [String: Any], let type = object["type"] as? String else { return nil }
        func text(_ key: String, _ limit: Int) -> String {
            String(((object[key] as? String) ?? "").unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\n" }.prefix(limit).map(Character.init))
        }
        switch type {
        case "request": return .requestPermission
        case "show":
            let id = text("id", maxIdentifier)
            guard !id.isEmpty else { return nil }
            return .show(id: id, title: text("title", maxTitle), body: text("body", maxBody), tag: text("tag", maxIdentifier))
        case "close":
            let id = text("id", maxIdentifier)
            return id.isEmpty ? nil : .close(id: id)
        default: return nil
        }
    }
}

/// At most `limit` notifications per site in any `window` seconds, so a page cannot flood Notification Center.
struct WebNotificationLimiter {
    var limit = 5
    var window: TimeInterval = 10
    private var sent: [String: [Date]] = [:]

    init(limit: Int = 5, window: TimeInterval = 10) { self.limit = limit; self.window = window }

    mutating func allow(_ origin: String, at now: Date) -> Bool {
        let recent = (sent[origin] ?? []).filter { now.timeIntervalSince($0) < window }
        guard recent.count < limit else { sent[origin] = recent; return false }
        sent[origin] = recent + [now]
        return true
    }
}

enum WebNotificationScript {
    static let handler = "flareNotifications"
    static let marker = "/*flare.notifications*/"

    /// `table` maps a canonical origin to "granted" or "denied"; any other origin sees "default".
    static func update(table: [String: String], available: Bool = true) -> String {
        let json = String(decoding: (try? JSONEncoder().encode(table)) ?? Data("{}".utf8), as: UTF8.self)
        return "window.__flareNotificationPermissions && window.__flareNotificationPermissions(\(json), \(available ? "true" : "false"))"
    }

    /// `bridge` is a JavaScript expression for an object with `postMessage(message)` returning a Promise; nil uses WebKit's message handler.
    static func source(table: [String: String], available: Bool = true, bridge: String? = nil) -> String {
        let bridgeExpression = bridge ?? "window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(handler)"
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let json = String(decoding: (try? encoder.encode(table)) ?? Data("{}".utf8), as: UTF8.self)
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028").replacingOccurrences(of: "\u{2029}", with: "\\u2029")
        return """
        \(marker)
        (function () {
          "use strict";
          var bridge = \(bridgeExpression);
          if (!bridge || !/^https?:$/.test(location.protocol) || typeof EventTarget !== "function") return;
          var table = \(json);
          var origin = String(location.origin);
          var state = \(available ? "true" : "false") ? (Object.prototype.hasOwnProperty.call(table, origin) ? table[origin] : "default") : "denied";
          Object.defineProperty(window, "__flareNotificationPermissions", { value: function(next, available) {
            permissionRevision++;
            state = available ? (Object.prototype.hasOwnProperty.call(next, origin) ? next[origin] : "default") : "denied";
          } });
          var live = {};
          var permissionRevision = 0;
          var counter = 0;
          function fire(target, type) {
            var event = new Event(type);
            var handler = target["on" + type];
            if (typeof handler === "function") { try { handler.call(target, event); } catch (e) { setTimeout(function () { throw e; }); } }
            target.dispatchEvent(event);
          }
          class Notification extends EventTarget {
            constructor(title, options) {
              super();
              if (arguments.length < 1) throw new TypeError("Failed to construct 'Notification': 1 argument required.");
              options = options || {};
              this.title = String(title);
              this.body = options.body == null ? "" : String(options.body);
              this.tag = options.tag == null ? "" : String(options.tag);
              this.icon = options.icon == null ? "" : String(options.icon);
              this.data = options.data === undefined ? null : options.data;
              this.onclick = null; this.onshow = null; this.onclose = null; this.onerror = null;
              var self = this;
              var id = String(Date.now()) + "-" + String(++counter);
              Object.defineProperty(this, "__flareID", { value: id });
              if (state !== "granted") { setTimeout(function () { fire(self, "error"); }, 0); return; }
              live[id] = this;
              bridge.postMessage({ type: "show", id: id, title: this.title, body: this.body, tag: this.tag }).then(
                function () { fire(self, "show"); }, function () { delete live[id]; fire(self, "error"); });
            }
            close() {
              var id = this.__flareID;
              if (!live[id]) return;
              delete live[id];
              bridge.postMessage({ type: "close", id: id }).catch(function () {});
              fire(this, "close");
            }
            static get permission() { return state; }
            static get maxActions() { return 0; }
            static requestPermission(callback) {
              var revision = permissionRevision;
              var answer = state !== "default" ? Promise.resolve(state) : bridge.postMessage({ type: "request" }).then(
                function (value) { if (revision === permissionRevision && (value === "granted" || value === "denied")) state = value; return state; },
                function () { return state; });
              if (typeof callback === "function") answer.then(function (value) { callback(value); });
              return answer;
            }
          }
          Object.defineProperty(window, "Notification", { value: Notification, writable: true, configurable: true });
          Object.defineProperty(window, "__flareNotificationEvent", { value: function (id, type) {
            var target = live[id];
            if (!target) return false;
            if (type === "close") delete live[id];
            fire(target, type);
            return true;
          } });
        })();
        """
    }
}
