import AppKit
import Combine
import SwiftUI

// The themed panel kit: Flare-themed windows that follow the active Space's theme instead of the system appearance and the
// system accent. It sits beside PanelStyle.swift (whose tokens, buttons and rows keep working) and is what panels move to.
// Site Settings (SiteSettingsPanel.swift) is the reference conversion.
//
//   window    PanelChrome.make(kind, theme:): transparent full-size title bar, traffic lights over the content, the
//             window appearance chosen by ChromiumThemeContrast for the theme (not forced dark)
//   surface   .panelThemedRoot(theme:): the Space theme as the sidebar draws it plus its contrast scrim, or a translucent
//             neutral material without a theme (private windows, Monochrome)
//   accent    PanelPalette.accent(for:): the theme's first colour that is neither red nor grey, calmed; calm blue fallback.
//             Red is kept for destructive actions only.
//   scale     rows 44 pt, cards radius 12, tiles 28 pt radius 7, gutters 20, group gap 20

// MARK: Colour maths (pure)

/// An sRGB colour with 0...1 channels.
struct PanelRGB: Equatable {
    var r: Double
    var g: Double
    var b: Double

    init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }
    init(hex: UInt32) { self.init(Double((hex >> 16) & 0xFF) / 255, Double((hex >> 8) & 0xFF) / 255, Double(hex & 0xFF) / 255) }

    var nsColor: NSColor { NSColor(srgbRed: CGFloat(r), green: CGFloat(g), blue: CGFloat(b), alpha: 1) }
    var color: Color { Color(nsColor: nsColor) }

    /// Hue (0..<1), saturation and brightness.
    var hsb: (h: Double, s: Double, v: Double) {
        let high = max(r, g, b), low = min(r, g, b), delta = high - low
        guard delta > 0 else { return (0, 0, high) }
        var h: Double
        if high == r { h = (g - b) / delta } else if high == g { h = 2 + (b - r) / delta } else { h = 4 + (r - g) / delta }
        h /= 6
        if h < 0 { h += 1 }
        return (h, delta / high, high)
    }

    init(h: Double, s: Double, v: Double) {
        let h6 = (h - floor(h)) * 6, i = Int(h6) % 6, f = h6 - floor(h6)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: self.init(v, t, p)
        case 1: self.init(q, v, p)
        case 2: self.init(p, v, t)
        case 3: self.init(p, q, v)
        case 4: self.init(t, p, v)
        default: self.init(v, p, q)
        }
    }

    func mixed(with other: PanelRGB, _ amount: Double) -> PanelRGB {
        PanelRGB(r + (other.r - r) * amount, g + (other.g - g) * amount, b + (other.b - b) * amount)
    }

    var luminance: Double { ChromiumThemeContrast.luminance((r, g, b)) }
    func contrast(with other: PanelRGB) -> Double { ChromiumThemeContrast.ratio(luminance, other.luminance) }

    static let white = PanelRGB(1, 1, 1)
    static let black = PanelRGB(0, 0, 0)
}

/// Where a panel's accent comes from. Pure: a theme in, a colour out.
enum PanelPalette {
    /// The accent without a theme: a calm blue.
    static let fallback = PanelRGB(hex: 0x5470D6)
    /// The accent of a theme whose colours are all grey: a quiet slate.
    static let neutral = PanelRGB(hex: 0x6B7280)
    /// Destructive actions only.
    static let destructive = PanelRGB(hex: 0xD93A34)

    /// Reds and crimsons (pinks and oranges are kept): they read as "danger" next to a destructive button.
    static func isRed(_ c: PanelRGB) -> Bool {
        let (h, s, v) = c.hsb
        return s >= 0.3 && v >= 0.2 && (h < 18.0 / 360 || h > 345.0 / 360)
    }

    static func isGrey(_ c: PanelRGB) -> Bool { c.hsb.s < 0.14 || c.hsb.v < 0.12 }

    /// A restrained version of a theme colour: saturation at most 0.62, brightness between 0.5 and 0.82.
    static func calm(_ c: PanelRGB) -> PanelRGB {
        let (h, s, v) = c.hsb
        return PanelRGB(h: h, s: min(s, 0.62), v: min(max(v, 0.5), 0.82))
    }

    /// The panel accent for a Space theme: its first colour that is neither red nor grey, calmed. A theme of reds only gets
    /// a calm amber of the same warm family (blue clashed with a red or ember Space, and red itself reads as "danger");
    /// a theme of greys only gets the slate.
    static func accent(for theme: WorkspaceTheme?) -> PanelRGB {
        guard let theme else { return fallback }
        let colors = theme.sanitized().points.compactMap { WorkspaceTheme.rgb($0.hex) }.map { PanelRGB($0.r, $0.g, $0.b) }
        if let pick = colors.first(where: { !isRed($0) && !isGrey($0) }) { return calm(pick) }
        if let red = colors.first(where: { !isGrey($0) }) { return calm(PanelRGB(h: warmAmberHue, s: max(red.hsb.s, 0.5), v: red.hsb.v)) }
        return neutral
    }

    /// The hue an all-red theme's accent takes: amber, far enough from red (`isRed` stops at 18°) not to look destructive.
    static let warmAmberHue = 32.0 / 360

    /// The accent as a fill under white text: darkened until white reads at 4.5:1.
    static func fill(_ accent: PanelRGB) -> PanelRGB {
        var c = accent
        for _ in 0..<24 where c.contrast(with: .white) < 4.5 { c = c.mixed(with: .black, 0.08) }
        return c
    }

    /// The opaque fill of a letter monogram (a site with no icon): the site's hue at a fixed calm saturation and brightness, darkened
    /// until the white letter reads at 4.5:1. It does not depend on the sidebar behind it, so the ratio holds on every Space.
    static func monogramFill(hue: Double) -> PanelRGB { fill(PanelRGB(h: hue, s: 0.45, v: 0.62)) }

    /// The accent as text or a glyph on `surface`: darkened (light surface) or lightened (dark surface) until 4.5:1.
    static func text(_ accent: PanelRGB, on surface: PanelRGB) -> PanelRGB {
        let toward: PanelRGB = surface.luminance > ChromiumThemeContrast.crossover ? .black : .white
        var c = accent
        for _ in 0..<24 where c.contrast(with: surface) < 4.5 { c = c.mixed(with: toward, 0.08) }
        return c
    }

    /// The accent PanelStyle's colour tokens draw with (`PanelColor.accentFill` and friends). Written on the main thread by
    /// `PanelSpaceTheme.refresh()`, read wherever AppKit resolves a dynamic colour.
    static var current: PanelRGB = fallback
    /// The theme `current` came from, so accent text can be judged on the surface that theme draws (a pastel wash is darker than
    /// the flat grey the kit assumes). Written with `current`.
    static var currentTheme: WorkspaceTheme?

    /// What accent text sits on in `scheme`: the flat panel `fallback` without a theme, else the hardest sampled pixel of the
    /// theme's surface (never easier than `fallback`).
    static func textSurface(scheme: ColorScheme, fallback: PanelRGB, theme: WorkspaceTheme?) -> PanelRGB {
        guard let theme else { return fallback }
        let s = ChromiumThemeContrast.inkSurface(theme, scheme: scheme)
        let themed = PanelRGB(s.r, s.g, s.b)
        let harder = scheme == .dark ? themed.luminance > fallback.luminance : themed.luminance < fallback.luminance
        return harder ? themed : fallback
    }
}

// MARK: Space theme source

/// The active Space's theme for panels that are not handed one. The layout owner sets `provider` once; the value is read
/// again when a panel opens and whenever a window becomes key (a Space switch in a browser window, then a click on a panel).
@MainActor
final class PanelSpaceTheme: ObservableObject {
    static let shared = PanelSpaceTheme()
    /// Nil while there is no window, the interface is Monochrome or nothing set it.
    static var provider: () -> WorkspaceTheme? = { nil } {
        didSet { shared.observe(); shared.refresh() }
    }

    @Published private(set) var theme: WorkspaceTheme?
    private var observer: NSObjectProtocol?

    var accent: PanelRGB { PanelPalette.accent(for: theme) }

    func refresh() {
        let next = Self.provider()
        if next != theme { theme = next }
        PanelPalette.current = PanelPalette.accent(for: next)
        PanelPalette.currentTheme = next
    }

    /// The theme for a panel opening now, read fresh (the request's browser window is usually still key).
    static func active() -> WorkspaceTheme? {
        shared.refresh()
        return shared.theme
    }

    private func observe() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { PanelSpaceTheme.shared.refresh() }
        }
    }
}

private struct PanelAccentKey: EnvironmentKey { static let defaultValue = PanelPalette.fallback }

extension EnvironmentValues {
    /// The accent of the panel being drawn (set by `panelThemedRoot`).
    var panelAccent: PanelRGB {
        get { self[PanelAccentKey.self] }
        set { self[PanelAccentKey.self] = newValue }
    }
}

// MARK: Window chrome

@MainActor
enum PanelChrome {
    /// Height of the transparent title bar the traffic lights sit in; content starts under it.
    static let titleBarHeight: CGFloat = 28

    /// A panel window with a transparent, full-size title bar (no separate title row) drawn in the theme's scheme. The
    /// title stays set for the Window menu and accessibility; it is only hidden. Forms, dialogs and utilities do not zoom.
    static func make(_ kind: PanelWindowKind, theme: WorkspaceTheme?, resizable: Bool? = nil) -> NSWindow {
        let window = PanelWindow.make(kind, resizable: resizable)
        dress(window, kind: kind, theme: theme)
        return window
    }

    /// The kit chrome on a window the caller built itself (a subclass with its own key handling, say): what `make` applies.
    static func dress(_ window: NSWindow, kind: PanelWindowKind, theme: WorkspaceTheme?) {
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = true
        window.isOpaque = false
        window.backgroundColor = .clear
        if kind == .form || kind == .dialog || kind == .utility { window.standardWindowButton(.zoomButton)?.isEnabled = false }
        apply(theme: theme, to: window)
    }

    /// For a window drawn over the active Space's theme (`panelSpaceThemedRoot`): keeps its scheme on that theme as the
    /// Space changes. Keep the returned subscription for the window's lifetime.
    static func followSpaceTheme(_ window: NSWindow) -> AnyCancellable {
        PanelSpaceTheme.shared.$theme.removeDuplicates().sink { [weak window] theme in
            if let window { apply(theme: theme, to: window) }
        }
    }

    /// The scheme a panel over `theme` draws in: the theme's choice while it reads, else the one that does.
    static func scheme(for theme: WorkspaceTheme?, system: ColorScheme) -> ColorScheme {
        ChromiumThemeContrast.scheme(for: theme, inherited: system)
    }

    static var systemScheme: ColorScheme {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? .dark : .light
    }

    /// Gives the window (and so AppKit controls, the traffic lights and PanelStyle's tokens) the theme's scheme; without a
    /// theme the window follows the system.
    static func apply(theme: WorkspaceTheme?, to window: NSWindow) {
        guard let theme else { window.appearance = nil; return }
        window.appearance = NSAppearance(named: scheme(for: theme, system: systemScheme) == .dark ? .darkAqua : .aqua)
    }
}

// MARK: Surface and root

/// What a themed panel sits on: the Space theme with its scrim, or a translucent neutral material.
struct PanelSurface: View {
    let theme: WorkspaceTheme?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        ZStack {
            if let theme {
                ChromiumWorkspaceBackground(theme: theme)
                ChromiumThemeScrim(theme: theme)
            } else {
                PanelVisualEffect(material: .underWindowBackground)
                (scheme == .dark ? Color(white: 0.16) : Color(white: 0.97)).opacity(scheme == .dark ? 0.62 : 0.66)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

private struct PanelThemedRootModifier: ViewModifier {
    let theme: WorkspaceTheme?
    func body(content: Content) -> some View {
        let accent = PanelPalette.accent(for: theme)
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(PanelSurface(theme: theme))
            .font(PanelType.body)
            .foregroundStyle(Color.primary)
            .tint(PanelPalette.fill(accent).color)
            .environment(\.panelAccent, accent)
            .panelContainerButtonStyle(PanelActionStyle())
            .workspaceThemeAppearance(theme)
            .chromiumThemeContrast(theme)
            .ignoresSafeArea(.container, edges: .top)
    }
}

extension View {
    /// The root of a kit panel: fills the window, draws the Space theme (or a neutral material), sets the theme's scheme,
    /// accent and button style. Pair with `PanelChrome.make` so the content reaches under the transparent title bar.
    func panelThemedRoot(theme: WorkspaceTheme?) -> some View { modifier(PanelThemedRootModifier(theme: theme)) }

    /// `panelThemedRoot` over the active Space's theme (`PanelSpaceTheme`), for app-wide windows no browser window opens
    /// with a theme of its own (Settings, Shortcuts). Redraws when the Space changes; pair with `followSpaceTheme`.
    func panelSpaceThemedRoot() -> some View { modifier(PanelSpaceThemedRootModifier(source: PanelSpaceTheme.shared)) }
}

private struct PanelSpaceThemedRootModifier: ViewModifier {
    @ObservedObject var source: PanelSpaceTheme
    func body(content: Content) -> some View { content.panelThemedRoot(theme: source.theme) }
}

// MARK: Tokens

/// Kit colours, all relative to the scheme in the environment so they follow the theme.
enum PanelInk {
    static func secondary(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.68 : 0.66) }
    static func tertiary(_ scheme: ColorScheme) -> Color { Color.primary.opacity(0.5) }
    static func card(_ scheme: ColorScheme) -> Color { scheme == .dark ? Color.white.opacity(0.075) : Color.white.opacity(0.6) }
    static func cardStroke(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.09 : 0.07) }
    static func wash(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.1 : 0.06) }
    static func hover(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.08 : 0.05) }
    static func separator(_ scheme: ColorScheme) -> Color { Color.primary.opacity(scheme == .dark ? 0.09 : 0.08) }
    static let danger = Color(nsColor: NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(srgbRed: 1, green: 0.47, blue: 0.43, alpha: 1)
            : NSColor(srgbRed: 0.75, green: 0.16, blue: 0.13, alpha: 1)
    })
    /// The accent as text on the panel's own surface in `scheme`.
    static func accentText(_ accent: PanelRGB, _ scheme: ColorScheme) -> Color {
        let flat = scheme == .dark ? PanelRGB(0.17, 0.17, 0.18) : PanelRGB(0.97, 0.97, 0.97)
        return PanelPalette.text(accent, on: PanelPalette.textSurface(scheme: scheme, fallback: flat, theme: PanelPalette.currentTheme)).color
    }
}

enum PanelKitMetric {
    static let gutter: CGFloat = 20
    static let groupGap: CGFloat = 20
    static let row: CGFloat = 44
    static let rowPadding: CGFloat = 14
    static let cardRadius: CGFloat = 12
    static let tile: CGFloat = 28
    static let tileRadius: CGFloat = 7
    static let control: CGFloat = 28
    static let controlRadius: CGFloat = 8
    /// Leading inset of a divider between rows with tiles, so it starts under the text.
    static let tiledDividerInset: CGFloat = rowPadding + tile + 12
}

enum PanelKitType {
    static let title = Font.system(size: 15, weight: .semibold)
    static let rowTitle = Font.system(size: 13, weight: .medium)
    static let rowDetail = Font.system(size: 12)
    static let section = Font.system(size: 12, weight: .semibold)
    static let help = Font.system(size: 12)
    static let control = Font.system(size: 12.5, weight: .medium)
}

/// A spring for selection changes; none under Reduce Motion.
enum PanelKitMotion {
    static func spring(_ reduced: Bool) -> Animation? { reduced ? nil : .spring(response: 0.28, dampingFraction: 0.86) }
}

// MARK: Header

/// The top of a kit panel, under the traffic lights: a neutral tile, a title, one line of explanation, trailing actions.
struct PanelTitleBar<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol { PanelTile(symbol: symbol, size: 34) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PanelKitType.title).lineLimit(1).truncationMode(.middle).accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle).font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, PanelKitMetric.gutter)
        .padding(.top, PanelChrome.titleBarHeight + 6)
        .padding(.bottom, 14)
    }
}

extension PanelTitleBar where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, symbol: String? = nil) {
        self.init(title: title, subtitle: subtitle, symbol: symbol) { EmptyView() }
    }
}

// MARK: Tiles

enum PanelTileRole { case neutral, accent, danger }

/// A small rounded tile with a symbol. Neutral by default: the accent and red are for the rare tile that means them.
struct PanelTile: View {
    let symbol: String
    var size: CGFloat = PanelKitMetric.tile
    var role: PanelTileRole = .neutral
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelAccent) private var accent

    private var glyph: Color {
        switch role {
        case .neutral: return Color.primary.opacity(0.78)
        case .accent: return PanelInk.accentText(accent, scheme)
        case .danger: return PanelInk.danger
        }
    }

    private var fill: Color {
        switch role {
        case .neutral: return PanelInk.wash(scheme)
        case .accent: return accent.color.opacity(scheme == .dark ? 0.24 : 0.16)
        case .danger: return PanelInk.danger.opacity(0.14)
        }
    }

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .medium))
            .foregroundStyle(glyph)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size > 30 ? PanelRadius.medium : PanelKitMetric.tileRadius, style: .continuous).fill(fill))
            .accessibilityHidden(true)
    }
}

// MARK: Groups and rows

/// A group title with an optional control at the trailing edge.
struct PanelSectionHeader<Accessory: View>: View {
    let title: String
    @ViewBuilder let accessory: Accessory
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(PanelKitType.section).foregroundStyle(PanelInk.secondary(scheme)).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            accessory
        }
        .padding(.horizontal, 4)
    }
}

extension PanelSectionHeader where Accessory == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// Helper text under a group or a control: 12 pt, secondary ink, wraps.
struct PanelHelpText: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(PanelKitType.help).foregroundStyle(PanelInk.secondary(scheme)).lineSpacing(2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

private struct PanelSoftCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelKitMetric.cardRadius, style: .continuous)
        content
            .background(shape.fill(PanelInk.card(scheme)))
            .clipShape(shape)
            .overlay(shape.strokeBorder(PanelInk.cardStroke(scheme), lineWidth: 0.5))
    }
}

extension View {
    /// A soft translucent card: a light wash over the theme, a faint hairline and 12 pt corners.
    func panelSoftCard() -> some View { modifier(PanelSoftCardModifier()) }
}

/// A titled card of rows with an optional footnote. Rows draw `PanelGroupDivider` between themselves.
struct PanelGroup<Accessory: View, Content: View>: View {
    var title: String?
    var footer: String?
    let accessory: Accessory
    let content: Content

    init(title: String? = nil, footer: String? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.accessory = accessory(); self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { PanelSectionHeader(title: title) { accessory } }
            VStack(spacing: 0) { content }.panelSoftCard()
            if let footer { PanelHelpText(footer).padding(.horizontal, 4) }
        }
    }
}

extension PanelGroup where Accessory == EmptyView {
    init(title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

/// The hairline between rows of a group; `tiled` starts it under the text of rows that have a tile.
struct PanelGroupDivider: View {
    var tiled = true
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(PanelInk.separator(scheme)).frame(height: 0.5)
            .padding(.leading, tiled ? PanelKitMetric.tiledDividerInset : PanelKitMetric.rowPadding)
            .accessibilityHidden(true)
    }
}

/// A row of a group: an optional tile, a title with an optional detail line, and a trailing control.
struct PanelItemRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    var role: PanelTileRole = .neutral
    /// A refusal tied to this row's field: drawn in the danger ink with a glyph, and spoken as an error (never as help).
    var problem: String?
    @ViewBuilder let trailing: Trailing
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if let symbol { PanelTile(symbol: symbol, role: role) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PanelKitType.rowTitle).lineLimit(2).truncationMode(.middle)
                if let problem {
                    PanelFieldProblem(text: problem)
                } else if let subtitle {
                    Text(subtitle).font(PanelKitType.rowDetail).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 12)
            trailing
        }
        .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 8)
        .frame(minHeight: PanelKitMetric.row)
    }
}

extension PanelItemRow where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, symbol: String? = nil, role: PanelTileRole = .neutral) {
        self.init(title: title, subtitle: subtitle, symbol: symbol, role: role) { EmptyView() }
    }
}

/// One line of refusal under a field: the danger ink and a glyph, read as "Error: ..." by VoiceOver.
struct PanelFieldProblem: View {
    let text: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "exclamationmark.circle.fill").font(.system(size: 11)).accessibilityHidden(true)
            Text(text).font(PanelKitType.rowDetail).lineLimit(3).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(PanelInk.danger)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Error: \(text)")
    }
}

/// The reason a control is unavailable, as one quiet line: "Turn on Allow new-tab popups first."
enum PanelReason {
    static func turnOn(_ setting: String) -> String { "Turn on “\(setting)” to use this." }
    static let chooseTwoLanguages = "Choose two different languages."
}

/// A destructive confirmation. Cancel is the default button (Return), Escape cancels, only a click on the destructive button
/// confirms. One builder for every panel so the wording and the safe default are the same everywhere.
struct PanelConfirmation: Equatable {
    var title: String
    var message: String
    var confirmTitle: String

    static let buttons = (cancel: 0, confirm: 1)
    /// The button Escape triggers: Cancel.
    static let escapeIndex = 0
    static let confirmResponse = NSApplication.ModalResponse.alertSecondButtonReturn

    static func confirmed(_ response: NSApplication.ModalResponse) -> Bool { response == confirmResponse }

    @MainActor
    func makeAlert() -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = message
        let cancel = alert.addButton(withTitle: "Cancel")
        cancel.keyEquivalent = "\r"
        let confirm = alert.addButton(withTitle: confirmTitle)
        confirm.keyEquivalent = ""
        confirm.hasDestructiveAction = true
        return alert
    }

    /// Asks over `window` when there is one (a sheet; `then` runs only on a confirmation), else as a modal alert.
    @MainActor
    func ask(over window: NSWindow? = nil, then proceed: @escaping @MainActor () -> Void) {
        let alert = makeAlert()
        if let window = window ?? NSApp.keyWindow {
            alert.beginSheetModal(for: window) { response in
                if Self.confirmed(response) { MainActor.assumeIsolated { proceed() } }
            }
        } else if Self.confirmed(alert.runModal()) {
            proceed()
        }
    }
}

/// A quiet status chip at the end of a row ("Blocked", "3 sites").
struct PanelTag: View {
    let text: String
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(text).font(.system(size: 11.5, weight: .medium)).foregroundStyle(PanelInk.secondary(scheme))
            .padding(.horizontal, 8).frame(height: 22)
            .background(Capsule().fill(PanelInk.wash(scheme)))
    }
}

// MARK: Pill picker

/// A segmented choice as a pill: a quiet capsule track with a raised neutral thumb that springs to the selection (no
/// animation under Reduce Motion). The accent is not used: the thumb and the bolder title carry the selection. Each segment
/// is a Button with its title as label and the selected trait; the group carries `label` and the selected title as value.
struct PanelPillPicker<Value: Hashable>: View {
    let label: String
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    /// Equal segments across this width; nil sizes each segment to its title.
    var width: CGFloat?
    @Namespace private var thumb
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Array(options.enumerated()), id: \.offset) { _, option in
                PanelPillSegment(title: option.title, selected: option.value == selection, equal: width != nil, namespace: thumb) {
                    if option.value != selection { withAnimation(PanelKitMotion.spring(reduced)) { selection = option.value } }
                }
            }
        }
        .padding(2)
        .frame(width: width)
        .background(Capsule().fill(PanelInk.wash(scheme)))
        .fixedSize(horizontal: width == nil, vertical: true)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(label)
        .accessibilityValue(options.first { $0.value == selection }?.title ?? "")
    }
}

private struct PanelPillSegment: View {
    let title: String
    let selected: Bool
    let equal: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @StateObject private var hovering = Flag()

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: selected ? .semibold : .medium))
                .foregroundStyle(selected ? Color.primary : Color.primary.opacity(0.68))
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(maxWidth: equal ? .infinity : nil, minHeight: 24)
                .background { background }
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(PanelFocusRing(radius: 12, inset: -1))
        .opacity(enabled ? 1 : 0.45)
        .onHover { hovering.on = $0 }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var background: some View {
        ZStack {
            if hovering.on && !selected && enabled { Capsule().fill(PanelInk.hover(scheme)) }
            if selected {
                Capsule()
                    .fill(scheme == .dark ? Color.white.opacity(0.2) : Color.white)
                    .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.12), radius: 1.5, y: 0.5)
                    .matchedGeometryEffect(id: "thumb", in: namespace)
            }
        }
    }
}

// MARK: Buttons

/// Kit buttons. Primary: the theme accent under white text. Secondary: a neutral wash. Destructive: red text on the
/// neutral wash (no red outline; a red fill is for a confirmation only). Plain: text with a hover wash.
struct PanelActionStyle: ButtonStyle {
    var kind: PanelButtonKind = .secondary
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        PanelActionBody(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct PanelActionBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PanelButtonKind
    let compact: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var hovering = Flag()

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .secondary: return Color.primary
        case .destructive: return PanelInk.danger
        case .plain: return Color.primary.opacity(0.82)
        }
    }

    private var fill: Color {
        let lit = hovering.on && enabled
        switch kind {
        case .primary: return PanelPalette.fill(accent).color.opacity(lit ? 0.9 : 1)
        case .secondary: return Color.primary.opacity(scheme == .dark ? (lit ? 0.16 : 0.11) : (lit ? 0.1 : 0.065))
        case .destructive: return lit ? PanelInk.danger.opacity(0.14) : Color.primary.opacity(scheme == .dark ? 0.11 : 0.065)
        case .plain: return lit ? PanelInk.hover(scheme) : Color.clear
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelKitMetric.controlRadius, style: .continuous)
        configuration.label
            .font(PanelKitType.control)
            .foregroundStyle(foreground)
            .lineLimit(1)
            .padding(.horizontal, kind == .plain ? 8 : 12)
            .frame(minHeight: compact ? 24 : PanelKitMetric.control)
            .background(shape.fill(fill))
            .overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.12 : 0)))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(shape)
            .onHover { hovering.on = $0 }
            .animation(PanelMotion.hover(reduced), value: hovering.on)
    }
}

extension View {
    /// Kit buttons with the panel focus ring at the Button itself.
    func buttonStyle(_ style: PanelActionStyle) -> some View {
        panelContainerButtonStyle(style).modifier(PanelFocusRing(radius: PanelKitMetric.controlRadius))
    }
}

// MARK: Empty state

/// What a panel or a group shows when there is nothing to list. `compact` fits inside a card.
struct PanelEmptyBlock: View {
    let symbol: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?
    var compact = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(spacing: compact ? 8 : 12) {
            Image(systemName: symbol)
                .font(.system(size: compact ? 15 : 20, weight: .regular))
                .foregroundStyle(Color.primary.opacity(0.6))
                .frame(width: compact ? 36 : 48, height: compact ? 36 : 48)
                .background(Circle().fill(PanelInk.wash(scheme)))
                .accessibilityHidden(true)
            VStack(spacing: 3) {
                Text(title).font(.system(size: compact ? 13 : 14, weight: .semibold))
                if let message {
                    Text(message).font(PanelKitType.help).foregroundStyle(PanelInk.secondary(scheme))
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(PanelActionStyle(kind: .primary))
            }
        }
        .frame(maxWidth: compact ? .infinity : 320)
        .padding(.vertical, compact ? 18 : 28).padding(.horizontal, 16)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: Toast

/// A short confirmation at the bottom of a panel ("Cache cleared"). One at a time; it leaves on its own.
@MainActor
final class PanelToastCenter: ObservableObject {
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        let text: String
        let kind: PanelNoticeKind
    }

    @Published private(set) var toast: Toast?

    /// How long a toast of `text` stays: long enough to read (about 22 characters a second after a 1.4 s glance), 2.2 to 6 s.
    nonisolated static func duration(for text: String) -> TimeInterval {
        min(6, max(2.2, 1.4 + Double(text.count) / 22))
    }

    func show(_ text: String, kind: PanelNoticeKind = .success) {
        let next = Toast(text: text, kind: kind)
        toast = next
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.duration(for: text)) { [weak self] in
            MainActor.assumeIsolated { if self?.toast?.id == next.id { self?.toast = nil } }
        }
    }

    func dismiss() { toast = nil }
}

private struct PanelToastView: View {
    let toast: PanelToastCenter.Toast
    @Environment(\.colorScheme) private var scheme

    private var symbol: String {
        switch toast.kind {
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(toast.kind == .error ? PanelInk.danger : Color.primary.opacity(0.75))
            Text(toast.text).font(.system(size: 12.5, weight: .medium)).lineLimit(2)
        }
        .padding(.horizontal, 14).frame(minHeight: 34)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(PanelInk.cardStroke(scheme), lineWidth: 0.5))
        .shadow(color: .black.opacity(0.18), radius: 10, y: 3)
        .accessibilityElement(children: .combine)
    }
}

private struct PanelToastModifier: ViewModifier {
    @ObservedObject var center: PanelToastCenter
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            ZStack {
                if let toast = center.toast {
                    PanelToastView(toast: toast)
                        .onTapGesture { center.dismiss() }
                        .transition(reduced ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .id(toast.id)
                }
            }
            .padding(.bottom, 16)
            .animation(PanelKitMotion.spring(reduced), value: center.toast)
        }
    }
}

extension View {
    /// Shows `center`'s toast over the bottom of this view.
    func panelToast(_ center: PanelToastCenter) -> some View { modifier(PanelToastModifier(center: center)) }
}

extension NSWindow {
    /// Moves the window with the pointer until the button is released. Tracks the drag itself rather than asking the system
    /// (`performDrag`), so a frameless window moves for any event source and the screen's menu-bar limit still applies.
    func flareDrag(with event: NSEvent) {
        let start = NSEvent.mouseLocation, origin = frame.origin
        while let next = nextEvent(matching: [.leftMouseDragged, .leftMouseUp], until: .distantFuture, inMode: .eventTracking, dequeue: true) {
            if next.type == .leftMouseUp { break }
            let now = NSEvent.mouseLocation
            setFrameOrigin(NSPoint(x: origin.x + now.x - start.x, y: origin.y + now.y - start.y))
        }
    }
}
