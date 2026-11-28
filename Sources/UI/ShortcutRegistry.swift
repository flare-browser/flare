import AppKit
import Combine

/// Flare's menu shortcuts as data: what each command's default is, what the user changed, and the menu items they
/// apply to. Commands are identified by their action's name ("newTab"), which stays stable across releases and
/// languages; standard editing commands (Cut, Copy, Paste…) and the rebuilt Spaces list are left to macOS.
@MainActor
final class ShortcutRegistry: ObservableObject {
    struct Entry: Identifiable, Equatable {
        let id: String
        let title: String
        let menu: String
        let binding: KeyBinding
        let isDefault: Bool
    }

    private(set) var defaults: [String: KeyBinding] = [:]
    private var items: [String: [NSMenuItem]] = [:]
    private var order: [(id: String, title: String, menu: String)] = []
    @Published private(set) var entries: [Entry] = []
    /// How a menu item is identified; nil leaves it out. The default is its action's name. A menu whose items share one
    /// action (the Chromium shell's command items) supplies its own stable names.
    var identify: (NSMenuItem, Selector) -> String? = { _, action in NSStringFromSelector(action) }

    /// Records every rebindable item of `menu`'s submenus. Call once after building the menu bar.
    func capture(_ menu: NSMenu, skippingMenus skipped: Set<String> = ["Spaces"]) {
        for top in menu.items {
            guard let submenu = top.submenu, !skipped.contains(submenu.title) else { continue }
            collect(submenu, under: submenu.title)
        }
    }

    private func collect(_ menu: NSMenu, under title: String) {
        for item in menu.items {
            if let submenu = item.submenu { collect(submenu, under: title); continue }
            guard let action = item.action, item.target != nil, !item.title.isEmpty, let id = identify(item, action) else { continue }
            if items[id] == nil {
                defaults[id] = Self.binding(of: item)
                order.append((id, item.title, title))
            }
            items[id, default: []].append(item)
        }
    }

    static func binding(of item: NSMenuItem) -> KeyBinding {
        guard !item.keyEquivalent.isEmpty else { return .none }
        let mask = item.keyEquivalentModifierMask
        let key = item.keyEquivalent
        let upper = key.count == 1 && key != key.lowercased()
        return KeyBinding(key: key.lowercased(), command: mask.contains(.command), shift: mask.contains(.shift) || upper,
                          option: mask.contains(.option), control: mask.contains(.control))
    }

    /// Puts `overrides` on the menu items (and every other command back to its default).
    func apply(_ overrides: [String: KeyBinding]) {
        let effective = ShortcutOverrides.effective(defaults: defaults, overrides: overrides)
        for (id, list) in items {
            let binding = effective[id] ?? .none
            for item in list {
                item.keyEquivalent = binding.key
                var mask: NSEvent.ModifierFlags = []
                if binding.command { mask.insert(.command) }
                if binding.shift { mask.insert(.shift) }
                if binding.option { mask.insert(.option) }
                if binding.control { mask.insert(.control) }
                item.keyEquivalentModifierMask = mask
            }
        }
        entries = order.map { entry in
            let binding = effective[entry.id] ?? .none
            return Entry(id: entry.id, title: items[entry.id]?.first?.title ?? entry.title, menu: entry.menu,
                         binding: binding, isDefault: binding == defaults[entry.id])
        }
    }

    func title(of id: String) -> String { entries.first { $0.id == id }?.title ?? id }

    /// The binding for a key press, or nil for keys that can't be shortcuts (Escape cancels recording elsewhere).
    static func binding(from event: NSEvent) -> KeyBinding? {
        guard event.type == .keyDown, let base = event.characters(byApplyingModifiers: [])?.lowercased(), base.count == 1 else { return nil }
        let flags = event.modifierFlags
        return KeyBinding(key: base, command: flags.contains(.command), shift: flags.contains(.shift),
                          option: flags.contains(.option), control: flags.contains(.control))
    }
}
