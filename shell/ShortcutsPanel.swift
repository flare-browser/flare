import AppKit
import SwiftUI

/// Editable menu shortcuts for the Chromium shell. The registry, the key binding model and the conflict rules are the
/// WebKit app's (`ShortcutRegistry`, `KeyBinding`, `ShortcutOverrides`); the layout owner stores the overrides in Flare's
/// settings and is their only writer. Command identity is the Chrome command name ("IDC_NEW_TAB") or, for items with
/// their own action, the action's name ("toggleSidebar:").
@MainActor
enum ChromiumShortcuts {
    static let registry = ShortcutRegistry()
    private static var captured: NSMenu?
    private static var window: ChromiumShortcutsWindow?
    private static var observer: NSObjectProtocol?

    /// How the shell's menu items are named. Items that only carry a choice (an icon, a Powerup, a document app) are not
    /// commands and are left out.
    static func identity(_ item: NSMenuItem, _ action: Selector) -> String? {
        switch NSStringFromSelector(action) {
        case "command:": return item.representedObject as? String
        case "chooseAppIcon:", "togglePowerup:", "chooseDocumentApp:": return nil
        case let name where choiceActions.contains(name):
            // One action serves several items: each is its own command, named with its submenu ("Global Shortcut Off").
            guard let choice = (item.representedObject as? String) ?? (item.representedObject as? NSNumber)?.stringValue else { return nil }
            let id = "\(name)\(choice)"
            if name != "capturePage:", let parent = item.menu?.title { fullNames[id] = "\(parent) \(item.title)" }
            return id
        case let name: return name
        }
    }

    private static let choiceActions: Set<String> = ["capturePage:", "emulateDevice:", "chooseQuickWindow:", "switchSpace:"]
    private static var fullNames: [String: String] = [:]
    /// What the shortcut list calls an entry: its title, or submenu and title for items such as "Off" and "Never".
    static func displayTitle(_ entry: ShortcutRegistry.Entry) -> String { fullNames[entry.id] ?? entry.title }

    /// The menu command a command bar step carries out, in the registry's naming; nil for steps with no menu item.
    static func menuCommand(for step: ChromiumPaletteItem.Step) -> String? {
        switch step.operation {
        case "command": return step.command
        case "new": return "IDC_NEW_TAB"
        case "toggle": return "toggleSidebar:"
        case "toggleToolbar": return "toggleToolbar:"
        case "newDocument": return "newDocument:"
        case "showBoosts": return "showBoosts:"
        case "showArchive": return "showArchive:"
        case "showDownloads": return "showDownloads:"
        case "clearSiteData": return step.name == "cookies" ? "clearCookiesAndReload:" : step.name == "cache" ? "clearCacheAndReload:" : nil
        default: return nil
        }
    }

    /// The shortcut hint the command bar shows for a step: the menu item's current binding, so edits, removals and
    /// restored defaults show at once (WebKit's `ActionShortcuts`). A removed shortcut has no hint; a step with no menu
    /// command, or one the registry does not know, keeps the hint the layout supplied.
    static func hint(for step: ChromiumPaletteItem.Step, supplied: String?, in registry: ShortcutRegistry) -> String? {
        guard let id = menuCommand(for: step), let entry = registry.entries.first(where: { $0.id == id }) else { return supplied }
        return entry.binding.isNone ? nil : entry.binding.display
    }

    /// Records the menu bar's commands once, then puts `overrides` on the items.
    static func install(menu: NSMenu, overrides: [String: KeyBinding]) {
        if captured !== menu {
            registry.identify = identity
            registry.capture(menu, skippingMenus: [])
            captured = menu
        }
        registry.apply(overrides)
        // Whoever saves the table (the editor, or a layout request) changes the menu the same way.
        if observer == nil {
            observer = NotificationCenter.default.addObserver(forName: Notification.Name("FlareChromiumShortcutsDidChange"), object: nil, queue: .main) { note in
                MainActor.assumeIsolated {
                    if let stored = note.userInfo?["overrides"] as? [String: KeyBinding] { registry.apply(stored) }
                }
            }
        }
    }

    static func show(overrides: [String: KeyBinding], save: @escaping ([String: KeyBinding]) throws -> [String: KeyBinding],
                     engine: ChromiumExtensionEngine = .unavailable) {
        if let window { window.model.reload(overrides, engine: engine); window.window.makeKeyAndOrderFront(nil); return }
        let opened = ChromiumShortcutsWindow(model: ChromiumShortcutModel(registry: registry, overrides: overrides, save: save, engine: engine))
        window = opened
        opened.window.center()
        opened.window.makeKeyAndOrderFront(nil)
    }

    /// The open editor's model, for runtime checks.
    static var openModel: ChromiumShortcutModel? { window?.model }
    static func didClose(_ closed: ChromiumShortcutsWindow) { if window === closed { window = nil } }
    static func closeAll() { window?.window.close() }
}

/// The engine's extension commands for one browser window's profile. `list` is nil when the engine has no command exports
/// (a stock or older CEF); `set` binds a keystroke (empty clears) and is false when the engine refused it.
struct ChromiumExtensionEngine {
    var list: () -> [ChromiumExtensionCommand]?
    var set: (_ id: String, _ command: String, _ keystroke: String) -> Bool

    static let unavailable = ChromiumExtensionEngine(list: { nil }, set: { _, _, _ in false })

    init(list: @escaping () -> [ChromiumExtensionCommand]?, set: @escaping (String, String, String) -> Bool) {
        self.list = list; self.set = set
    }

    /// Wraps the native hook (`FlareExtensionCommandCallback`); a missing hook is `unavailable`.
    init(hook: FlareExtensionCommandCallback?) {
        guard let hook else { self = .unavailable; return }
        list = {
            guard let reply = hook("list", nil, nil, nil) else { return nil }
            defer { free(reply) }
            guard let items = try? JSONSerialization.jsonObject(with: Data(bytes: reply, count: strlen(reply))) as? [Any] else { return nil }
            return items.compactMap { item in
                guard item is [String: Any] else { return nil }   // JSONSerialization raises on a bare string or number
                return (try? JSONSerialization.data(withJSONObject: item)).flatMap { try? JSONDecoder().decode(ChromiumExtensionCommand.self, from: $0) }
            }
        }
        set = { id, command, keystroke in
            guard let reply = hook("set", id, command, keystroke) else { return false }
            defer { free(reply) }
            return String(cString: reply) == "1"
        }
    }
}

/// Recording a shortcut and saving the result. `save` persists the whole override table and returns what was stored; the
/// menu changes only after it succeeds.
@MainActor
final class ChromiumShortcutModel: ObservableObject {
    struct Pending: Equatable { let id: String; let binding: KeyBinding; let other: String }
    let registry: ShortcutRegistry
    @Published private(set) var overrides: [String: KeyBinding]
    @Published private(set) var recording: String?
    @Published var pending: Pending?
    @Published var problem: String?
    @Published var query = ""
    /// The extension commands of the window the editor was opened from; nil when the engine cannot list them.
    @Published private(set) var extensionCommands: [ChromiumExtensionCommand]?
    /// Why a recorded extension shortcut was refused, by row.
    @Published private(set) var rowProblems: [String: String] = [:]
    private(set) var engine: ChromiumExtensionEngine
    private let save: ([String: KeyBinding]) throws -> [String: KeyBinding]
    private var monitor: Any?

    init(registry: ShortcutRegistry, overrides: [String: KeyBinding], save: @escaping ([String: KeyBinding]) throws -> [String: KeyBinding],
         engine: ChromiumExtensionEngine = .unavailable) {
        self.registry = registry; self.overrides = overrides; self.save = save; self.engine = engine
        extensionCommands = engine.list()
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }

    func reload(_ stored: [String: KeyBinding], engine: ChromiumExtensionEngine? = nil) {
        overrides = stored
        if let engine { stop(); self.engine = engine; rowProblems = [:] }
        reloadExtensions()
    }

    /// Reads the engine's list again (the window's profile may have gained or lost extensions, or another window changed one).
    func reloadExtensions() { extensionCommands = engine.list() }

    /// Row identity for an extension command in the shared recorder, and back.
    static func rowID(_ command: ChromiumExtensionCommand) -> String { "ext:" + command.key }
    func extensionCommand(rowID id: String) -> ChromiumExtensionCommand? {
        guard id.hasPrefix("ext:") else { return nil }
        return extensionCommands?.first { Self.rowID($0) == id }
    }

    func start(_ id: String) {
        stop()
        recording = id; problem = nil; pending = nil; rowProblems[id] = nil
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.recording != nil else { return event }
                self.handle(event)
                return nil
            }
        }
    }

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil; recording = nil
    }

    func handle(_ event: NSEvent) {
        guard let id = recording else { return }
        if event.keyCode == 53 { stop(); return }                                   // Escape
        if event.keyCode == 51 || event.keyCode == 117 {                             // Delete
            stop()
            if let target = extensionCommand(rowID: id) { clear(target) } else { commit(.none, to: id) }
            return
        }
        guard let binding = ShortcutRegistry.binding(from: event) else { return }
        handle(binding, for: id)
    }

    /// A recorded binding: refused with a reason, applied, or held for confirmation when another command uses it.
    func handle(_ binding: KeyBinding, for id: String) {
        if let target = extensionCommand(rowID: id) { assign(binding, to: target); return }
        if let problem = binding.problem { self.problem = problem; return }
        stop()
        let effective = ShortcutOverrides.effective(defaults: registry.defaults, overrides: overrides)
        if let other = ShortcutOverrides.conflict(for: binding, assigningTo: id, in: effective) { pending = Pending(id: id, binding: binding, other: other) }
        else { commit(binding, to: id) }
    }

    /// An extension command's recorded binding: refused in its row with a reason (recording continues), or handed to the
    /// engine, which binds it at once, with no relaunch. Flare's own shortcuts and other extension commands are not replaced.
    func assign(_ binding: KeyBinding, to target: ChromiumExtensionCommand) {
        let row = Self.rowID(target)
        let flare = registry.entries.filter { !$0.binding.isNone }.map { (title: ChromiumShortcuts.displayTitle($0), binding: $0.binding) }
        switch ChromiumExtensionShortcut.validate(binding, for: target, flare: flare, commands: extensionCommands ?? []) {
        case .failure(let refusal): rowProblems[row] = refusal.message
        case .success(let text):
            stop()
            if engine.set(target.id, target.command, text) { rowProblems[row] = nil } else { rowProblems[row] = "Chrome did not accept this shortcut." }
            reloadExtensions()
        }
    }

    /// Removes an extension command's shortcut.
    func clear(_ target: ChromiumExtensionCommand) {
        let row = Self.rowID(target)
        rowProblems[row] = engine.set(target.id, target.command, "") ? nil : "Chrome did not remove this shortcut."
        reloadExtensions()
    }

    func commit(_ binding: KeyBinding, to id: String) {
        pending = nil; problem = nil
        persist(ShortcutOverrides.assigning(binding, to: id, defaults: registry.defaults, overrides: overrides))
    }
    func reset(_ id: String) { var next = overrides; next[id] = nil; persist(next) }
    func restoreDefaults() { stop(); persist([:]) }

    private func persist(_ next: [String: KeyBinding]) {
        do {
            let stored = try save(next)
            overrides = stored
            registry.apply(stored)
        } catch { problem = error.localizedDescription }
    }
}

@MainActor
final class ChromiumShortcutsWindow: NSObject, NSWindowDelegate {
    let window: NSWindow
    let model: ChromiumShortcutModel
    init(model: ChromiumShortcutModel) {
        self.model = model
        window = PanelChrome.make(.list, theme: PanelSpaceTheme.active())
        super.init()
        window.title = ChromiumShortcutsCopy.title
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = PanelWindow.hosting(ChromiumShortcutEditor(model: model))
        themeObserver = PanelChrome.followSpaceTheme(window)
        ChromiumKeyLoop.configure(window)
    }
    private var themeObserver: Any?
    func windowDidBecomeKey(_ notification: Notification) { model.reloadExtensions() }
    func windowWillClose(_ notification: Notification) {
        model.stop()
        ChromiumShortcuts.didClose(self)
    }
}

struct ChromiumShortcutEditor: View {
    static func name(of id: String, in registry: ShortcutRegistry) -> String {
        registry.entries.first { $0.id == id }.map(ChromiumShortcuts.displayTitle) ?? id
    }
    @ObservedObject var model: ChromiumShortcutModel
    @ObservedObject var registry: ShortcutRegistry
    init(model: ChromiumShortcutModel) { self.model = model; registry = model.registry }

    private var groups: [(menu: String, entries: [ShortcutRegistry.Entry])] {
        let needle = model.query.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [(String, [ShortcutRegistry.Entry])] = []
        for entry in registry.entries where needle.isEmpty || ChromiumShortcuts.displayTitle(entry).lowercased().contains(needle)
            || entry.binding.display.lowercased().contains(needle) || entry.menu.lowercased().contains(needle) {
            if let index = out.firstIndex(where: { $0.0 == entry.menu }) { out[index].1.append(entry) } else { out.append((entry.menu, [entry])) }
        }
        return out
    }

    /// The extension commands that match the search, grouped by extension in the engine's order.
    private var extensionGroups: [(id: String, name: String, commands: [ChromiumExtensionCommand])] {
        let needle = model.query.trimmingCharacters(in: .whitespaces).lowercased()
        var out: [(id: String, name: String, commands: [ChromiumExtensionCommand])] = []
        for command in model.extensionCommands ?? [] where needle.isEmpty || command.title.lowercased().contains(needle)
            || command.extName.lowercased().contains(needle) || (command.shortcutDisplay ?? "").lowercased().contains(needle) || "extensions".contains(needle) {
            if let index = out.firstIndex(where: { $0.id == command.id }) { out[index].commands.append(command) }
            else { out.append((command.id, command.extName, [command])) }
        }
        return out
    }

    @ViewBuilder private func extensionRow(_ command: ChromiumExtensionCommand) -> some View {
        let row = ChromiumShortcutModel.rowID(command)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(command.title).font(PanelKitType.rowTitle)
                Spacer(minLength: 8)
                if command.shortcutDisplay != nil {
                    Button { model.clear(command) } label: { Image(systemName: "xmark.circle") }
                        .buttonStyle(PanelActionStyle(kind: .plain, compact: true)).help("Remove this shortcut").accessibilityLabel("Remove the shortcut for \(command.title)")
                }
                Button { model.start(row) } label: {
                    if model.recording == row { Text("Type shortcut…") }
                    else if let shortcut = command.shortcutDisplay { Text(shortcut) }
                    else { Text("Add Shortcut") }
                }
                .buttonStyle(PanelChipStyle(active: model.recording == row, placeholder: command.shortcutDisplay == nil))
                .help("Click, then press the new shortcut. Delete removes it; Escape cancels.")
            }
            if let reason = model.rowProblems[row] {
                Text(reason).font(PanelKitType.help).foregroundStyle(PanelInk.danger).fixedSize(horizontal: false, vertical: true)
            }
        }
        .modifier(ChromiumShortcutRowLayout())
    }

    private func entryRow(_ entry: ShortcutRegistry.Entry) -> some View {
        HStack(spacing: 8) {
            Text(ChromiumShortcuts.displayTitle(entry)).font(PanelKitType.rowTitle)
            Spacer(minLength: 8)
            if !entry.isDefault {
                Button { model.reset(entry.id) } label: { Image(systemName: "arrow.uturn.backward") }
                    .buttonStyle(PanelActionStyle(kind: .plain, compact: true)).help("Use the default shortcut").accessibilityLabel("Use the default shortcut for \(ChromiumShortcuts.displayTitle(entry))")
            }
            Button { model.start(entry.id) } label: {
                if model.recording == entry.id { Text("Type shortcut…") }
                else if entry.binding.isNone { Text("Add Shortcut") }
                else { Text(entry.binding.display) }
            }
            .buttonStyle(PanelChipStyle(active: model.recording == entry.id, placeholder: entry.binding.isNone))
            .help("Click, then press the new shortcut. Delete removes it; Escape cancels.")
            .accessibilityLabel("\(ChromiumShortcuts.displayTitle(entry)) shortcut")
        }
        .modifier(ChromiumShortcutRowLayout())
    }

    private func conflict(_ pending: ChromiumShortcutModel.Pending) -> some View {
        PanelGroup {
            PanelItemRow(title: "\(pending.binding.display) is already used",
                         subtitle: "“\(Self.name(of: pending.other, in: registry))” uses it. Use it for “\(Self.name(of: pending.id, in: registry))” instead?",
                         symbol: "exclamationmark.triangle") {
                HStack(spacing: 8) {
                    Button("Cancel") { model.pending = nil }
                        .buttonStyle(PanelActionStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                    Button("Replace") { model.commit(pending.binding, to: pending.id) }
                        .buttonStyle(PanelActionStyle(kind: .primary)).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, 12)
        .panelAppear()
        // Escape cancels the pending replacement; it must not fall through and close the window.
        .onExitCommand { model.pending = nil }
    }

    /// Restore Default Shortcuts, behind a confirmation (Cancel is the default; Return and Escape never restore).
    private var restoreButton: some View {
        Button("Restore Default Shortcuts") {
            PanelConfirmation(title: ChromiumShortcutsCopy.restoreTitle, message: ChromiumShortcutsCopy.restoreMessage(count: model.overrides.count),
                              confirmTitle: "Restore").ask { model.restoreDefaults() }
        }
        .buttonStyle(PanelActionStyle(kind: .destructive)).disabled(model.overrides.isEmpty)
    }

    private var header: some View {
        VStack(spacing: 0) {
            PanelTitleBar(title: ChromiumShortcutsCopy.title, subtitle: ChromiumShortcutsCopy.subtitle, symbol: "command")
            PanelSearchField(placeholder: "Search shortcuts", label: "Search shortcuts", text: $model.query)
                .padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, 14)
        }
        .accessibilitySortPriority(3)
    }

    /// Every menu is the same kind of group: a heading, then one card of rows with hairlines between them. With `inline` (the
    /// Settings pane) the extension groups are replaced by a pointer to the window that owns the engine connection.
    @ViewBuilder private func groupViews(inline: Bool) -> some View {
                ForEach(groups, id: \.menu) { group in
                    PanelGroup(title: group.menu) {
                        ForEach(Array(group.entries.enumerated()), id: \.element.id) { index, entry in
                            if index > 0 { PanelGroupDivider(tiled: false) }
                            entryRow(entry)
                        }
                    }
                }
                if inline {
                    if model.query.isEmpty { PanelGroup(title: "Extensions") { PanelHelpText(ChromiumShortcutsCopy.inlineExtensionsNote).modifier(ChromiumShortcutRowLayout()) } }
                } else if let note = ChromiumShortcutsCopy.extensionsNote(available: model.extensionCommands != nil, hasCommands: !extensionGroups.isEmpty, searching: !model.query.isEmpty) {
                    PanelGroup(title: "Extensions") { PanelHelpText(note).modifier(ChromiumShortcutRowLayout()) }
                }
                ForEach(inline ? [] : extensionGroups, id: \.id) { group in
                    PanelGroup(title: "Extensions · " + group.name) {
                        ForEach(Array(group.commands.enumerated()), id: \.element.key) { index, command in
                            if index > 0 { PanelGroupDivider(tiled: false) }
                            extensionRow(command)
                        }
                    }
                }
                if groups.isEmpty && (inline || extensionGroups.isEmpty) {
                    PanelEmptyBlock(symbol: "magnifyingglass", title: "No matching shortcuts", message: "Nothing matches “\(model.query)”. Try a menu name or a key.")
                }
    }

    private var list: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: PanelKitMetric.groupGap) { groupViews(inline: false) }
                .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 2).padding(.bottom, PanelKitMetric.gutter)
        }
    }

    /// The searchable list inside another scrolling view (the Settings pane): search, the conflict and problem notices, every
    /// group and the restore button, with no window chrome of its own.
    var inlineContent: some View {
        VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
            PanelHelpText(ChromiumShortcutsCopy.subtitle)
            PanelSearchField(placeholder: "Search shortcuts", label: "Search shortcuts", text: $model.query)
            if let pending = model.pending { conflict(pending).padding(.horizontal, -PanelKitMetric.gutter).padding(.bottom, -12) }
            if let problem = model.problem { PanelNotice(kind: .warning, text: problem) }
            groupViews(inline: true)
            HStack {
                Spacer()
                restoreButton
            }
        }
        .panelAnimation(model.pending)
        .panelAnimation(model.problem)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let pending = model.pending { conflict(pending) }
            if let problem = model.problem {
                PanelNotice(kind: .warning, text: problem).padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, 12)
            }
            list
            HStack {
                Spacer()
                restoreButton
            }
            .padding(.horizontal, PanelKitMetric.gutter).padding(.vertical, 12)
        }
        .panelSpaceThemedRoot()
        .panelAnimation(model.pending)
        .panelAnimation(model.problem)
    }
}

/// The padding and height of a shortcut row inside its group card.
private struct ChromiumShortcutRowLayout: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 6)
            .frame(maxWidth: .infinity, minHeight: PanelKitMetric.row, alignment: .leading)
    }
}

/// The Shortcuts window's words, pure.
enum ChromiumShortcutsCopy {
    static let title = "Keyboard Shortcuts"
    static let subtitle = "Click a shortcut, then press the new keys. Delete removes it; Escape cancels."
    static let restoreTitle = "Restore default shortcuts?"
    static func restoreMessage(count: Int) -> String {
        "Removes your \(count == 1 ? "1 custom shortcut" : "\(count) custom shortcuts") and returns every command to its default key."
    }
    /// In the Settings pane, which has no connection to the engine's extension commands.
    static let inlineExtensionsNote = "Extension shortcuts are edited in the Keyboard Shortcuts window."

    /// The line in the Extensions group when there is nothing to list; nil while searching or when commands are listed.
    static func extensionsNote(available: Bool, hasCommands: Bool, searching: Bool) -> String? {
        if searching || hasCommands { return nil }
        return available ? "No installed extension has commands." : "Extension shortcuts need Flare’s patched Chromium engine."
    }
}
