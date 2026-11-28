import Foundation

/// Quick Window's decisions for the Chromium shell, taken from the WebKit app's rules (`PeekRules`, `QuickWindowArchiveInterval`,
/// `QuickWindowHotKey`) so the native window only draws and closes. The settings are Flare's own.
struct ChromiumQuickWindow: Codable, Equatable {
    /// For a click: Option-Command-click on this link opens Quick Window.
    var opens: Bool? = nil
    /// For a window: it has gone unused for the Archive interval, so it should close and keep its page.
    var due: Bool? = nil
    /// The `QuickWindowArchiveInterval` raw value in effect.
    var archive: String
    /// The `QuickWindowHotKey` preset name in effect, or "custom" for a recorded key.
    var shortcut: String
    var shortcutTitle: String
    /// Why the global shortcut could not be registered, when it could not.
    var problem: String? = nil
    init(_ settings: AppSettings, problem: String? = nil) {
        archive = settings.quickWindowArchive.rawValue
        let key = settings.quickWindowHotKey
        shortcut = (try? JSONDecoder().decode(String.self, from: JSONEncoder().encode(key))) ?? "custom"
        shortcutTitle = key.title
        self.problem = problem
    }

    /// The click the native shell saw, as modifier names joined by "+" ("option+command").
    static func gesture(_ modifiers: String) -> PeekGesture {
        let held = Set(modifiers.split(separator: "+").map(String.init))
        return PeekGesture(shift: held.contains("shift"), command: held.contains("command"), option: held.contains("option"),
                           control: held.contains("control"), isLinkActivation: true, fromMainFrame: true, button: 1)
    }
    static func opensOnClick(_ settings: AppSettings, modifiers: String, address: String?) -> Bool {
        guard settings.optionCommandClickQuickWindow, PeekRules.requestsLittleWindow(gesture(modifiers)),
              case .success = PeekRules.evaluate(address.flatMap(URL.init(string:))) else { return false }
        return true
    }
    static func preset(_ name: String) -> QuickWindowHotKey? {
        guard !name.isEmpty, name.count <= 32, name.allSatisfy({ $0.isLetter }) else { return nil }
        return try? JSONDecoder().decode(QuickWindowHotKey.self, from: Data("\"\(name)\"".utf8))
    }
}

/// Owns the one system-wide Quick Window shortcut. It registers nothing until `apply` is given a key other than Off, and
/// `stop` releases it at quit. The registrar is the only place a real Carbon hot key is touched, so tests supply their own.
@MainActor
final class ChromiumQuickWindowHotKey {
    struct Registrar {
        /// Registers the key; the problem when it could not be.
        var register: (QuickWindowHotKey) -> String?
        var unregister: () -> Void
    }
    private let registrar: Registrar
    private(set) var current = QuickWindowHotKey.off
    private(set) var problem: String?
    init(registrar: Registrar) { self.registrar = registrar }

    func apply(_ key: QuickWindowHotKey) {
        current = key
        problem = nil
        if key == .off { registrar.unregister() } else { problem = registrar.register(key) }
    }
    func stop() {
        registrar.unregister()
        current = .off
        problem = nil
    }

    /// The real Carbon hot key (`GlobalHotKey`); `fire` runs on the main thread when it is pressed.
    static func system(fire: @escaping () -> Void) -> ChromiumQuickWindowHotKey {
        let key = GlobalHotKey(action: fire)
        return ChromiumQuickWindowHotKey(registrar: Registrar(
            register: { requested in
                key.register(requested)
                if case .unavailable(let reason) = key.status { return reason }
                return nil
            },
            unregister: { key.unregister() }))
    }
}
