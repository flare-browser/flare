import AppKit
import SwiftUI

// The Create a Space panel, adapted from the WebKit `NewSpacePanel` to the Chromium snapshot and
// action contract. No @State; macOS 13.

/// Create a Space panel geometry and colours.
enum ChromiumNewSpaceMetrics {
    /// Name field 36 pt, profile and theme rows 37 pt, 8 pt between rows.
    static let nameRowHeight: CGFloat = 36
    static let profileRowHeight: CGFloat = 37
    static let themeRowHeight: CGFloat = 37
    static let rowGap: CGFloat = 8
    static let rowRadius: CGFloat = 10
    /// Rows are the sidebar under 8% white (name field #212035 over the #0f0d24 sidebar).
    static let rowFill: Double = 0.08
    /// The illustration: about 70 pt wide and 43 pt high, its top 85 pt below the window's top edge.
    static let illustrationHeight: CGFloat = 43
    static let illustrationTop: CGFloat = 85
    /// Where the panel's content starts below the window's top: the sidebar's top inset, its 30 pt top row and 8 pt gap.
    static var contentTop: CGFloat { ChromiumWindowMetrics.inset + 30 + 8 }
    static var headerPadding: CGFloat { max(0, illustrationTop - contentTop) }
    static let titleSize: CGFloat = 16
    /// Create Space 36 pt; disabled it is a dim indigo (#18197A, label #5E62D8); Cancel 13 pt at 85% in a 28 pt target
    /// (it was 70%, which is too faint to find with the pointer or the keyboard).
    static let buttonHeight: CGFloat = 36
    static let disabledButton = "#18197A"
    static let disabledLabel = "#5E62D8"
    static let cancelSize: CGFloat = 13
    static let cancelOpacity: Double = 0.85
    /// Smallest target of any control in the panel (`PanelKitMetric.control`).
    static let target: CGFloat = PanelKitMetric.control
    /// The profile chip: 24 pt high, 12 pt bold.
    static let chipHeight: CGFloat = 24
    static let chipFont: CGFloat = 12
    /// The emoji well inside the 36 pt name row.
    static let iconWell: CGFloat = 24
    static let namePlaceholder = "Space name…"
    /// The name field's caret: the warm accent used there.
    static let caret = NSColor.systemOrange
}

/// Which profile a new Space uses. `window` sends no profile field, so native picks the window's profile.
enum ChromiumProfileChoice: Equatable {
    case window, defaultProfile, profile(UUID)
}

/// The theme a new Space starts with: none (the app default), one of Flare's colours, a preset, or one the person designed
/// in the compact picker (all colour stops, appearance, intensity, grain and finish travel with it).
enum ChromiumNewSpaceTheme: Equatable {
    case none
    case color(WorkspaceColor)
    case preset(String)
    case custom(WorkspaceTheme)

    /// Where the designer starts when nothing was chosen yet: two soft colours as a gradient, so every control has an effect.
    static let customStart = WorkspaceTheme(primary: "#8F61D9", secondary: "#DB7093", intensity: 0.5, finish: .gradient)

    var isCustom: Bool { if case .custom = self { return true } else { return false } }

    /// Vivid companions of `WorkspaceColor` for the colour dots (the WebKit app's `WorkspaceColor.color`, as hex).
    static func hex(_ color: WorkspaceColor) -> String {
        switch color {
        case .blue: return "#4080FF"
        case .purple: return "#8C61F2"
        case .pink: return "#FF669E"
        case .red: return "#F24D4D"
        case .orange: return "#FF9933"
        case .yellow: return "#F2C733"
        case .green: return "#4DBF66"
        case .teal: return "#33B8BF"
        case .gray: return "#8C919E"
        }
    }

    /// `hex` mixed toward black by `amount` (0...1); unparseable input comes back unchanged.
    static func darker(_ hex: String, by amount: Double) -> String {
        guard let rgb = WorkspaceTheme.rgb(hex) else { return hex }
        let keep = 1 - min(1, max(0, amount))
        func channel(_ value: Double) -> Int { Int((min(1, max(0, value * keep)) * 255).rounded()) }
        return String(format: "#%02X%02X%02X", channel(rgb.r), channel(rgb.g), channel(rgb.b))
    }

    /// What the window shows while a Space is drafted and no theme is chosen yet: a deep navy, as the draft is (sidebar
    /// #0c0d24 to #130d23). Drawn as one solid wash at 95% over the dark base, which renders about #0D0E24; the page card adds
    /// `ChromiumWindowMetrics.draftWash` white on top (about #26263A). Preview only: Create Space still sends
    /// no theme for this choice, as before.
    static let draftSurface: WorkspaceTheme = {
        func point(_ n: Int, _ y: Double, _ hex: String) -> ThemeColorPoint {
            ThemeColorPoint(id: UUID(uuidString: String(format: "52415954-D4AF-4000-8000-%012d", n)) ?? UUID(), x: 0.5, y: y, hex: hex)
        }
        return WorkspaceTheme(points: [point(0, 0, "#0C0D24"), point(1, 1, "#130D23")], intensity: 0.76, finish: .solid, appearance: .dark)
    }()

    /// The name the theme row shows for the choice.
    var title: String {
        switch self {
        case .none: return "App Default"
        case .color(let color): return color.rawValue.capitalized
        case .preset(let id): return WorkspaceTheme.presets.first { $0.id == id }?.name ?? "Theme"
        case .custom: return "Custom"
        }
    }

    var theme: WorkspaceTheme? {
        switch self {
        case .none: return nil
        case .color(let color):
            let hex = Self.hex(color)
            return WorkspaceTheme(primary: hex, secondary: Self.darker(hex, by: 0.35), intensity: 0.5, finish: .gradient)
        case .preset(let id): return WorkspaceTheme.presets.first { $0.id == id }?.theme
        case .custom(let theme): return theme.sanitized()
        }
    }
}

// MARK: Saved custom themes

/// One theme the person designed and kept.
struct ChromiumSavedTheme: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var theme: WorkspaceTheme
}

/// The saved list's rules, free of storage: at most `limit`, no duplicates, names that stay unique.
enum ChromiumCustomThemes {
    static let key = "flare.customThemes"
    static let limit = 12
    enum AddResult: Equatable { case added, duplicate, full }

    static func adding(_ theme: WorkspaceTheme, to list: [ChromiumSavedTheme], id: UUID = UUID()) -> (list: [ChromiumSavedTheme], result: AddResult) {
        let theme = theme.sanitized()
        if list.contains(where: { $0.theme == theme }) { return (list, .duplicate) }
        if list.count >= limit { return (list, .full) }
        return (list + [ChromiumSavedTheme(id: id, name: nextName(in: list), theme: theme)], .added)
    }

    static func removing(_ id: UUID, from list: [ChromiumSavedTheme]) -> [ChromiumSavedTheme] { list.filter { $0.id != id } }

    /// "Custom 1", "Custom 2", ...: the first number no saved theme uses.
    static func nextName(in list: [ChromiumSavedTheme]) -> String {
        let used = Set(list.map(\.name))
        return (1...(limit + 1)).lazy.map { "Custom \($0)" }.first { !used.contains($0) } ?? "Custom"
    }

    private struct Lossy: Decodable {
        let value: ChromiumSavedTheme?
        init(from decoder: Decoder) throws { value = try? ChromiumSavedTheme(from: decoder) }
    }

    /// Stored bytes to a list. An unreadable entry is skipped, unreadable bytes give an empty list, and a list longer than the
    /// limit or holding the same theme twice is trimmed.
    static func decode(_ data: Data?) -> [ChromiumSavedTheme] {
        guard let data, let stored = try? JSONDecoder().decode([Lossy].self, from: data) else { return [] }
        var list: [ChromiumSavedTheme] = []
        for entry in stored.compactMap(\.value) where list.count < limit && !list.contains(where: { $0.id == entry.id || $0.theme == entry.theme }) {
            list.append(entry)
        }
        return list
    }

    static func encode(_ list: [ChromiumSavedTheme]) -> Data? { try? JSONEncoder().encode(list) }
}

/// The saved list in UserDefaults under `flare.customThemes`.
@MainActor
final class ChromiumCustomThemeStore: ObservableObject {
    static let shared = ChromiumCustomThemeStore()
    @Published private(set) var themes: [ChromiumSavedTheme]
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        themes = ChromiumCustomThemes.decode(defaults.data(forKey: ChromiumCustomThemes.key))
    }

    @discardableResult
    func save(_ theme: WorkspaceTheme) -> ChromiumCustomThemes.AddResult {
        let next = ChromiumCustomThemes.adding(theme, to: themes)
        if next.result == .added { themes = next.list; persist() }
        return next.result
    }

    func delete(_ id: UUID) {
        let next = ChromiumCustomThemes.removing(id, from: themes)
        guard next != themes else { return }
        themes = next
        persist()
    }

    func contains(_ theme: WorkspaceTheme) -> Bool { themes.contains { $0.theme == theme.sanitized() } }

    private func persist() {
        if let data = ChromiumCustomThemes.encode(themes) { defaults.set(data, forKey: ChromiumCustomThemes.key) }
    }
}

/// What the panel is building, as plain values: everything Create Space sends. Nothing exists until it is sent.
struct ChromiumNewSpaceFields: Equatable {
    var name = ""
    /// One emoji, or a Flare glyph; choosing one clears the other.
    private(set) var icon: String?
    private(set) var glyph: WorkspaceGlyph?
    var theme = ChromiumNewSpaceTheme.none
    var profile = ChromiumProfileChoice.window

    mutating func setIcon(_ value: String?) { icon = value; if value != nil { glyph = nil } }
    mutating func setGlyph(_ value: WorkspaceGlyph?) { glyph = value; if value != nil { icon = nil } }

    var cleanName: String? { SessionSanitizer.cleanName(name) }
    /// The chosen emoji passes the store's own check (one grapheme), or there is none.
    var iconIsValid: Bool { icon == nil || SessionSanitizer.cleanIcon(icon) != nil }
    var canCreate: Bool { cleanName != nil && iconIsValid }
    /// Nothing typed or chosen yet, so closing the panel loses nothing.
    var isPristine: Bool { name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && icon == nil && glyph == nil && theme == .none && profile == .window }

    /// The `createWorkspace` request, or nil while the name is empty or the icon is not one emoji. A profile no longer
    /// in `profiles` falls back to the window's (the owner refuses unknown profiles).
    func request(profiles: [ChromiumProfiles.Profile]) -> ChromiumSidebarAction? {
        guard let name = cleanName, iconIsValid else { return nil }
        var action = ChromiumSidebarAction(operation: .createWorkspace)
        action.name = name
        action.icon = SessionSanitizer.cleanIcon(icon)
        action.glyph = glyph
        action.theme = theme.theme
        switch profile {
        case .window: break
        case .defaultProfile: action.defaultProfile = true
        case .profile(let id): if profiles.contains(where: { $0.id == id }) { action.profile = id }
        }
        return action
    }

    /// The name the profile chip shows.
    func profileName(profiles: [ChromiumProfiles.Profile], windowProfile: UUID?) -> String {
        let id: UUID?
        switch profile {
        case .window: id = windowProfile
        case .defaultProfile: id = nil
        case .profile(let chosen): id = chosen
        }
        return id.flatMap { id in profiles.first { $0.id == id }?.name } ?? ProfileDocument.defaultName
    }
}

/// The panel's draft: the fields plus which pickers are open. `preview` tells the window which theme to draw.
@MainActor
final class ChromiumNewSpaceDraft: ObservableObject {
    @Published var fields = ChromiumNewSpaceFields() { didSet { if oldValue.theme != fields.theme { preview?(fields.theme.theme) } } }
    @Published var showsIcons = false
    @Published var showsProfileInfo = false
    /// The compact picker, while the person is designing their own theme; nil when it is collapsed.
    @Published private(set) var picker: ThemePickerDraft?
    /// A saved theme the person pressed and held: its delete badge shows.
    @Published var pendingDelete: UUID?
    let store: ChromiumCustomThemeStore
    var preview: ((WorkspaceTheme?) -> Void)?
    /// Live updates to the window while a handle is dragged are spaced at least this far apart; the drag's end always lands.
    var liveInterval: TimeInterval = 1.0 / 30
    private var lastLive = Date.distantPast
    private var lastEscape = Date.distantPast

    init(store: ChromiumCustomThemeStore? = nil) { self.store = store ?? .shared }

    var pickerOpen: Bool { picker != nil }

    static let emoji = ["🏠", "💼", "🎓", "🧪", "🎨", "🎵", "🎮", "📚", "✈️", "🛒", "💡", "🧘", "🍳", "📈", "🛠️", "🌿", "⭐️", "🔥", "🌙", "❤️"]
    static let glyphs: [WorkspaceGlyph] = [.home, .work, .code, .study, .read, .design, .music, .game, .shop, .travel, .idea, .heart, .star, .bolt, .globe]

    // MARK: Theme choice

    /// A quick swatch or preset. An open designer restarts from it (App Default collapses the designer).
    func choose(_ choice: ChromiumNewSpaceTheme) {
        pendingDelete = nil
        fields.theme = choice
        if picker == nil { return }
        if let theme = choice.theme { makePicker(from: theme) } else { picker = nil }
    }

    /// Shows the designer, starting from the current choice, and makes the Space's theme custom.
    func openCustom() {
        pendingDelete = nil
        makePicker(from: fields.theme.theme ?? ChromiumNewSpaceTheme.customStart)
        if let picker { fields.theme = .custom(picker.theme) }
    }

    /// Collapses the designer; the theme stays as designed.
    func closeCustom() { picker = nil }

    func toggleCustom() { if picker == nil { openCustom() } else { closeCustom() } }

    private func makePicker(from theme: WorkspaceTheme) {
        let next = ThemePickerDraft(theme: theme, inherited: nil, monochromeActive: false,
                                    save: { [weak self] theme in if let theme { self?.setCustom(theme, live: false) }; return true })
        next.onChange = { [weak self] theme in self?.setCustom(theme, live: true) }
        next.onSettle = { [weak self] theme in self?.setCustom(theme, live: false) }  // a throttled last value must not be lost
        picker = next
    }

    /// The picker's theme becomes the Space's. A live update (mid-drag) is spaced by `liveInterval`; a commit is not.
    func setCustom(_ theme: WorkspaceTheme, live: Bool, now: Date = Date()) {
        if live {
            guard now.timeIntervalSince(lastLive) >= liveInterval else { return }
            lastLive = now
        }
        let next = ChromiumNewSpaceTheme.custom(theme)
        if fields.theme != next { fields.theme = next }
    }

    /// Keeps the theme being designed in the saved list. A theme already saved or a full list changes nothing.
    @discardableResult
    func saveCustom() -> ChromiumCustomThemes.AddResult {
        guard case .custom(let theme) = fields.theme else { return .duplicate }
        return store.save(theme)
    }

    func choose(saved: ChromiumSavedTheme) { choose(.custom(saved.theme)) }

    /// Tap, Space or Return on a saved theme: dismisses its delete badge when shown, otherwise uses the theme.
    func activate(saved: ChromiumSavedTheme) {
        if pendingDelete == saved.id { pendingDelete = nil } else { choose(saved: saved) }
    }

    func deleteSaved(_ id: UUID) {
        store.delete(id)
        if pendingDelete == id { pendingDelete = nil }
    }

    enum EscapeOutcome: Equatable { case collapsedPicker, cancelPanel, ignored }

    /// Escape collapses the designer first and the panel second. Two routes (the key shortcut and the responder chain) can
    /// deliver one key press, so a second call within 50 ms does nothing.
    func escape(now: Date = Date()) -> EscapeOutcome {
        guard now.timeIntervalSince(lastEscape) > 0.05 else { return .ignored }
        lastEscape = now
        if pendingDelete != nil { pendingDelete = nil; return .collapsedPicker }
        if picker != nil { picker = nil; return .collapsedPicker }
        return .cancelPanel
    }

    /// Two colours for the illustration and the Create button, from the chosen theme (else Flare's default pair).
    var tint: [Color] {
        if let theme = fields.theme.theme {
            let colors = theme.points.prefix(2).map { WorkspaceTheme.color($0.hex) }
            return colors.count == 2 ? colors : [colors.first ?? .accentColor, colors.first ?? .accentColor]
        }
        return [WorkspaceTheme.color(WorkspaceTheme.defaultPrimary), WorkspaceTheme.color(WorkspaceTheme.defaultSecondary)]
    }
}

/// Create a Space, in the sidebar: an illustration tinted with the draft theme, the name with its icon, the profile and
/// a theme. Return creates; Escape or Cancel goes back to the tabs.
struct ChromiumNewSpacePanel: View {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var draft: ChromiumNewSpaceDraft
    let layout: ChromiumSidebarLayout
    @FocusState private var nameFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: ChromiumNewSpaceMetrics.rowGap) {
                    ChromiumNewSpaceHeader(draft: draft).padding(.top, max(0, ChromiumNewSpaceMetrics.headerPadding - Self.fadeEdge)).padding(.bottom, 10)
                    nameRow
                    if draft.showsIcons { ChromiumNewSpaceIconGrid(draft: draft).transition(Self.reveal) }
                    ChromiumNewSpaceThemeRow(draft: draft, create: model.createNewSpace)
                }.padding(.horizontal, 2).padding(.vertical, Self.fadeEdge)
            }.scrollIndicators(.hidden).sidebarScrollEdges(Self.fadeEdge)
            ChromiumNewSpaceFooter(draft: draft, create: model.createNewSpace, cancel: model.cancelNewSpace, escape: escape)
        }
        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: draft.showsIcons)
        .onExitCommand { escape() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Create a Space")
    }

    static let reveal = AnyTransition.opacity.combined(with: .scale(scale: 0.96, anchor: .top))
    /// The scroll view's fade at each end; the content adds the same padding, so the measured top of the illustration stays.
    static let fadeEdge: CGFloat = 6

    /// Escape: the designer (or a pending delete) collapses first; only then does the panel close.
    private func escape() {
        if draft.escape() == .cancelPanel { model.cancelNewSpace() }
    }

    private var nameRow: some View {
        HStack(spacing: 8) {
            Button { draft.showsIcons.toggle() } label: { ChromiumNewSpaceIconWell(fields: draft.fields, open: draft.showsIcons) }
                .buttonStyle(SidebarPressStyle(reduced: reduced)).flareFocusRing(radius: 9).help("Choose an emoji or icon")
                .accessibilityLabel(draft.fields.icon.map { "Icon \($0)" } ?? draft.fields.glyph.map { "Icon \($0.title)" } ?? "Choose an icon")
            TextField(ChromiumNewSpaceMetrics.namePlaceholder, text: $draft.fields.name)
                .textFieldStyle(.plain).font(.system(size: 14, weight: .medium)).focused($nameFocused)
                .tint(Color(nsColor: ChromiumNewSpaceMetrics.caret))
                .onSubmit { if draft.fields.canCreate { model.createNewSpace() } }
                .accessibilityLabel("Space name")
                .background(FocusNameField { nameFocused = false; nameFocused = true })
                .background(ChromiumCaretTint(active: nameFocused))
        }
        .newSpaceRow(height: ChromiumNewSpaceMetrics.nameRowHeight)
        // Focus lands in the name field when the panel opens, whichever way it was opened.
        .onAppear { nameFocused = true }
    }
}

/// Colours the window's shared field editor caret while the name field has focus, and puts the old colour back after, so
/// other fields of the window keep theirs.
private struct ChromiumCaretTint: NSViewRepresentable {
    let active: Bool
    final class Probe: NSView {
        weak var editor: NSTextView?
        var previous: NSColor?
        func apply(_ active: Bool) {
            if active, editor == nil, let text = window?.firstResponder as? NSTextView {
                editor = text; previous = text.insertionPointColor
                text.insertionPointColor = ChromiumNewSpaceMetrics.caret
            } else if !active { restore() }
        }
        func restore() {
            if let editor, let previous { editor.insertionPointColor = previous }
            editor = nil; previous = nil
        }
    }
    func makeNSView(context: Context) -> Probe { Probe() }
    func updateNSView(_ view: Probe, context: Context) {
        let active = active
        // Focus lands a moment after the state says so; apply on the next turn of the main queue.
        DispatchQueue.main.async { view.apply(active) }
    }
    static func dismantleNSView(_ view: Probe, coordinator: ()) { view.restore() }
}

/// The dashed square that opens the icon picker; it shows the chosen emoji or glyph.
private struct ChromiumNewSpaceIconWell: View {
    let fields: ChromiumNewSpaceFields
    let open: Bool
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let empty = fields.icon == nil && fields.glyph == nil
        let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
        Group {
            if let icon = fields.icon { Text(icon).font(.system(size: 15)) }
            else if let glyph = fields.glyph { Image(systemName: glyph.symbol).font(.system(size: 13, weight: .medium)) }
            else { Image(systemName: "face.smiling").font(.system(size: 13, weight: .regular)).foregroundStyle(.secondary) }
        }
        .frame(width: ChromiumNewSpaceMetrics.iconWell, height: ChromiumNewSpaceMetrics.iconWell)
        .background(shape.fill(Color.primary.opacity(open ? 0.16 : hover.on ? 0.12 : 0.06)))
        .overlay(shape.strokeBorder(Color.primary.opacity(empty ? 0.3 : 0.16), style: StrokeStyle(lineWidth: 1, dash: empty ? [3, 2] : [])))
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
    }
}

/// Flare's own artwork for "separate sets of tabs": three cards fanned out, the front one in the draft's colours.
private struct ChromiumNewSpaceHeader: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        VStack(spacing: 8) {
            ZStack {
                card(symbol: "book.closed", rotation: -12, offset: -18, front: false)
                card(symbol: "briefcase", rotation: 12, offset: 18, front: false)
                card(symbol: nil, rotation: 0, offset: 0, front: true)
            }
            .frame(height: ChromiumNewSpaceMetrics.illustrationHeight)
            .animation(reduced ? nil : .spring(response: 0.45, dampingFraction: 0.8), value: draft.fields.theme)
            .accessibilityHidden(true)
            Text("Create a Space").font(.system(size: ChromiumNewSpaceMetrics.titleSize, weight: .semibold))
            Text("Keep work, home and side projects in tabs of their own.")
                .font(.system(size: 12)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 10)
        }
    }

    private func card(symbol: String?, rotation: Double, offset: CGFloat, front: Bool) -> some View {
        let tint = draft.tint
        let fill: AnyShapeStyle = front ? AnyShapeStyle(LinearGradient(colors: tint, startPoint: .topLeading, endPoint: .bottomTrailing)) : AnyShapeStyle(Color.white.opacity(0.92))
        // Three 30x38 cards fanned to about 70 pt wide inside the 43 pt band.
        return RoundedRectangle(cornerRadius: 6, style: .continuous).fill(fill)
            .frame(width: 30, height: 38)
            .overlay { cardMark(symbol: symbol, front: front, tint: tint[0]) }
            .shadow(color: .black.opacity(0.25), radius: 3, y: 1.5)
            .rotationEffect(.degrees(rotation))
            .offset(x: offset, y: front ? 0 : 2)
    }

    @ViewBuilder private func cardMark(symbol: String?, front: Bool, tint: Color) -> some View {
        if let symbol { Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(tint) }
        else if let icon = draft.fields.icon { Text(icon).font(.system(size: 16)) }
        else { Image(systemName: draft.fields.glyph?.symbol ?? "macwindow").font(.system(size: 13, weight: .medium)).foregroundStyle(.white) }
    }
}

private struct ChromiumNewSpaceIconGrid: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 5), spacing: 4) {
                ForEach(ChromiumNewSpaceDraft.glyphs, id: \.self) { glyph in
                    choice(selected: draft.fields.glyph == glyph, label: glyph.title) {
                        Image(systemName: glyph.symbol).font(.system(size: 13, weight: .medium))
                    } action: { draft.fields.setGlyph(glyph); draft.showsIcons = false }
                }
                ForEach(ChromiumNewSpaceDraft.emoji, id: \.self) { emoji in
                    choice(selected: draft.fields.icon == emoji, label: emoji) {
                        Text(emoji).font(.system(size: 16))
                    } action: { draft.fields.setIcon(emoji); draft.showsIcons = false }
                }
            }
            Button("Use Letter") { draft.fields.setIcon(nil); draft.fields.setGlyph(nil); draft.showsIcons = false }
                .buttonStyle(.plain).font(.system(size: 11)).foregroundStyle(.secondary)
                .frame(minHeight: ChromiumNewSpaceMetrics.target).contentShape(Rectangle()).flareFocusRing(radius: 7)
                .help("Show the Space's first letter instead of an icon")
        }
        .newSpaceRow()
    }

    private func choice<Label: View>(selected: Bool, label: String, @ViewBuilder content: () -> Label, action: @escaping () -> Void) -> some View {
        ChromiumNewSpaceIconChoice(selected: selected, label: label, action: action, content: content())
    }
}

/// One icon or emoji choice: a selection fill, a lighter wash under the pointer, and the shared keyboard ring.
private struct ChromiumNewSpaceIconChoice<Content: View>: View {
    let selected: Bool
    let label: String
    let action: () -> Void
    let content: Content
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let wash = selected ? 0.16 : hover.on ? SidebarPalette(scheme: scheme).hover : 0
        Button(action: action) {
            content.frame(width: 30, height: ChromiumNewSpaceMetrics.target)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(wash)))
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced)).flareFocusRing(radius: 7)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .help(label)
        .accessibilityLabel("Icon \(label)").accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ChromiumNewSpaceProfileRow: View {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var draft: ChromiumNewSpaceDraft
    let layout: ChromiumSidebarLayout
    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "person.crop.circle").foregroundStyle(.secondary).frame(width: 24)
            Text("Profile").font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
            Menu {
                Button(ProfileDocument.defaultName) { draft.fields.profile = .defaultProfile }
                ForEach(layout.profiles) { profile in Button(profile.name) { draft.fields.profile = .profile(profile.id) } }
                Divider()
                Button("Manage Profiles…") { model.send(.showSettings, name: ChromiumSettingsPane.profiles.rawValue) }
            } label: {
                Text(draft.fields.profileName(profiles: layout.profiles, windowProfile: layout.windowProfile))
                    .font(.system(size: ChromiumNewSpaceMetrics.chipFont, weight: .bold))
            }
            .menuStyle(.borderlessButton).fixedSize().tint(.primary)
            .padding(.horizontal, 8).frame(height: ChromiumNewSpaceMetrics.chipHeight)
            .background(Capsule().fill(Color.primary.opacity(0.12)))
            .accessibilityLabel("Profile")
            Spacer(minLength: 0)
            Button { draft.showsProfileInfo.toggle() } label: { Image(systemName: "info.circle").frame(width: 24, height: 24).contentShape(Rectangle()) }
                .buttonStyle(.plain).foregroundStyle(.secondary).help("About profiles").accessibilityLabel("About profiles")
                .popover(isPresented: $draft.showsProfileInfo, arrowEdge: .trailing) {
                    Text("A profile keeps its own sign-ins, cookies and website data. Spaces with the same profile share them.")
                        .font(.system(size: 12)).frame(width: 220).padding(12)
                }
        }
        .newSpaceRow(height: ChromiumNewSpaceMetrics.profileRowHeight)
    }
}

/// The card, as a measured size: 207 x 296 pt beside the row, arrow on its left edge.
enum ChromiumNewSpaceThemeCardMetrics {
    static let width: CGFloat = 207
    static let height: CGFloat = 296
    static let inset: CGFloat = 10
    static let edge: Edge = .leading
}

/// The Create Space panel's theme row. It shows the choice; a click floats the theme card beside it (`ChromiumAnchoredPanel`,
/// as the "+" menu does) instead of growing the sidebar. The draft stays the only owner of the choice, so the window's live
/// preview, Return and Escape all behave as they did with the row open inline.
private struct ChromiumNewSpaceThemeRow: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    let create: () -> Void
    @StateObject private var panel = ChromiumAnchoredPanel()
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button { toggle() } label: {
            HStack(spacing: 8) {
                Image(systemName: "paintbrush.pointed").foregroundStyle(.secondary).frame(width: 24)
                Text("Choose a Theme").font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 0)
                // The theme's name shows only when it fits whole; in the narrow sidebar the swatch alone stands for it
                // (a name squeezed to one letter read as a bug).
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        Text(draft.fields.theme.title).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        themeSwatch
                    }
                    themeSwatch
                }
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(panel.isOpen && !reduced ? 180 : 0))
            }.frame(height: ChromiumNewSpaceMetrics.themeRowHeight).contentShape(Rectangle())
        }.buttonStyle(SidebarPressStyle(reduced: reduced)).foregroundStyle(.primary)
        .newSpaceRow(height: ChromiumNewSpaceMetrics.themeRowHeight, vertical: 0)
        .overlay(RoundedRectangle(cornerRadius: ChromiumNewSpaceMetrics.rowRadius, style: .continuous)
            .fill(Color.primary.opacity(hover.on ? SidebarPalette(scheme: scheme).hover : 0)).allowsHitTesting(false))
        .flareFocusRing(radius: ChromiumNewSpaceMetrics.rowRadius)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .background(ChromiumPanelAnchor(panel: panel))
        .animation(reduced ? nil : .spring(response: 0.3, dampingFraction: 0.8), value: panel.isOpen)
        .help("Choose a theme").accessibilityLabel("Theme, \(draft.fields.theme.title)")
        .accessibilityHint(panel.isOpen ? "Closes the theme card" : "Opens the theme card")
    }

    private var themeSwatch: some View {
        Circle().fill(LinearGradient(colors: draft.tint, startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 18, height: 18).overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
            .opacity(draft.fields.theme == .none ? 0.45 : 1)
    }

    private func toggle() {
        panel.toggle(edge: ChromiumNewSpaceThemeCardMetrics.edge, theme: nil, scheme: .dark) { close in
            ChromiumNewSpaceThemeCard(draft: draft) { if draft.fields.canCreate { close(); create() } }
        }
        // Escape collapses a pending delete or the designer first; with neither it closes the card, and the next one the panel.
        panel.escape = { [weak draft] in draft?.escape() != .cancelPanel }
    }

    static let pickerID = "flare.newSpace.themePicker"
}

/// The card's content: colour dots, presets, saved themes, Custom and the compact designer with its Save chip, in one scroll
/// view of the card's fixed size. Return in the card creates the Space, as it does in the panel.
private typealias M = ChromiumNewSpaceThemeCardMetrics

private struct ChromiumNewSpaceThemeCard: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    let create: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ChromiumNewSpaceColorDots(draft: draft)
                    if !draft.pickerOpen { ChromiumNewSpacePresetGrid(draft: draft) }
                    ChromiumNewSpaceSavedThemes(draft: draft, store: draft.store)
                    ChromiumNewSpaceCustomButton(draft: draft)
                    if let picker = draft.picker {
                        VStack(spacing: 8) {
                            ThemeColorPicker(embedded: picker)
                            ChromiumNewSpaceSaveChip(draft: draft, store: draft.store, picker: picker)
                        }.id(ChromiumNewSpaceThemeRow.pickerID).transition(ChromiumNewSpacePanel.reveal)
                    }
                }.padding(M.inset)
            }.scrollIndicators(.hidden).sidebarScrollEdges()
            // The designer opens below the card's fold: bring it into view.
            .onChange(of: draft.pickerOpen) { open in
                if open { DispatchQueue.main.async { withAnimation(reduced ? nil : .easeOut(duration: 0.25)) { proxy.scrollTo(ChromiumNewSpaceThemeRow.pickerID, anchor: .center) } } }
            }
        }
        .frame(width: M.width, height: M.height)
        .background(Button("", action: create).keyboardShortcut(.defaultAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true))
        .animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: draft.pickerOpen)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme card")
    }
}

/// "Custom": the way into the compact designer, always visible in the open theme row.
private struct ChromiumNewSpaceCustomButton: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let on = draft.pickerOpen
        Button { draft.toggleCustom() } label: {
            HStack(spacing: 8) {
                Circle().fill(AngularGradient(colors: [.red, .orange, .yellow, .green, .cyan, .blue, .purple, .pink, .red], center: .center))
                    .frame(width: 18, height: 18).overlay(Circle().strokeBorder(Color.primary.opacity(0.25), lineWidth: 0.5))
                Text("Custom").font(.system(size: 12, weight: .semibold))
                Text(on ? "Done designing" : "Design your own").font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
                    .rotationEffect(.degrees(on ? 180 : 0))
            }
            .padding(.horizontal, 8).frame(height: 32).frame(maxWidth: .infinity)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(on ? 0.14 : hover.on ? 0.1 : 0.06)))
            .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(draft.fields.theme.isCustom ? 0.7 : 0.18), lineWidth: draft.fields.theme.isCustom ? 1.5 : 1))
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced)).foregroundStyle(.primary)
        .onHover { hover.on = $0 }
        .help(on ? "Hide the theme designer" : "Design your own theme")
        .accessibilityLabel(on ? "Custom theme, hide designer" : "Custom theme, open designer")
    }
}

/// Keeps the theme being designed. Plain buttons only, so the sidebar's menus and popovers are not involved.
private struct ChromiumNewSpaceSaveChip: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    @ObservedObject var store: ChromiumCustomThemeStore
    @ObservedObject var picker: ThemePickerDraft
    var body: some View {
        let saved = store.contains(picker.theme)
        let full = store.themes.count >= ChromiumCustomThemes.limit
        let enabled = !saved && !full
        Button { draft.saveCustom() } label: {
            HStack(spacing: 5) {
                Image(systemName: saved ? "checkmark" : "plus").font(.system(size: 10, weight: .bold))
                Text(saved ? "Saved" : full ? "\(ChromiumCustomThemes.limit) saved" : "Save theme").font(.system(size: 11, weight: .semibold))
            }
            .foregroundStyle(Color.primary.opacity(enabled ? 0.9 : 0.5))
            .padding(.horizontal, 10).frame(height: 24)
            .background(Capsule().fill(Color.primary.opacity(enabled ? 0.12 : 0.06)))
            .contentShape(Capsule())
        }
        .buttonStyle(SidebarPressStyle()).disabled(!enabled)
        .help(saved ? "This theme is already saved" : full ? "Delete a saved theme to make room" : "Keep this theme to use again")
        .accessibilityLabel(saved ? "Theme saved" : full ? "Saved themes full" : "Save theme")
    }
}

/// Keys for the saved-themes grid. Pure, so the macOS 13 path (no `onKeyPress`) is testable without a window.
enum ChromiumSavedThemeKeys {
    enum Action: Equatable { case focus(Int), apply(Int), none }
    static let columns = 5
    /// Arrow keys move the focused theme through the grid (no wrap); Return, keypad Enter and Space use it. `index` is the focused
    /// theme's position; with none focused the keys are not ours.
    static func action(keyCode: UInt16, index: Int?, count: Int, columns: Int = columns) -> Action {
        guard let index, (0..<count).contains(index) else { return .none }
        let target: Int
        switch keyCode {
        case 123: target = index - 1
        case 124: target = index + 1
        case 125: target = index + columns
        case 126: target = index - columns
        case 36, 76, 49: return .apply(index)
        default: return .none
        }
        return (0..<count).contains(target) ? .focus(target) : .none
    }
}

@MainActor
private final class ChromiumSavedThemeKeyHolder: ObservableObject {
    let monitor = ChromiumSavedThemeKeyMonitor()
}

/// Delivers saved-theme keys while one has focus. `onMoveCommand`/`onKeyPress` are unavailable or partial before macOS 14, so the
/// panel listens for the key itself and consumes only the keys the grid uses.
@MainActor
private final class ChromiumSavedThemeKeyMonitor {
    private var monitor: Any?
    func start(_ handle: @escaping (UInt16) -> Bool) {
        stop()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.modifierFlags.intersection([.command, .control, .option]).isEmpty else { return event }
            return handle(event.keyCode) ? nil : event
        }
    }
    func stop() { if let monitor { NSEvent.removeMonitor(monitor) }; monitor = nil }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
}

/// The themes the person kept. Tap to use one; press and hold to show its delete badge, then tap the badge.
private struct ChromiumNewSpaceSavedThemes: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    @ObservedObject var store: ChromiumCustomThemeStore
    @Environment(\.accessibilityReduceMotion) private var reduced
    @FocusState private var focused: UUID?
    @StateObject private var keys = ChromiumSavedThemeKeyHolder()
    var body: some View {
        savedBody.animation(reduced ? nil : .spring(response: 0.32, dampingFraction: 0.86), value: store.themes.count)
            .onChange(of: focused) { id in
                if id == nil { keys.monitor.stop() } else { keys.monitor.start { handle($0) } }
            }
            .onDisappear { keys.monitor.stop() }
    }

    private func handle(_ keyCode: UInt16) -> Bool {
        let ids = store.themes.map(\.id)
        let index = focused.flatMap { ids.firstIndex(of: $0) }
        switch ChromiumSavedThemeKeys.action(keyCode: keyCode, index: index, count: ids.count) {
        case .focus(let next): focused = ids[next]; return true
        case .apply(let at): draft.activate(saved: store.themes[at]); return true
        case .none: return false
        }
    }

    @ViewBuilder private var savedBody: some View {
        if !store.themes.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                Text("My themes").font(.system(size: 10.5, weight: .semibold)).foregroundStyle(.secondary)
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: ChromiumSavedThemeKeys.columns), spacing: 6) {
                    ForEach(store.themes) { saved in
                        ChromiumNewSpaceSavedChip(draft: draft, saved: saved, focus: $focused)
                    }
                }
                Text("Press and hold a theme to delete it.").font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ChromiumNewSpaceSavedChip: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    let saved: ChromiumSavedTheme
    var focus: FocusState<UUID?>.Binding
    var body: some View {
        let chosen = draft.fields.theme == .custom(saved.theme)
        let deleting = draft.pendingDelete == saved.id
        WorkspaceThemeSurface(theme: Self.swatch(saved.theme)).allowsHitTesting(false)
            .aspectRatio(1, contentMode: .fit).clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(chosen ? 0.9 : 0.2), lineWidth: chosen ? 1.5 : 0.75))
            .overlay {
                if deleting {
                    Button { draft.deleteSaved(saved.id) } label: {
                        Image(systemName: "trash.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity).background(Circle().fill(Color.red.opacity(0.85))).contentShape(Circle())
                    }.buttonStyle(.plain).help("Delete \(saved.name)").accessibilityLabel("Delete \(saved.name)")
                }
            }
            .contentShape(Circle())
            .onTapGesture { draft.activate(saved: saved) }
            .onLongPressGesture(minimumDuration: 0.5) { draft.pendingDelete = saved.id }
            // Keyboard: Tab to a theme, arrows move between themes, Space or Return uses it (also before macOS 14, through
            // `ChromiumSavedThemeKeys`), Delete shows the delete badge and Delete again removes it.
            .focusable()
            .focused(focus, equals: saved.id)
            .flareFocusRing(radius: 20)
            .onDeleteCommand { if deleting { draft.deleteSaved(saved.id) } else { draft.pendingDelete = saved.id } }
            .help("\(saved.name). Press and hold, or press Delete, to delete.")
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(saved.name) saved theme")
            .accessibilityAddTraits(chosen ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { draft.choose(saved: saved) }
            .accessibilityAction(named: "Delete") { draft.deleteSaved(saved.id) }
    }

    /// Glass draws as a gradient in a swatch: the material is an AppKit view that would take the click.
    private static func swatch(_ theme: WorkspaceTheme) -> WorkspaceTheme {
        var theme = theme
        if theme.finish == .glass { theme.finish = .gradient }
        return theme
    }
}

private struct ChromiumNewSpaceColorDots: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 4), count: 5), spacing: 6) {
            ChromiumNewSpaceColorDot(selected: draft.fields.theme == .none, help: "App Default", label: ChromiumNewSpaceCopy.colorLabel(nil)) { draft.choose(.none) } mark: {
                Circle().strokeBorder(Color.primary.opacity(0.4), style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            }
            ForEach(WorkspaceColor.allCases, id: \.self) { color in
                ChromiumNewSpaceColorDot(selected: draft.fields.theme == .color(color), help: color.rawValue.capitalized, label: ChromiumNewSpaceCopy.colorLabel(color.rawValue)) { draft.choose(.color(color)) } mark: {
                    Circle().fill(WorkspaceTheme.color(ChromiumNewSpaceTheme.hex(color)))
                }
            }
        }
    }
}

/// Words the panel speaks that are not on screen. One owner, so the same noun is used everywhere ("Color", as in the visible copy).
enum ChromiumNewSpaceCopy {
    /// "Color: Blue"; nil is the app default's own label.
    static func colorLabel(_ name: String?) -> String { name.map { "Color: \($0.capitalized)" } ?? "App default theme" }
}

/// A colour dot: the 16 pt mark and its selection ring inside a 28 pt target, with a hover outline and the shared keyboard ring.
private struct ChromiumNewSpaceColorDot<Mark: View>: View {
    let selected: Bool
    let help: String
    let label: String
    let action: () -> Void
    @ViewBuilder let mark: () -> Mark
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button(action: action) {
            mark().frame(width: 16, height: 16).padding(2)
                .overlay(Circle().stroke(Color.primary.opacity(selected ? 0.9 : hover.on ? 0.4 : 0), lineWidth: 1.5))
                .frame(width: ChromiumNewSpaceMetrics.target, height: ChromiumNewSpaceMetrics.target)
                .contentShape(Circle())
        }
        .buttonStyle(.plain).flareFocusRing(radius: ChromiumNewSpaceMetrics.target / 2)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .help(help).accessibilityLabel(label).accessibilityAddTraits(selected ? .isSelected : [])
    }
}

private struct ChromiumNewSpacePresetGrid: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 6), count: 3), spacing: 6) {
            ForEach(WorkspaceTheme.presets) { preset in
                let chosen = draft.fields.theme == .preset(preset.id)
                Button { draft.choose(chosen ? .none : .preset(preset.id)) } label: {
                    VStack(spacing: 3) {
                        // Glass draws as a gradient here: the material is an AppKit view that would take the click.
                        WorkspaceThemeSurface(theme: Self.swatch(preset.theme)).frame(height: 26).allowsHitTesting(false)
                            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .stroke(Color.primary.opacity(chosen ? 0.9 : 0.15), lineWidth: chosen ? 1.5 : 1))
                        Text(preset.name).font(.system(size: 9.5)).foregroundStyle(.secondary).lineLimit(1)
                    }.contentShape(Rectangle())
                }.buttonStyle(SidebarPressStyle()).accessibilityLabel("\(preset.name) theme")
            }
        }
    }

    private static func swatch(_ theme: WorkspaceTheme) -> WorkspaceTheme {
        var theme = theme
        if theme.finish == .glass { theme.finish = .gradient }
        return theme
    }
}

private struct ChromiumNewSpaceFooter: View {
    @ObservedObject var draft: ChromiumNewSpaceDraft
    let create: () -> Void
    let cancel: () -> Void
    let escape: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    /// Enabled: the full gradient in the draft's colours. Disabled: one flat dim indigo (#18197A), never a gradient.
    @ViewBuilder static func fill(enabled: Bool, hovered: Bool, tint: [Color]) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        if enabled { shape.fill(LinearGradient(colors: tint, startPoint: .leading, endPoint: .trailing)).opacity(hovered ? 1 : 0.92) }
        else { shape.fill(WorkspaceTheme.color(ChromiumNewSpaceMetrics.disabledButton)) }
    }
    var body: some View {
        let enabled = draft.fields.canCreate
        VStack(spacing: 6) {
            Button(action: create) {
                Text("Create Space").font(.system(size: 13, weight: .semibold)).frame(maxWidth: .infinity).frame(height: ChromiumNewSpaceMetrics.buttonHeight)
                    .foregroundStyle(enabled ? Color.white : WorkspaceTheme.color(ChromiumNewSpaceMetrics.disabledLabel))
                    .background(ChromiumNewSpaceFooter.fill(enabled: enabled, hovered: hover.on, tint: draft.tint))
                    .contentShape(Rectangle())
            }
            .buttonStyle(SidebarPressStyle(reduced: reduced)).disabled(!enabled).keyboardShortcut(.defaultAction)
            .flareFocusRing(radius: 10)
            .help(enabled ? "Create Space" : "Enter a name to create the Space")
            .accessibilityHint(enabled ? "" : "Enter a name first")
            .onHover { hover.on = $0 }
            .animation(FlareMotion.hover(reduced), value: hover.on)
            .animation(FlareMotion.selection(reduced), value: enabled)
            // Clicking Cancel always closes the panel; the Escape key goes through `escape`, which collapses the designer first.
            Button("Cancel", action: cancel).buttonStyle(.plain).font(.system(size: ChromiumNewSpaceMetrics.cancelSize, weight: .medium))
                .foregroundStyle(Color.primary.opacity(ChromiumNewSpaceMetrics.cancelOpacity))
                .frame(minHeight: ChromiumNewSpaceMetrics.target).padding(.horizontal, 12).contentShape(Rectangle())
                .flareFocusRing(radius: ChromiumNewSpaceMetrics.rowRadius)
                .help("Cancel (Esc)")
                .background(Button("", action: escape).keyboardShortcut(.cancelAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true))
        }
        .padding(.top, 8).padding(.bottom, 6)
    }
}

private extension View {
    /// The panel's rounded row: 10 pt cards, the draft's theme under 8% of the label colour. A fixed `height` is the
    /// row; nil lets the row grow (the icon grid, the opened theme choices) with `vertical` padding.
    func newSpaceRow(height: CGFloat? = nil, vertical: CGFloat = 9) -> some View {
        padding(.horizontal, 10).padding(.vertical, height == nil ? vertical : 0)
            .frame(maxWidth: .infinity, minHeight: height, maxHeight: height, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: ChromiumNewSpaceMetrics.rowRadius, style: .continuous)
                .fill(Color.primary.opacity(ChromiumNewSpaceMetrics.rowFill)))
    }
}
