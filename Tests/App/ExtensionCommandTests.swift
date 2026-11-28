import AppKit
import Foundation

// Windowless. Extension commands: the engine's JSON, Chrome's keystroke notation, the refusals Flare makes
// before asking the engine, the command bar's entries and the shortcuts window's model. The engine is a fixture; nothing
// here loads an extension, opens Chromium or presses a key.

private let alpha = String(repeating: "a", count: 31) + "b"
private let beta = String(repeating: "c", count: 32)

private func engineList(_ commands: [ChromiumExtensionCommand]) -> [[String: Any]] {
    commands.map { ["id": $0.id, "extName": $0.extName, "command": $0.command, "description": $0.description, "shortcut": $0.shortcut, "active": $0.active, "global": $0.global] }
}

/// A fake of the native hook. `@convention(c)` cannot capture, so its state is global.
nonisolated(unsafe) private var hookList = "[]"
nonisolated(unsafe) private var hookSets: [[String]] = []
nonisolated(unsafe) private var hookAccepts = true
private let fakeHook: FlareExtensionCommandCallback = { operation, id, command, keystroke in
    guard let operation else { return nil }
    switch String(cString: operation) {
    case "list": return strdup(hookList)
    case "set":
        hookSets.append([id.map { String(cString: $0) } ?? "", command.map { String(cString: $0) } ?? "", keystroke.map { String(cString: $0) } ?? ""])
        return strdup(hookAccepts ? "1" : "0")
    default: return nil
    }
}

func runExtensionCommandTests(ask: (String, [String: Any]) -> [String: Any]) {
    // JSON as the engine writes it.
    let wire = """
    [{"id":"\(alpha)","extName":"Flare Smoke","command":"_execute_action","description":"","shortcut":"","active":false,"global":false},
     {"id":"\(alpha)","extName":"Flare Smoke","command":"toggle-feature","description":"Toggle the feature","shortcut":"Ctrl+Shift+Y","active":true,"global":false},
     {"id":"\(beta)","extName":"Page Notes","command":"_execute_browser_action","description":"","shortcut":"Command+Shift+K","active":true,"global":true}]
    """
    let decoded = (try? JSONDecoder().decode([ChromiumExtensionCommand].self, from: Data(wire.utf8))) ?? []
    check(decoded.count == 3 && decoded[1].command == "toggle-feature" && decoded[1].shortcut == "Ctrl+Shift+Y" && decoded[1].active && !decoded[1].global && decoded[2].global,
          "the engine's command list decodes with every field")
    let sparse = (try? JSONDecoder().decode([ChromiumExtensionCommand].self, from: Data("[{\"id\":\"\(alpha)\",\"extName\":\"X\",\"command\":\"go\"}]".utf8))) ?? []
    check(sparse.count == 1 && sparse[0].description == "" && sparse[0].shortcut == "" && !sparse[0].active, "a command without a description, shortcut or flags decodes as unbound")
    check((try? JSONDecoder().decode([ChromiumExtensionCommand].self, from: Data("[{\"id\":\"\(alpha)\",\"command\":\"go\"}]".utf8))) == nil, "a command without an extension name does not decode")

    // Names.
    check(decoded[0].isAction && decoded[2].isAction && !decoded[1].isAction, "all three action command names are the extension's action")
    check(decoded[0].title == "Open Flare Smoke" && decoded[2].title == "Open Page Notes", "an action command keeps the \"Open <name>\" wording")
    check(decoded[1].title == "Toggle the feature", "a named command is called by its description")
    check(sparse[0].title == "go" && ChromiumExtensionCommand(id: alpha, extName: "X", command: "go", description: "  \n").title == "go", "without a description the command's own name is used")
    check(decoded[1].shortcutDisplay == "⌃⇧Y" && decoded[2].shortcutDisplay == "⇧⌘K" && decoded[0].shortcutDisplay == nil, "the shortcut is shown in Flare's glyphs, and an unbound command has none")
    check(ChromiumExtensionCommand(id: alpha, extName: "X", command: "media", shortcut: "MediaPlayPause", active: true).shortcutDisplay == "MediaPlayPause", "a keystroke Flare's model cannot express is shown as Chrome writes it")
    check(ChromiumExtensionCommand(id: alpha, extName: "X", command: "gone", shortcut: "Ctrl+Y", active: false).shortcutDisplay == nil, "an inactive binding is not shown")

    // Keystroke conversion, both ways.
    func stroke(_ key: String, command: Bool = false, shift: Bool = false, option: Bool = false, control: Bool = false) -> String? {
        ChromiumKeystroke.string(for: KeyBinding(key: key, command: command, shift: shift, option: option, control: control))
    }
    check(stroke("y", command: true) == "Command+Y", "Command is spelled Command")
    check(stroke("y", option: true) == "Alt+Y", "Option is spelled Alt")
    check(stroke("y", control: true) == "Ctrl+Y", "Control is spelled Ctrl")
    check(stroke("y", command: true, shift: true) == "Command+Shift+Y", "Shift follows Command")
    check(stroke("y", command: true, shift: true, option: true, control: true) == "Ctrl+Alt+Command+Shift+Y", "modifiers come in Chrome's order: Ctrl, Alt, Command, Shift")
    check(stroke("7", command: true) == "Command+7" && stroke(",", command: true) == "Command+Comma" && stroke(".", control: true) == "Ctrl+Period", "digits, comma and period")
    check(stroke(" ", command: true) == "Command+Space" && stroke("\t", control: true) == "Ctrl+Tab", "space and tab")
    check(stroke("\u{F700}", command: true) == "Command+Up" && stroke("\u{F701}", command: true) == "Command+Down" && stroke("\u{F702}", command: true) == "Command+Left" && stroke("\u{F703}", command: true) == "Command+Right", "the arrows")
    check(stroke("\u{F728}", command: true) == "Command+Delete" && stroke("\u{F729}", command: true) == "Command+Home" && stroke("\u{F72B}", command: true) == "Command+End"
          && stroke("\u{F72C}", command: true) == "Command+PageUp" && stroke("\u{F72D}", command: true) == "Command+PageDown" && stroke("\u{F727}", command: true) == "Command+Insert", "the navigation keys")
    check(stroke("\u{F704}", command: true) == nil && stroke("\u{F705}", command: true) == nil && stroke("\u{F70F}", control: true) == nil, "function keys are not keys Chrome extensions can bind")
    check(stroke("/", command: true) == nil && stroke("é", command: true) == nil && stroke("\r", command: true) == nil && stroke("", command: true) == nil, "other keys are refused")
    check(ChromiumKeystroke.string(for: .none) == nil, "no binding has no keystroke")
    check(stroke("Y", command: true) == "Command+Y", "an uppercase key is the same key")
    func binding(_ text: String) -> KeyBinding? { ChromiumKeystroke.binding(from: text) }
    check(binding("Command+Shift+Y") == KeyBinding(key: "y", command: true, shift: true), "Command+Shift+Y reads as ⇧⌘Y")
    check(binding("Ctrl+Alt+Command+Shift+Y") == KeyBinding(key: "y", command: true, shift: true, option: true, control: true), "all four modifiers")
    check(binding("Alt+Left") == KeyBinding(key: "\u{F702}", option: true) && binding("Ctrl+PageDown") == KeyBinding(key: "\u{F72D}", control: true), "arrows and page keys read back")
    check(binding("Command+Comma") == KeyBinding(key: ",", command: true) && binding("Ctrl+Period") == KeyBinding(key: ".", control: true) && binding("Command+5") == KeyBinding(key: "5", command: true), "punctuation and digits read back")
    check(binding("MediaPlayPause") == nil && binding("MediaStop") == nil && binding("MediaNextTrack") == nil && binding("MediaPrevTrack") == nil, "media keys have no key binding")
    check(binding("") == nil && binding("Command+") == nil && binding("Command+Shift") == nil && binding("Command+Y+U") == nil && binding("Command+Command+Y") == nil
          && binding("Command+F5") == nil && binding("Hyper+Y") == nil && binding("Command+y") == nil, "empty, incomplete, repeated and unknown keystrokes do not read")
    let samples = ["Command+Y", "Ctrl+Shift+Y", "Alt+Tab", "Ctrl+Alt+Command+Shift+7", "Command+Insert", "Shift+Alt+Y".replacingOccurrences(of: "Shift+Alt+Y", with: "Alt+Shift+Y")]
    check(samples.allSatisfy { text in binding(text).flatMap { ChromiumKeystroke.string(for: $0) } == text }, "what Chrome writes survives a round trip")
    check(["y", "7", ",", "\u{F701}", "\u{F72C}", " "].allSatisfy { key in
        let original = KeyBinding(key: key, command: true, shift: true)
        return stroke(key, command: true, shift: true).flatMap(binding) == original
    }, "a Flare binding survives a round trip")

    // Refusals before the engine is asked.
    let target = decoded[0]
    let flare: [(title: String, binding: KeyBinding)] = [("Find…", KeyBinding(key: "f", command: true)), ("New Tab", KeyBinding(key: "t", command: true))]
    func verdict(_ binding: KeyBinding, for command: ChromiumExtensionCommand = target) -> Result<String, ChromiumExtensionShortcut.Refusal> {
        ChromiumExtensionShortcut.validate(binding, for: command, flare: flare, commands: decoded)
    }
    check((try? verdict(KeyBinding(key: "j", command: true, shift: true)).get()) == "Command+Shift+J", "a free keystroke is accepted as Chrome's text")
    check(verdict(KeyBinding(key: "j")) == .failure(.needsModifier) && verdict(KeyBinding(key: "j", shift: true)) == .failure(.needsModifier), "a plain or Shift-only key is refused")
    check(verdict(KeyBinding(key: "j", command: true, option: true)) == .failure(.optionCombination) && verdict(KeyBinding(key: "j", option: true, control: true)) == .failure(.optionCombination), "⌥ with ⌘ or ⌃ is refused, as Chrome does")
    check(verdict(KeyBinding(key: "\u{F704}", command: true)) == .failure(.unsupportedKey) && verdict(KeyBinding(key: "/", command: true)) == .failure(.unsupportedKey), "a key Chrome cannot bind is refused")
    check(verdict(KeyBinding(key: "t", command: true)) == .failure(.usedByFlare("New Tab")), "one of Flare's own shortcuts is refused, naming it")
    check(verdict(KeyBinding(key: "k", command: true, shift: true)) == .failure(.usedByExtension("Page Notes – Open Page Notes")), "another extension command's shortcut is refused, naming it")
    check((try? verdict(KeyBinding(key: "k", command: true, shift: true), for: decoded[2]).get()) == "Command+Shift+K", "a command may keep the keystroke it already has")
    check(verdict(KeyBinding(key: "y", shift: true, control: true), for: target) == .failure(.usedByExtension("Flare Smoke – Toggle the feature")), "a duplicate of a command of the same extension is refused")
    let refusals: [ChromiumExtensionShortcut.Refusal] = [.unsupportedKey, .needsModifier, .optionCombination, .usedByFlare("A"), .usedByExtension("B")]
    check(Set(refusals.map(\.message)).count == 5 && refusals.allSatisfy { !$0.message.isEmpty }, "every refusal has its own reason")
    check(ChromiumExtensionShortcut.validate(KeyBinding(key: "j", command: true), for: target, flare: flare, commands: [ChromiumExtensionCommand(id: beta, extName: "Z", command: "off", shortcut: "Command+J", active: false)]) == .success("Command+J"),
          "an inactive binding does not block a keystroke")

    // The engine through the native hook, and without it.
    hookList = "[{\"id\":\"\(alpha)\",\"extName\":\"Flare Smoke\",\"command\":\"go\"},{\"id\":3},\"bad\",{\"id\":\"\(beta)\",\"extName\":\"Page Notes\",\"command\":\"mark\",\"shortcut\":\"Ctrl+M\",\"active\":true}]"
    let engine = ChromiumExtensionEngine(hook: fakeHook)
    check(engine.list()?.map(\.command) == ["go", "mark"], "elements of the wrong shape are dropped from the list")
    hookSets = []
    check(engine.set(alpha, "go", "Command+J") && hookSets == [[alpha, "go", "Command+J"]], "set passes the extension, command and keystroke")
    hookAccepts = false
    check(!engine.set(alpha, "go", "Command+J"), "a refusal by the engine is reported")
    hookAccepts = true
    hookList = "not json"
    check(engine.list() == nil, "an unreadable list is reported as unavailable")
    let missing = ChromiumExtensionEngine(hook: nil)
    check(missing.list() == nil && !missing.set(alpha, "go", "Command+J"), "without the engine's exports the feature reports itself unavailable")

    // The command bar.
    let list = engineList(decoded)
    func palette(_ query: String, _ commands: [[String: Any]]? = list, actions: [[String: Any]] = []) -> [[String: Any]] {
        var fields: [String: Any] = ["name": query, "url": "https://example.com/", "extensions": actions]
        if let commands { fields["extensionCommands"] = commands }
        return (ask("palette", fields)["palette"] as? [[String: Any]]) ?? []
    }
    func row(_ title: String, _ query: String, _ commands: [[String: Any]]? = list) -> [String: Any]? { palette(query, commands).first { $0["title"] as? String == title } }
    let named = row("Toggle the feature", "toggle")
    check(named != nil && named?["subtitle"] as? String == "Flare Smoke · Extension", "a manifest command is a command bar result named by its description")
    check((named?["step"] as? [String: Any])?["operation"] as? String == "runExtensionCommand" && (named?["step"] as? [String: Any])?["command"] as? String == "toggle-feature" && (named?["step"] as? [String: Any])?["name"] as? String == alpha,
          "choosing it runs that command of that extension by name")
    check(named?["shortcut"] as? String == "⌃⇧Y", "the command bar shows the command's current shortcut")
    let opened = row("Open Flare Smoke", "flare smoke")
    check((opened?["step"] as? [String: Any])?["operation"] as? String == "runExtension" && (opened?["step"] as? [String: Any])?["name"] as? String == alpha && opened?["shortcut"] == nil,
          "the action keeps the \"Open <name>\" wording and runs as a button click")
    check(row("Open Page Notes", "page notes")?["shortcut"] as? String == "⇧⌘K", "an action's shortcut is shown too")
    check(palette("extension").filter { ($0["subtitle"] as? String)?.hasSuffix("· Extension") == true }.count == 3, "searching for extension lists every command")
    let hiddenAction = [["id": alpha, "name": "Flare Smoke", "title": "t", "enabled": false]] as [[String: Any]]
    check(!palette("flare smoke", list, actions: hiddenAction).contains { $0["title"] as? String == "Open Flare Smoke" } && palette("toggle", list, actions: hiddenAction).contains { $0["title"] as? String == "Toggle the feature" },
          "an action disabled on this page is not offered, its named commands still are")
    let fallback = palette("flare smoke", nil, actions: [["id": alpha, "name": "Flare Smoke", "title": "t", "enabled": true]])
    check(fallback.contains { $0["title"] as? String == "Open Flare Smoke" } && !fallback.contains { $0["title"] as? String == "Toggle the feature" }, "an engine without the command exports still offers the actions")
    check(!palette("toggle", nil).contains { ($0["subtitle"] as? String)?.hasSuffix("· Extension") == true }, "with neither list nothing is offered")
    let duplicate = list + [list[1]] + [["id": "short", "extName": "Bad", "command": "x"], ["id": beta, "extName": "  ", "command": "y"]]
    check(palette("extension", duplicate).filter { ($0["subtitle"] as? String)?.hasSuffix("· Extension") == true }.count == 3, "repeated commands, malformed IDs and unnamed extensions are dropped")
    check(code(ask("palette", ["name": "x", "extensionCommands": [["id": 1]]])) == "request", "a malformed command list is refused")
    let many = (0..<300).map { n in ["id": alpha, "extName": "Many", "command": "c\(n)", "description": "Command \(n)"] as [String: Any] }
    check(ChromiumExtensionCommands.descriptors(actions: [], commands: (try? JSONDecoder().decode([ChromiumExtensionCommand].self, from: JSONSerialization.data(withJSONObject: many))) ?? []).descriptors.count == ChromiumExtensionCommands.maxCommands, "the command list is bounded")
    let ids = ChromiumExtensionCommands.descriptors(actions: [], commands: decoded)
    check(ids.descriptors.count == 3 && Set(ids.descriptors.map(\.id)).count == 3 && ids.ids[ChromiumExtensionCommands.installation(for: alpha)] == alpha, "each command has its own identity and each extension keeps one")
}

@MainActor
func runExtensionCommandModelTests() {
    // The shortcuts window's model with a fixture engine: recording, refusal in the row, clearing.
    final class Menu: NSObject { @objc func find(_ sender: Any?) {} }
    let target = Menu()
    let menu = NSMenu()
    let top = NSMenuItem(); let sub = NSMenu(title: "Edit"); top.submenu = sub; menu.addItem(top)
    let find = NSMenuItem(title: "Find…", action: #selector(Menu.find(_:)), keyEquivalent: "f"); find.target = target; find.keyEquivalentModifierMask = [.command]; sub.addItem(find)
    let registry = ShortcutRegistry(); registry.capture(menu, skippingMenus: []); registry.apply([:])
    var commands = [
        ChromiumExtensionCommand(id: alpha, extName: "Flare Smoke", command: "_execute_action"),
        ChromiumExtensionCommand(id: alpha, extName: "Flare Smoke", command: "toggle-feature", description: "Toggle the feature", shortcut: "Ctrl+Shift+Y", active: true),
        ChromiumExtensionCommand(id: beta, extName: "Page Notes", command: "mark", description: "Mark", shortcut: "Command+Shift+K", active: true),
    ]
    var sets: [[String]] = []
    var accept = true
    let engine = ChromiumExtensionEngine(list: { commands }, set: { id, command, stroke in
        sets.append([id, command, stroke])
        guard accept, let index = commands.firstIndex(where: { $0.id == id && $0.command == command }) else { return false }
        commands[index].shortcut = stroke; commands[index].active = !stroke.isEmpty
        return true
    })
    let model = ChromiumShortcutModel(registry: registry, overrides: [:], save: { $0 }, engine: engine)
    let action = model.extensionCommands![0], named = model.extensionCommands![1]
    let row = ChromiumShortcutModel.rowID(action)
    check(model.extensionCommands?.count == 3 && model.extensionCommand(rowID: row)?.command == "_execute_action" && model.extensionCommand(rowID: "IDC_NEW_TAB") == nil, "the window lists the engine's commands, and its rows are not menu commands")
    model.start(row)
    model.handle(KeyBinding(key: "j"), for: row)
    check(sets.isEmpty && model.rowProblems[row] == ChromiumExtensionShortcut.Refusal.needsModifier.message && model.recording == row, "a key with no modifier is refused in its row and recording continues")
    model.handle(KeyBinding(key: "f", command: true), for: row)
    check(sets.isEmpty && model.rowProblems[row] == ChromiumExtensionShortcut.Refusal.usedByFlare("Find…").message, "one of Flare's own shortcuts is refused in the row")
    model.handle(KeyBinding(key: "k", command: true, shift: true), for: row)
    check(sets.isEmpty && model.rowProblems[row]?.contains("Page Notes") == true, "another extension command's shortcut is refused in the row")
    model.handle(KeyBinding(key: "j", command: true, shift: true), for: row)
    check(sets == [[alpha, "_execute_action", "Command+Shift+J"]] && model.rowProblems[row] == nil && model.recording == nil, "an allowed shortcut is handed to the engine and recording ends")
    check(model.extensionCommands?[0].shortcutDisplay == "⇧⌘J", "the list shows the new shortcut at once")
    model.start(row); check(model.rowProblems[row] == nil, "starting a recording clears the old refusal")
    model.stop()
    model.clear(named)
    check(sets.last == [alpha, "toggle-feature", ""] && model.extensionCommands?[1].shortcutDisplay == nil, "clearing removes the shortcut")
    accept = false
    model.handle(KeyBinding(key: "m", command: true), for: ChromiumShortcutModel.rowID(named))
    check(model.rowProblems[ChromiumShortcutModel.rowID(named)] == "Chrome did not accept this shortcut.", "a refusal by the engine is shown in the row")
    accept = true
    model.reload([:], engine: .unavailable)
    check(model.extensionCommands == nil && model.rowProblems.isEmpty, "a window whose engine lacks the exports shows no extension rows and no stale problems")
    check(ChromiumShortcutModel(registry: registry, overrides: [:], save: { $0 }).extensionCommands == nil, "the default engine is unavailable")
    model.reload([:], engine: engine)
    check(model.extensionCommands?.count == 3, "opening the window from another window lists that window's profile")
}
