import Foundation

/// A keyboard shortcut as a menu stores it: one key plus modifiers. An empty key means "no shortcut".
struct KeyBinding: Codable, Hashable {
    var key: String
    var command = false
    var shift = false
    var option = false
    var control = false

    static let none = KeyBinding(key: "")
    var isNone: Bool { key.isEmpty }

    /// Special keys as menus spell them (NSMenuItem key equivalents) and as Flare shows them.
    static let specialGlyphs: [String: String] = [
        "\r": "↩", "\t": "⇥", " ": "Space", "\u{8}": "⌫", "\u{7f}": "⌫",
        "\u{F700}": "↑", "\u{F701}": "↓", "\u{F702}": "←", "\u{F703}": "→",
        "\u{F728}": "⌦", "\u{F729}": "↖", "\u{F72B}": "↘", "\u{F72C}": "⇞", "\u{F72D}": "⇟",
    ]

    /// "⌃⌥⇧⌘T", in Apple's modifier order.
    var display: String {
        guard !isNone else { return "" }
        var out = ""
        if control { out += "⌃" }
        if option { out += "⌥" }
        if shift { out += "⇧" }
        if command { out += "⌘" }
        return out + (Self.specialGlyphs[key] ?? key.uppercased())
    }

    /// A recorded binding must use ⌘, ⌃ or ⌥ (a plain or Shift-only key would take over typing) and a real key.
    var problem: String? {
        if isNone { return nil }
        if key.count != 1 { return "Use a single key." }
        if !command && !control && !option { return "Include ⌘, ⌃ or ⌥ so the shortcut doesn’t replace typing." }
        return nil
    }
}

/// The user's changes to menu shortcuts, keyed by the menu action's name. A stored `.none` removes a shortcut.
enum ShortcutOverrides {
    /// What each command uses: its default unless overridden.
    static func effective(defaults: [String: KeyBinding], overrides: [String: KeyBinding]) -> [String: KeyBinding] {
        var out = defaults
        for (id, binding) in overrides where defaults[id] != nil { out[id] = binding }
        return out
    }

    /// Another command that already uses `binding`, if any.
    static func conflict(for binding: KeyBinding, assigningTo id: String, in effective: [String: KeyBinding]) -> String? {
        guard !binding.isNone else { return nil }
        return effective.filter { $0.key != id && $0.value == binding }.keys.sorted().first
    }

    /// Assigns `binding` to `id`; a conflicting command loses its shortcut. Overrides equal to the default are dropped.
    static func assigning(_ binding: KeyBinding, to id: String, defaults: [String: KeyBinding], overrides: [String: KeyBinding]) -> [String: KeyBinding] {
        var next = overrides
        if let other = conflict(for: binding, assigningTo: id, in: effective(defaults: defaults, overrides: overrides)) {
            next[other] = KeyBinding.none
            if defaults[other] == KeyBinding.none { next[other] = nil }
        }
        next[id] = binding
        if defaults[id] == binding { next[id] = nil }
        return next
    }
}
