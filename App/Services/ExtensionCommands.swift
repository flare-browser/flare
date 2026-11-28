import Foundation
import CryptoKit

/// One extension action the patched engine lists for the selected page (`flare_extension_actions`, cef-patches/0004).
struct ChromiumExtensionAction: Decodable, Equatable {
    var id: String
    var name: String
    var title: String
    var enabled: Bool
}

/// One command of an installed extension as the patched engine lists it (`flare_extension_commands`, cef-patches/0010).
/// `shortcut` is Chrome's keystroke string ("Ctrl+Shift+Y"), empty when the command has none.
struct ChromiumExtensionCommand: Decodable, Equatable {
    var id: String
    var extName: String
    var command: String
    var description: String
    var shortcut: String
    var active: Bool
    var global: Bool

    init(id: String, extName: String, command: String, description: String = "", shortcut: String = "", active: Bool? = nil, global: Bool = false) {
        self.id = id; self.extName = extName; self.command = command; self.description = description
        self.shortcut = shortcut; self.active = active ?? !shortcut.isEmpty; self.global = global
    }

    private enum Keys: String, CodingKey { case id, extName, command, description, shortcut, active, global }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Keys.self)
        id = try c.decode(String.self, forKey: .id)
        extName = try c.decode(String.self, forKey: .extName)
        command = try c.decode(String.self, forKey: .command)
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        shortcut = try c.decodeIfPresent(String.self, forKey: .shortcut) ?? ""
        active = try c.decodeIfPresent(Bool.self, forKey: .active) ?? !shortcut.isEmpty
        global = try c.decodeIfPresent(Bool.self, forKey: .global) ?? false
    }

    /// The extension's main action (`_execute_action`, or `_execute_browser_action` / `_execute_page_action` in MV2): the
    /// engine runs it as a click on the extension's button, not as a named command.
    var isAction: Bool { ChromiumExtensionCommands.actionCommands.contains(command) }

    /// What the command bar and the shortcuts list call it: "Open <extension>" for the action, otherwise the manifest
    /// description, falling back to the command's name.
    var title: String {
        let name = extName.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAction { return "Open " + name }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? command : text
    }

    /// The command bar's row title: "Open <extension>" for the action, else the manifest description. nil for a command with
    /// no human description (its raw name, such as "command L", is not a title), which the command bar leaves out.
    var paletteTitle: String? {
        if isAction { return title }
        let text = description.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.caseInsensitiveCompare(command) == .orderedSame ? nil : text
    }

    /// The shortcut as Flare shows it: the key binding's glyphs, or Chrome's own text for a keystroke Flare's model cannot express
    /// (a media key). nil when the command has none.
    var shortcutDisplay: String? {
        guard active, !shortcut.isEmpty else { return nil }
        return ChromiumKeystroke.binding(from: shortcut)?.display ?? shortcut
    }

    /// The command's identity across the engine, the command bar and the shortcuts list.
    var key: String { id + ":" + command }
}

/// Flare's key binding in Chrome's keystroke notation (extensions/common/command.cc, ui/base/accelerators/command.cc) and back.
/// Chrome writes the modifiers in the order Ctrl, Alt, Command, Shift, joined with "+". On macOS "Ctrl" is the Control key,
/// "Alt" is Option and "Command" is Command (the engine's list was checked against the engine source; the manifest's own
/// "Ctrl means Command" rule applies only to suggested keys). Chrome has no function keys; it accepts A-Z, 0-9, Comma,
/// Period, the arrows, Insert, Delete, Home, End, PageUp, PageDown, Space and Tab, and the four media keys, which take no
/// modifier and have no `KeyBinding`.
enum ChromiumKeystroke {
    private static let named: [(chrome: String, key: String)] = [
        ("Comma", ","), ("Period", "."), ("Space", " "), ("Tab", "\t"),
        ("Up", "\u{F700}"), ("Down", "\u{F701}"), ("Left", "\u{F702}"), ("Right", "\u{F703}"),
        ("Insert", "\u{F727}"), ("Delete", "\u{F728}"), ("Home", "\u{F729}"), ("End", "\u{F72B}"),
        ("PageUp", "\u{F72C}"), ("PageDown", "\u{F72D}"),
    ]
    static let mediaKeys: Set<String> = ["MediaNextTrack", "MediaPlayPause", "MediaPrevTrack", "MediaStop"]

    /// Chrome's name for a binding's key; nil when Chrome cannot bind it.
    static func keyName(_ key: String) -> String? {
        if let found = named.first(where: { $0.key == key }) { return found.chrome }
        guard key.unicodeScalars.count == 1, let scalar = key.unicodeScalars.first, scalar.isASCII else { return nil }
        let lower = key.lowercased()
        guard let byte = lower.utf8.first, (97...122).contains(byte) || (48...57).contains(byte) else { return nil }
        return lower.uppercased()
    }

    /// "Ctrl+Alt+Command+Shift+Y" for the modifiers a binding has; nil for an empty binding or a key Chrome cannot bind.
    /// Whether the combination is allowed is `ChromiumExtensionShortcut.validate`'s question.
    static func string(for binding: KeyBinding) -> String? {
        guard !binding.isNone, let name = keyName(binding.key) else { return nil }
        var parts: [String] = []
        if binding.control { parts.append("Ctrl") }
        if binding.option { parts.append("Alt") }
        if binding.command { parts.append("Command") }
        if binding.shift { parts.append("Shift") }
        return (parts + [name]).joined(separator: "+")
    }

    /// The binding for Chrome's keystroke text; nil for empty text, a media key, a repeated or unknown token.
    static func binding(from text: String) -> KeyBinding? {
        let tokens = text.split(separator: "+", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard !tokens.isEmpty else { return nil }
        var binding = KeyBinding(key: "")
        var seen = Set<String>()
        for token in tokens {
            guard seen.insert(token).inserted else { return nil }
            switch token {
            case "Ctrl": binding.control = true
            case "Alt": binding.option = true
            case "Command": binding.command = true
            case "Shift": binding.shift = true
            default:
                guard binding.key.isEmpty else { return nil }
                if let found = named.first(where: { $0.chrome == token }) { binding.key = found.key }
                else if token.utf8.count == 1, let byte = token.utf8.first, (65...90).contains(byte) || (48...57).contains(byte) { binding.key = token.lowercased() }
                else { return nil }
            }
        }
        return binding.key.isEmpty ? nil : binding
    }
}

/// The checks Flare makes before asking the engine to bind a keystroke, so the refusal has a reason the row can show. The
/// engine repeats the parse and the duplicate check among extension commands; it does not know Flare's own shortcuts.
enum ChromiumExtensionShortcut {
    enum Refusal: Error, Equatable {
        case unsupportedKey
        case needsModifier
        case optionCombination
        case usedByFlare(String)
        case usedByExtension(String)

        var message: String {
            switch self {
            case .unsupportedKey: return "Chrome extensions can use letters, digits, comma, period, space, tab, the arrows and the navigation keys."
            case .needsModifier: return "Include ⌘, ⌃ or ⌥ so the shortcut doesn’t replace typing."
            case .optionCombination: return "Chrome does not allow ⌥ together with ⌘ or ⌃."
            case .usedByFlare(let title): return "Flare already uses this shortcut for “\(title)”."
            case .usedByExtension(let title): return "Another extension command already uses this shortcut: \(title)."
            }
        }
    }

    /// Chrome's keystroke text for `binding` on `target`, or why it cannot be used. `flare` is Flare's effective menu shortcuts
    /// by title; `commands` is the engine's current list.
    static func validate(_ binding: KeyBinding, for target: ChromiumExtensionCommand, flare: [(title: String, binding: KeyBinding)],
                         commands: [ChromiumExtensionCommand]) -> Result<String, Refusal> {
        guard let text = ChromiumKeystroke.string(for: binding) else { return .failure(.unsupportedKey) }
        if !binding.command && !binding.control && !binding.option { return .failure(.needsModifier) }
        if binding.option && (binding.command || binding.control) { return .failure(.optionCombination) }
        if let own = flare.first(where: { $0.binding == binding }) { return .failure(.usedByFlare(own.title)) }
        for other in commands where other.key != target.key && other.active {
            if ChromiumKeystroke.binding(from: other.shortcut) == binding { return .failure(.usedByExtension(other.extName + " – " + other.title)) }
        }
        return .success(text)
    }
}

/// Extension commands in the command bar and the shortcuts list. Every manifest command of every enabled extension in the
/// window's profile is offered, named by its description; the action is "Open <name>". Without the engine's command
/// exports (a stock or older CEF) the command bar falls back to the actions the page bar lists, and the shortcuts list
/// says the feature is unavailable.
enum ChromiumExtensionCommands {
    static let maxActions = 64
    static let maxCommands = 256
    static let actionCommands: Set<String> = ["_execute_action", "_execute_browser_action", "_execute_page_action"]

    /// Chrome's extension IDs are 32 letters from a to p; the engine reports nothing else.
    static func isExtensionID(_ id: String) -> Bool {
        id.utf8.count == 32 && id.utf8.allSatisfy { (97...112).contains($0) }
    }

    /// `ExtensionCommandDescriptor.installation` is a UUID; a Chrome extension's identity is its ID, so the UUID is derived
    /// from it, the same for the same extension every time.
    static func installation(for id: String) -> UUID {
        var bytes = Array(SHA256.hash(data: Data(id.utf8)).prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// The descriptors the shared palette ranks, and the engine ID each extension runs under. `commands` is the engine's
    /// list (nil without the exports); an action the page bar reports as disabled on this page is left out. Entries that are
    /// repeated or not shaped like an extension ID, and extensions without a name, are dropped.
    static func descriptors(actions: [ChromiumExtensionAction], commands: [ChromiumExtensionCommand]?) -> (descriptors: [ExtensionCommandDescriptor], ids: [UUID: String]) {
        guard let commands else { return descriptors(actions) }
        let disabled = Set(actions.filter { !$0.enabled }.map(\.id))
        var descriptors: [ExtensionCommandDescriptor] = []
        var ids: [UUID: String] = [:]
        var seen = Set<String>()
        for entry in commands.prefix(maxCommands) where isExtensionID(entry.id) && !entry.command.isEmpty {
            let name = String(entry.extName.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !name.isEmpty, !(entry.isAction && disabled.contains(entry.id)) else { continue }
            let installation = installation(for: entry.id)
            let command: String? = entry.isAction ? nil : entry.command
            guard let title = ChromiumExtensionCommand(id: entry.id, extName: name, command: entry.command, description: entry.description).paletteTitle else { continue }
            let descriptor = ExtensionCommandDescriptor(installation: installation, command: command, extensionName: name,
                                                        title: String(title.prefix(120)),
                                                        shortcut: entry.shortcutDisplay)
            guard seen.insert(descriptor.id).inserted else { continue }
            ids[installation] = entry.id
            descriptors.append(descriptor)
        }
        return (descriptors, ids)
    }

    /// Actions only: what an engine without the command exports offers. Actions that are disabled on this page, repeated,
    /// or not shaped like an extension ID are left out.
    static func descriptors(_ actions: [ChromiumExtensionAction]) -> (descriptors: [ExtensionCommandDescriptor], ids: [UUID: String]) {
        var descriptors: [ExtensionCommandDescriptor] = []
        var ids: [UUID: String] = [:]
        for action in actions.prefix(maxActions) where action.enabled && isExtensionID(action.id) {
            let installation = installation(for: action.id)
            let name = String(action.name.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            guard !name.isEmpty, ids[installation] == nil else { continue }
            ids[installation] = action.id
            descriptors.append(ExtensionCommandDescriptor(installation: installation, command: nil, extensionName: name, title: "Open " + name, shortcut: nil))
        }
        return (descriptors, ids)
    }
}
