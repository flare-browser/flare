import Foundation

/// Custom emoji icons on pinned tabs and Favorites.
func runSidebarItemTests(root: URL) {
    var model = BrowserModel.fresh()
    let page = TabRecord(id: UUID(), url: "https://a.example/", title: "A", lastActiveAt: Date())
    try? model.addTab(page, select: true)
    try? model.pin(page.id, url: "https://a.example/")
    check((try? model.setIcon(page.id, to: "🚀")) != nil && model.savedPage(page.id)?.customIcon == "🚀", "a pinned tab can have an emoji icon")
    do { try model.setIcon(page.id, to: "ab"); check(false, "two characters are refused") } catch { check(error as? ModelError == .invalidIcon, "two characters are refused") }
    check(model.savedPage(page.id)?.customIcon == "🚀", "a refused icon leaves the old one")
    let data = try? JSONEncoder().encode(model)
    let decoded = data.flatMap { try? JSONDecoder().decode(BrowserModel.self, from: $0) }
    check(decoded?.savedPage(page.id)?.customIcon == "🚀", "the icon is saved with the session")
    check((try? model.setIcon(page.id, to: nil)) != nil && model.savedPage(page.id)?.customIcon == nil, "clearing returns to the site's icon")
    let legacy = Data(#"{"id":"\#(UUID().uuidString)","url":"https://b.example/","title":"B"}"#.utf8)
    check((try? JSONDecoder().decode(SavedPage.self, from: legacy))?.customIcon == nil, "older saved pages without an icon still load")
}

/// Editable shortcuts: display, validation, conflicts and resets.
func runShortcutBindingTests() {
    let newTab = KeyBinding(key: "t", command: true)
    let reopen = KeyBinding(key: "t", command: true, shift: true)
    check(KeyBinding(key: "t", command: true, shift: true, option: true, control: true).display == "⌃⌥⇧⌘T" && KeyBinding(key: "\r", command: true, shift: true).display == "⇧⌘↩",
          "shortcuts read in Apple's modifier order with key glyphs")
    check(KeyBinding(key: "k").problem != nil && KeyBinding(key: "k", shift: true).problem != nil && KeyBinding(key: "k", control: true).problem == nil,
          "shortcuts need ⌘, ⌃ or ⌥")
    let defaults = ["newTab": newTab, "reopen": reopen, "find": KeyBinding(key: "f", command: true), "plain": .none]
    check(ShortcutOverrides.conflict(for: reopen, assigningTo: "newTab", in: defaults) == "reopen", "a taken combination names its command")
    check(ShortcutOverrides.conflict(for: newTab, assigningTo: "newTab", in: defaults) == nil, "a command does not conflict with itself")
    let moved = ShortcutOverrides.assigning(reopen, to: "newTab", defaults: defaults, overrides: [:])
    let effective = ShortcutOverrides.effective(defaults: defaults, overrides: moved)
    check(effective["newTab"] == reopen && effective["reopen"]?.isNone == true, "replacing moves the shortcut and clears the other command")
    let back = ShortcutOverrides.assigning(newTab, to: "newTab", defaults: defaults, overrides: moved)
    check(back["newTab"] == nil, "choosing the default again drops the override")
    check(ShortcutOverrides.effective(defaults: defaults, overrides: ["gone": newTab])["gone"] == nil, "overrides for commands that no longer exist are ignored")
    var settings = AppSettings()
    settings.shortcutOverrides = ["newTab": KeyBinding(key: "y"), "find": .none, "plain": KeyBinding(key: "p", option: true)]
    check(settings.sanitized().shortcutOverrides.keys.sorted() == ["find", "plain"], "stored overrides that would replace typing are dropped")
}
