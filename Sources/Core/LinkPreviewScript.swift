import Foundation

/// The page script behind link previews. It reports a hovered link's address in two ways: holding Shift over it for
/// `shiftDelay` milliseconds (any page), or hovering it for the configured dwell on a page of an enabled site (see
/// `AutoLinkSummarySites`). Loading it again with new settings reconfigures the running script instead of adding listeners.
/// The engine still checks every request: the script only decides when to ask.
enum LinkPreviewScript {
    /// Milliseconds Shift must be held over a link before Flare is asked.
    static let shiftDelay = 450

    /// How the script reaches Flare. WebKit runs it in an isolated world with a message handler; the Chromium preview runs
    /// it in the page's world and answers through CEF's message router function, captured when the script installs.
    enum Bridge: Equatable {
        case webkit
        case cefQuery(function: String)

        var lookup: String {
            switch self {
            case .webkit: return "window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.\(LinkSummaryScript.handler)"
            case .cefQuery(let function): return "window.\(function)"
            }
        }

        /// JavaScript that sends the object in variable `message`.
        func send(_ message: String) -> String {
            switch self {
            case .webkit:
                return "var active = \(lookup); if (!active) return; active.postMessage(\(message));"
            case .cefQuery:
                return "bridge({ request: JSON.stringify(\(message)), onSuccess: function () {}, onFailure: function () {} });"
            }
        }
    }

    static func source(configuration: String, bridge: Bridge = .webkit) -> String {
        """
        (function (config) {
          "use strict";
          var bridge = \(bridge.lookup);
          if (!bridge) return;
          if (window.__flareLinkSummary) { window.__flareLinkSummary.enabled = true; window.__flareLinkSummary.config = config; return; }
          var state = { enabled: true, config: config, autoCount: 0 };
          Object.defineProperty(window, "__flareLinkSummary", { value: state });
          var hovered = null, timer = null, shift = false, sent = null, autoSeen = {};
          function link(node) { while (node && node.nodeType === 1) { if (node.tagName === "A" && node.href) return node; node = node.parentElement; } return null; }
          function cancel() { if (timer) { clearTimeout(timer); timer = null; } }
          function post(target, mode) {
            var message = { url: String(target.href).slice(0, 2048), text: String(target.textContent || "").trim().slice(0, 200), mode: mode };
            \(bridge.send("message"))
          }
          function pageRule() {
            var c = state.config;
            if (!c || !c.auto || location.protocol !== "https:") return null;
            var host = location.hostname.toLowerCase();
            for (var i = 0; i < c.rules.length; i++) {
              var r = c.rules[i];
              for (var j = 0; j < r.hosts.length; j++) {
                var h = r.hosts[j];
                var hostMatches = h.charAt(0) === "." ? (host.length > h.length && host.slice(-h.length) === h) : host === h;
                if (hostMatches && location.pathname.indexOf(r.path) === 0) return r;
              }
            }
            return null;
          }
          function arm() {
            cancel();
            var target = hovered;
            if (!state.enabled || !target || !/^https?:/.test(target.href)) return;
            if (shift) {
              if (target.href === sent) return;
              timer = setTimeout(function () {
                if (!state.enabled || target !== hovered || !shift) return;
                sent = target.href;
                post(target, "shift");
              }, \(shiftDelay));
              return;
            }
            var rule = pageRule();
            if (!rule || document.hidden || state.autoCount >= state.config.max || autoSeen[target.href]) return;
            if (!rule.same && target.hostname === location.hostname) return;
            timer = setTimeout(function () {
              if (!state.enabled || target !== hovered || shift || !pageRule() || document.hidden || state.autoCount >= state.config.max) return;
              autoSeen[target.href] = true;
              state.autoCount++;
              post(target, "auto");
            }, state.config.dwell);
          }
          document.addEventListener("mouseover", function (event) { hovered = link(event.target); shift = event.shiftKey; arm(); }, true);
          document.addEventListener("keydown", function (event) { if (event.key === "Shift") { shift = true; arm(); } }, true);
          document.addEventListener("keyup", function (event) { if (event.key === "Shift") { shift = false; sent = null; arm(); } }, true);
          window.addEventListener("blur", function () { shift = false; hovered = null; cancel(); }, true);
        })(\(configuration));
        """
    }

    /// Stops a script already running in a loaded page, e.g. when previews are turned off.
    static let disable = "if (window.__flareLinkSummary) window.__flareLinkSummary.enabled = false;"
}
