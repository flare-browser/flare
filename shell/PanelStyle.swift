import AppKit
import SwiftUI

// One design system for Flare's panel windows in the Chromium app (Settings, Shortcuts, Site Styles, Downloads, Archive,
// Site Settings, Profile Settings, Translate, Themes, Import, Ask on Page, Capture). It lives in shell/ only: the WebKit
// app never sees it and keeps its own look. Panels use these tokens and styles instead of their own sizes and colours.
//
//   spacing   4 / 8 / 12 / 16 / 24            radii   6 / 10 / 14
//   rows      at least 36 pt tall              lines   0.5 pt hairlines
//   colours   semantic tokens with a light and a dark value; text tokens are at least 4.5:1 on the surfaces they sit on
//   motion    at most 0.18 s ease-out, none when Reduce Motion is on

// MARK: Scale

enum PanelSpace {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 24
}

enum PanelRadius {
    static let small: CGFloat = 6
    static let medium: CGFloat = 10
    static let large: CGFloat = 14
}

enum PanelMetric {
    /// Every row in a list or card is at least this tall (the design floor is 32).
    static let minRow: CGFloat = 36
    static let controlHeight: CGFloat = 30
    static let compactControlHeight: CGFloat = 26
    static let fieldHeight: CGFloat = 32
    static let iconTile: CGFloat = 28
    static let hairline: CGFloat = 0.5
    /// Content never stretches wider than this in a form, so a maximised panel keeps a readable measure.
    static let formMeasure: CGFloat = 680
}

enum PanelType {
    static let title = Font.system(size: 17, weight: .semibold)
    static let heading = Font.system(size: 13, weight: .semibold)
    static let section = Font.system(size: 12, weight: .semibold)
    static let body = Font.system(size: 13)
    static let bodyMedium = Font.system(size: 13, weight: .medium)
    static let secondary = Font.system(size: 12)
    static let caption = Font.system(size: 12)
    static let control = Font.system(size: 12.5, weight: .medium)
    static let mono = Font.system(size: 12, design: .monospaced)
    static let keycap = Font.system(size: 12, weight: .medium, design: .rounded)
}

// MARK: Colour

/// Contrast maths for the colour tokens; pure, so a later pass can check the tokens against their surfaces.
enum PanelContrast {
    static func luminance(_ color: NSColor) -> Double {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        func channel(_ value: CGFloat) -> Double {
            let v = Double(value)
            return v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel(rgb.redComponent) + 0.7152 * channel(rgb.greenComponent) + 0.0722 * channel(rgb.blueComponent)
    }

    static func ratio(_ a: NSColor, _ b: NSColor) -> Double {
        let x = luminance(a), y = luminance(b)
        return (max(x, y) + 0.05) / (min(x, y) + 0.05)
    }

    /// The panel accent (the active Space theme's, `PanelPalette.current`; never the system accent, which may be red),
    /// darkened until white text on it reads at 4.6:1 or better.
    static func accentFill() -> NSColor {
        var color = PanelPalette.current.nsColor
        for _ in 0..<12 where ratio(color, .white) < 4.6 { color = color.blended(withFraction: 0.1, of: .black) ?? color }
        return color
    }

    /// The accent as text or a glyph on `surface`: darkened (light surfaces) or lightened (dark ones) until it reads at 4.6:1.
    static func accentText(on surface: NSColor, dark: Bool) -> NSColor {
        var color = PanelPalette.current.nsColor
        for _ in 0..<12 where ratio(color, surface) < 4.6 { color = color.blended(withFraction: 0.1, of: dark ? .white : .black) ?? color }
        return color
    }
}

enum PanelColor {
    private static func rgb(_ hex: UInt32, _ alpha: CGFloat) -> NSColor {
        NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
    }

    private static func isDark(_ appearance: NSAppearance) -> Bool {
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    private static func pair(light: UInt32, dark: UInt32, lightAlpha: CGFloat = 1, darkAlpha: CGFloat = 1) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            isDark(appearance) ? rgb(dark, darkAlpha) : rgb(light, lightAlpha)
        })
    }

    // Surfaces. The window sits on a material; the tint keeps text contrast whatever is behind the window.
    static let backdropTint = pair(light: 0xF5F5F7, dark: 0x1E1E21, lightAlpha: 0.78, darkAlpha: 0.78)
    static let card = pair(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 0.9, darkAlpha: 0.07)
    static let cardStroke = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.1)
    static let separator = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.12)
    static let field = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.1)
    static let fieldStroke = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.1, darkAlpha: 0.12)
    static let control = pair(light: 0xFFFFFF, dark: 0xFFFFFF, lightAlpha: 1, darkAlpha: 0.12)
    static let controlStroke = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.16, darkAlpha: 0.16)
    static let hover = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.06, darkAlpha: 0.1)
    static let pressed = pair(light: 0x000000, dark: 0xFFFFFF, lightAlpha: 0.12, darkAlpha: 0.16)

    // Text. Secondary is 6.3:1 on the light window and 5.6:1 on a dark card; tertiary is for glyphs, never for text.
    static let textPrimary = pair(light: 0x1D1D1F, dark: 0xF2F2F5)
    static let textSecondary = pair(light: 0x5A5A60, dark: 0xA6A6AD)
    static let glyph = pair(light: 0x6E6E73, dark: 0x8E8E95)

    // Status. Each reads at 4.5:1 or better on a card in its mode.
    static let danger = pair(light: 0xB3261E, dark: 0xFF8A80)
    static let success = pair(light: 0x1B7F3B, dark: 0x6FD28A)
    static let warning = pair(light: 0x8A5A00, dark: 0xFFC24D)
    static let dangerFill = pair(light: 0xB3261E, dark: 0xB3261E)

    // Accent: the active Space theme's (PanelKit.swift, `PanelPalette`), calm blue without one; kept legible.
    static let accentFill = Color(nsColor: NSColor(name: nil) { _ in PanelContrast.accentFill() })
    static let accentText = Color(nsColor: NSColor(name: nil) { appearance in
        let dark = isDark(appearance)
        let flat = dark ? PanelRGB(hex: 0x2B2B2D) : PanelRGB.white
        return PanelContrast.accentText(on: PanelPalette.textSurface(scheme: dark ? .dark : .light, fallback: flat, theme: PanelPalette.currentTheme).nsColor, dark: dark)
    })
    static let accentWash = Color(nsColor: NSColor(name: nil) { appearance in
        PanelPalette.current.nsColor.withAlphaComponent(isDark(appearance) ? 0.22 : 0.14)
    })
    static let focusRing = Color(nsColor: NSColor(name: nil) { appearance in
        PanelPalette.current.nsColor.withAlphaComponent(isDark(appearance) ? 0.85 : 0.7)
    })
}

// MARK: Motion

enum PanelMotion {
    /// Sections, sheets and banners: 0.16 s ease-out, none under Reduce Motion.
    static func reveal(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.16) }
    static func hover(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.12) }
}

private struct PanelRevealModifier<Value: Equatable>: ViewModifier {
    let value: Value
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View { content.animation(PanelMotion.reveal(reduced), value: value) }
}

private struct PanelAppearModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content.transition(reduced ? .identity : .opacity.combined(with: .offset(y: -4)))
    }
}

extension View {
    /// Animates changes to `value` with the panel curve; nothing under Reduce Motion.
    func panelAnimation<Value: Equatable>(_ value: Value) -> some View { modifier(PanelRevealModifier(value: value)) }
    /// A banner or section that fades in and out as its condition changes (pair with `panelAnimation`).
    func panelAppear() -> some View { modifier(PanelAppearModifier()) }
}

// MARK: Windows

/// The window sizes panels share. Content size and minimum content size, in points.
enum PanelWindowKind {
    /// Settings-like forms and editors: Site Search, Profile Settings, Site Settings.
    case form
    /// Lists with a toolbar: Shortcuts, Downloads, Archive.
    case list
    /// Large editors: Site Styles.
    case wide
    /// Fixed-width dialogs sized by their content: Translate, Import, Theme.
    case dialog
    /// Small tool windows: Ask on Page, Link Summary, Capture portrait.
    case utility

    var size: NSSize {
        switch self {
        case .form: return NSSize(width: 600, height: 560)
        case .list: return NSSize(width: 560, height: 600)
        case .wide: return NSSize(width: 800, height: 700)
        case .dialog: return NSSize(width: 560, height: 420)
        case .utility: return NSSize(width: 480, height: 420)
        }
    }

    var minimum: NSSize {
        switch self {
        case .form: return NSSize(width: 520, height: 380)
        case .list: return NSSize(width: 440, height: 360)
        case .wide: return NSSize(width: 640, height: 600)
        case .dialog: return NSSize(width: 460, height: 300)
        case .utility: return NSSize(width: 380, height: 300)
        }
    }
}

@MainActor
enum PanelWindow {
    /// A titled window of one of the shared sizes. Dialog windows are not resizable.
    static func make(_ kind: PanelWindowKind, resizable: Bool? = nil, miniaturizable: Bool = false) -> NSWindow {
        let canResize = resizable ?? (kind != .dialog)
        var style: NSWindow.StyleMask = [.titled, .closable]
        if canResize { style.insert(.resizable) }
        if miniaturizable { style.insert(.miniaturizable) }
        let window = PanelNSWindow(contentRect: NSRect(origin: .zero, size: kind.size), styleMask: style, backing: .buffered, defer: false)
        if canResize { window.contentMinSize = kind.minimum }
        return window
    }

    /// The hosting view of a panel's content. Its size is the window's, never the other way round: with SwiftUI's default
    /// sizing the window grows to the content's ideal height (a scrolling list asks for every row), which opened panels
    /// two or three screens tall.
    static func hosting<Content: View>(_ root: Content) -> NSHostingView<Content> {
        let view = PanelHostingView(rootView: root)
        view.sizingOptions = []
        return view
    }
}

/// Every panel's content view. NSHostingView refuses the first mouse-down on an inactive window, so the click that
/// brought a panel forward was swallowed and the control needed a second click; this view takes it as a normal click.
/// The sidebar's and the top strip's hosts inherit it: their buttons sit over a page that Chromium owns, in a window that is
/// often not key (a Page Tools panel is key while it shows), so a swallowed first click read as "needs several clicks".
class PanelHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// The window of every panel: always able to be key, and brought forward as the key window of an active app. Ordering a
/// window front while Flare is still in the background (the engine owns activation) left it visible but not key, so the
/// first click only activated it.
class PanelNSWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        super.makeKeyAndOrderFront(sender)
    }

    override func orderFront(_ sender: Any?) {
        if !NSApp.isActive { NSApp.activate(ignoringOtherApps: true) }
        super.orderFront(sender)
        if !isKeyWindow { makeKey() }
    }
}

// MARK: Backdrop

struct PanelVisualEffect: NSViewRepresentable {
    let material: NSVisualEffectView.Material
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = material
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { view.material = material }
}

/// The window material under every panel, with a tint that keeps text legible on any desktop.
struct PanelBackdrop: View {
    var material: NSVisualEffectView.Material = .windowBackground
    var body: some View {
        ZStack {
            PanelVisualEffect(material: material)
            PanelColor.backdropTint
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

extension View {
    /// The shared panel root: fills the window, sits on the panel material and uses the panel's default text and buttons.
    func panelRoot(material: NSVisualEffectView.Material = .windowBackground) -> some View {
        frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(PanelBackdrop(material: material))
            .font(PanelType.body)
            .foregroundStyle(PanelColor.textPrimary)
            .tint(PanelColor.accentFill)
            .panelContainerButtonStyle(PanelButtonStyle())
    }
}

// MARK: Header, toolbar, scrolling form

/// The title area at the top of a panel: a tile, a title, one line of explanation and trailing actions, over a hairline.
struct PanelHeader<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .center, spacing: PanelSpace.m) {
                if let symbol { PanelIconTile(symbol: symbol, size: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(PanelType.title).foregroundStyle(PanelColor.textPrimary).lineLimit(2).truncationMode(.middle)
                        .accessibilityAddTraits(.isHeader)
                    if let subtitle {
                        Text(subtitle).font(PanelType.secondary).foregroundStyle(PanelColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: PanelSpace.m)
                trailing
            }
            .padding(.horizontal, PanelSpace.l).padding(.vertical, PanelSpace.m)
            PanelDivider(inset: 0)
        }
    }
}

extension PanelHeader where Trailing == EmptyView {
    init(title: String, subtitle: String? = nil, symbol: String? = nil) {
        self.init(title: title, subtitle: subtitle, symbol: symbol) { EmptyView() }
    }
}

/// A bar under the header for a search field and the list's own actions.
struct PanelToolbar<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: PanelSpace.s) { content }
                .padding(.horizontal, PanelSpace.l).padding(.vertical, PanelSpace.s)
            PanelDivider(inset: 0)
        }
    }
}

/// A scrolling column of sections with the panel's margins and a readable measure.
struct PanelForm<Content: View>: View {
    var spacing: CGFloat = PanelSpace.l
    @ViewBuilder let content: Content
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: spacing) { content }
                .padding(.horizontal, PanelSpace.xl).padding(.vertical, PanelSpace.xl)
                .frame(maxWidth: PanelMetric.formMeasure, alignment: .leading)
                .frame(maxWidth: .infinity)
        }
    }
}

// MARK: Sections, cards, rows

private struct PanelCardModifier: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(PanelColor.card))
            .clipShape(shape)
            .overlay(shape.strokeBorder(PanelColor.cardStroke, lineWidth: PanelMetric.hairline))
    }
}

extension View {
    /// An inset grouped card: fill, hairline border, rounded corners; its rows draw their own separators.
    func panelCard(radius: CGFloat = PanelRadius.medium) -> some View { modifier(PanelCardModifier(radius: radius)) }
}

/// A titled group drawn as one card, with an optional footnote and an optional control beside the title.
struct PanelSection<Accessory: View, Content: View>: View {
    var title: String?
    var footer: String?
    let accessory: Accessory
    let content: Content

    init(title: String? = nil, footer: String? = nil, @ViewBuilder accessory: () -> Accessory, @ViewBuilder content: () -> Content) {
        self.title = title; self.footer = footer; self.accessory = accessory(); self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: PanelSpace.s) {
            if title != nil || Accessory.self != EmptyView.self {
                HStack(spacing: PanelSpace.s) {
                    if let title {
                        Text(title).font(PanelType.section).foregroundStyle(PanelColor.textSecondary).accessibilityAddTraits(.isHeader)
                    }
                    Spacer(minLength: PanelSpace.s)
                    accessory
                }.padding(.leading, PanelSpace.xs)
            }
            VStack(spacing: 0) { content }.panelCard()
            if let footer {
                Text(footer).font(PanelType.caption).foregroundStyle(PanelColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, PanelSpace.xs)
            }
        }
    }
}

extension PanelSection where Accessory == EmptyView {
    init(title: String? = nil, footer: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, footer: footer, accessory: { EmptyView() }, content: content)
    }
}

/// A hairline between rows, inset like their text (zero for a full-width rule).
struct PanelDivider: View {
    var inset: CGFloat = PanelSpace.l
    var body: some View {
        Rectangle().fill(PanelColor.separator).frame(height: PanelMetric.hairline)
            .padding(.leading, inset).accessibilityHidden(true)
    }
}

/// A rounded tile with a symbol: the icon slot of rows, headers and empty states. Neutral unless a caller passes a tint.
struct PanelIconTile: View {
    let symbol: String
    var size: CGFloat = PanelMetric.iconTile
    var tint: Color = PanelColor.textSecondary
    var wash: Color = PanelColor.field

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.46, weight: .semibold))
            .foregroundStyle(tint)
            .frame(width: size, height: size)
            .background(RoundedRectangle(cornerRadius: size > 32 ? PanelRadius.medium : PanelRadius.small, style: .continuous).fill(wash))
            .accessibilityHidden(true)
    }
}

/// A form row: optional icon, a title with an optional explanation, and a trailing control.
struct PanelRow<Trailing: View>: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: PanelSpace.m) {
            if let symbol { PanelIconTile(symbol: symbol) }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(PanelType.bodyMedium).foregroundStyle(PanelColor.textPrimary).fixedSize(horizontal: false, vertical: true)
                if let subtitle {
                    Text(subtitle).font(PanelType.secondary).foregroundStyle(PanelColor.textSecondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: PanelSpace.m)
            trailing
        }
        .padding(.horizontal, PanelSpace.l).padding(.vertical, PanelSpace.s)
        .frame(minHeight: PanelMetric.minRow + PanelSpace.s)
    }
}

struct PanelToggleRow: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @Binding var isOn: Bool
    var body: some View {
        PanelRow(title: title, subtitle: subtitle, symbol: symbol) {
            Toggle(title, isOn: $isOn).toggleStyle(PanelKitSwitchStyle()).labelsHidden().accessibilityLabel(title)
        }
    }
}

/// A row whose trailing control is a pop-up menu.
struct PanelPickerRow<Value: Hashable, Options: View>: View {
    let title: String
    var subtitle: String?
    var symbol: String?
    @Binding var selection: Value
    var width: CGFloat = 220
    @ViewBuilder let options: Options
    var body: some View {
        PanelRow(title: title, subtitle: subtitle, symbol: symbol) {
            Picker(title, selection: $selection) { options }
                .labelsHidden().fixedSize().frame(minWidth: 0, maxWidth: width, alignment: .trailing)
        }
    }
}

private struct PanelHoverModifier: ViewModifier {
    var radius: CGFloat
    @StateObject private var hovering = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content
            .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(hovering.on ? PanelColor.hover : Color.clear))
            .onHover { hovering.on = $0 }
            .animation(PanelMotion.hover(reduced), value: hovering.on)
    }
}

extension View {
    /// A row in a plain list: panel padding, a minimum height and a hover wash.
    func panelListRow(hover: Bool = true) -> some View {
        padding(.horizontal, PanelSpace.l).padding(.vertical, PanelSpace.s)
            .frame(minHeight: PanelMetric.minRow, alignment: .center)
            .modifier(PanelHoverOptional(enabled: hover))
    }
}

private struct PanelHoverOptional: ViewModifier {
    let enabled: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if enabled { content.modifier(PanelHoverModifier(radius: PanelRadius.small)) } else { content }
    }
}

// MARK: Buttons

enum PanelButtonKind { case primary, secondary, destructive, plain }

/// Primary (accent fill), secondary (raised control), destructive (red text, red wash on hover) and plain (text only) buttons with a hover
/// state and a pressed state. The keyboard focus ring comes from `PanelFocusRing` (see `buttonStyle(_:)` below).
struct PanelButtonStyle: ButtonStyle {
    var kind: PanelButtonKind = .secondary
    var compact = false
    func makeBody(configuration: Configuration) -> some View {
        PanelButtonBody(configuration: configuration, kind: kind, compact: compact)
    }
}

private struct PanelButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let kind: PanelButtonKind
    let compact: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var hovering = Flag()

    private var foreground: Color {
        switch kind {
        case .primary: return .white
        case .secondary: return PanelColor.textPrimary
        case .destructive: return PanelColor.danger
        case .plain: return PanelColor.accentText
        }
    }

    private var fill: Color {
        switch kind {
        case .primary: return PanelColor.accentFill
        case .secondary: return PanelColor.control
        case .destructive: return hovering.on && enabled ? PanelColor.danger.opacity(0.14) : PanelColor.control
        case .plain: return Color.clear
        }
    }

    private var stroke: Color {
        switch kind {
        case .primary: return Color.clear
        case .secondary: return PanelColor.controlStroke
        case .destructive: return PanelColor.controlStroke
        case .plain: return Color.clear
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.small, style: .continuous)
        configuration.label
            .font(PanelType.control)
            .foregroundStyle(foreground)
            .padding(.horizontal, kind == .plain ? PanelSpace.s : PanelSpace.m)
            .frame(minHeight: compact ? PanelMetric.compactControlHeight : PanelMetric.controlHeight)
            .background(shape.fill(fill))
            .overlay(shape.fill(hovering.on && enabled && kind != .destructive ? PanelColor.hover : Color.clear))
            .overlay(shape.fill(configuration.isPressed ? PanelColor.pressed : Color.clear))
            .overlay(shape.strokeBorder(stroke, lineWidth: PanelMetric.hairline))
            .opacity(enabled ? 1 : 0.45)
            .contentShape(shape)
            .onHover { hovering.on = $0 }
            .animation(PanelMotion.hover(reduced), value: hovering.on)
    }
}

/// A square glyph button (edit, delete, restore): quiet until hovered, red for destructive ones.
struct PanelIconButtonStyle: ButtonStyle {
    var destructive = false
    /// Full-contrast glyph at rest, for icon-only rows floating over a material (the capture card).
    var strong = false
    func makeBody(configuration: Configuration) -> some View {
        PanelIconButtonBody(configuration: configuration, destructive: destructive, strong: strong)
    }
}

private struct PanelIconButtonBody: View {
    let configuration: ButtonStyleConfiguration
    let destructive: Bool
    var strong = false
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var hovering = Flag()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.small, style: .continuous)
        let tone = hovering.on ? (destructive ? PanelColor.danger : PanelColor.textPrimary) : (strong ? PanelColor.textPrimary : PanelColor.textSecondary)
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(tone)
            .frame(width: PanelMetric.iconTile, height: PanelMetric.iconTile)
            .background(shape.fill(configuration.isPressed ? PanelColor.pressed : (hovering.on ? PanelColor.hover : Color.clear)))
            .opacity(enabled ? 1 : 0.4)
            .contentShape(shape)
            .onHover { hovering.on = $0 }
            .animation(PanelMotion.hover(reduced), value: hovering.on)
    }
}

/// A value shown as a button, such as a recorded shortcut: a chip that turns accent-washed while it records.
struct PanelChipStyle: ButtonStyle {
    var active = false
    var placeholder = false
    func makeBody(configuration: Configuration) -> some View {
        PanelChipBody(configuration: configuration, active: active, placeholder: placeholder)
    }
}

private struct PanelChipBody: View {
    let configuration: ButtonStyleConfiguration
    let active: Bool
    let placeholder: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.accessibilityReduceMotion) private var reduced
    @StateObject private var hovering = Flag()

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.small, style: .continuous)
        configuration.label
            .font(PanelType.keycap)
            .foregroundStyle(placeholder || active ? PanelColor.textSecondary : PanelColor.textPrimary)
            .padding(.horizontal, PanelSpace.s)
            .frame(minWidth: 92, minHeight: PanelMetric.compactControlHeight)
            .background(shape.fill(active ? PanelColor.accentWash : (hovering.on ? PanelColor.hover : PanelColor.field)))
            .overlay(shape.strokeBorder(active ? PanelColor.focusRing : PanelColor.fieldStroke, lineWidth: active ? 1 : PanelMetric.hairline))
            .opacity(configuration.isPressed ? 0.8 : 1)
            .contentShape(shape)
            .onHover { hovering.on = $0 }
            .animation(PanelMotion.hover(reduced), value: hovering.on)
    }
}

// MARK: Fields

/// A single-line text field: a filled rounded box with a hairline and a focus ring.
struct PanelTextField: View {
    let placeholder: String
    @Binding var text: String
    var label: String?
    var monospaced = false
    @FocusState private var focused: Bool

    var body: some View {
        TextField(placeholder, text: $text)
            .textFieldStyle(.plain)
            .font(monospaced ? PanelType.mono : PanelType.body)
            .focused($focused)
            .accessibilityLabel(label ?? placeholder)
            .padding(.horizontal, PanelSpace.m)
            .frame(minHeight: PanelMetric.fieldHeight)
            .modifier(PanelFieldChrome(focused: focused))
    }
}

private struct PanelFieldChrome: ViewModifier {
    let focused: Bool
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.small + 2, style: .continuous)
        content
            .background(shape.fill(PanelColor.field))
            .overlay(shape.strokeBorder(focused ? PanelColor.focusRing : PanelColor.fieldStroke, lineWidth: focused ? 2 : PanelMetric.hairline))
    }
}

extension View {
    /// The field box for an editor or other control that cannot be a `PanelTextField`.
    func panelFieldChrome(focused: Bool = false) -> some View { modifier(PanelFieldChrome(focused: focused)) }
}

/// A search box: magnifier, the field, a clear button while there is text, and optional trailing controls.
struct PanelSearchField<Trailing: View>: View {
    let placeholder: String
    let label: String
    @Binding var text: String
    @ViewBuilder let trailing: Trailing
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: PanelSpace.s) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(PanelColor.glyph)
            TextField(placeholder, text: $text)
                .textFieldStyle(.plain).font(PanelType.body).focused($focused).accessibilityLabel(label)
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").font(.system(size: 12)) }
                    .buttonStyle(.plain).foregroundStyle(PanelColor.glyph).help("Clear").accessibilityLabel("Clear search")
            }
            trailing
        }
        .padding(.horizontal, PanelSpace.m)
        .frame(minHeight: PanelMetric.fieldHeight)
        .modifier(PanelFieldChrome(focused: focused))
    }
}

extension PanelSearchField where Trailing == EmptyView {
    init(placeholder: String, label: String, text: Binding<String>) {
        self.init(placeholder: placeholder, label: label, text: text) { EmptyView() }
    }
}

// MARK: Status, empty and loading states

enum PanelNoticeKind { case error, warning, info, success }

/// An inline banner for a refusal, a warning or a result. The text stays in the primary colour; the tint carries the kind.
struct PanelNotice: View {
    let kind: PanelNoticeKind
    let text: String
    /// When set, the notice has a Dismiss button (a 24 pt target) so a stale message never has to wait for a rebuild.
    var onDismiss: (() -> Void)?

    private var tint: Color {
        switch kind {
        case .error: return PanelColor.danger
        case .warning: return PanelColor.warning
        case .success: return PanelColor.success
        case .info: return PanelColor.textSecondary
        }
    }

    private var symbol: String {
        switch kind {
        case .error: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.medium, style: .continuous)
        HStack(alignment: .top, spacing: PanelSpace.s) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(tint).accessibilityHidden(true)
            Text(text).font(PanelType.secondary).foregroundStyle(PanelColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            if let onDismiss {
                Button(action: onDismiss) {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold)).foregroundStyle(PanelColor.glyph)
                        .frame(width: 24, height: 24).contentShape(Rectangle())
                }
                .buttonStyle(.plain).modifier(PanelFocusRing(radius: PanelRadius.small, inset: -1)).help("Dismiss").accessibilityLabel("Dismiss")
            }
        }
        .padding(PanelSpace.m)
        .background(shape.fill(tint.opacity(0.1)))
        .overlay(shape.strokeBorder(tint.opacity(0.3), lineWidth: PanelMetric.hairline))
        .panelAppear()
    }
}

/// What a list or panel shows when there is nothing to list: a glyph, a title, one sentence and an optional action.
struct PanelEmptyState: View {
    let symbol: String
    let title: String
    var message: String?
    var actionTitle: String?
    var action: (() -> Void)?

    var body: some View {
        VStack(spacing: PanelSpace.m) {
            Image(systemName: symbol).font(.system(size: 22, weight: .regular)).foregroundStyle(PanelColor.glyph)
                .frame(width: 52, height: 52)
                .background(Circle().fill(PanelColor.field)).accessibilityHidden(true)
            VStack(spacing: PanelSpace.xs) {
                Text(title).font(PanelType.heading).foregroundStyle(PanelColor.textPrimary)
                if let message {
                    Text(message).font(PanelType.secondary).foregroundStyle(PanelColor.textSecondary)
                        .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
                }
            }
            if let actionTitle, let action {
                Button(actionTitle, action: action).buttonStyle(PanelButtonStyle(kind: .primary))
            }
        }
        .frame(maxWidth: 340).padding(PanelSpace.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

/// A small spinner with its explanation.
struct PanelLoading: View {
    let text: String
    var body: some View {
        HStack(spacing: PanelSpace.s) {
            ProgressView().controlSize(.small)
            Text(text).font(PanelType.secondary).foregroundStyle(PanelColor.textSecondary)
        }
    }
}

/// Key caps for a shortcut such as "⇧⌘L" (modifiers apart from the key).
struct PanelKeycaps: View {
    let shortcut: String
    var body: some View {
        HStack(spacing: 3) {
            ForEach(Array(KeyCaps.keys(shortcut).enumerated()), id: \.offset) { _, key in
                Text(key).font(PanelType.keycap).foregroundStyle(PanelColor.textPrimary)
                    .frame(minWidth: 20, minHeight: 20).padding(.horizontal, key.count > 1 ? 5 : 0)
                    .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(PanelColor.field))
                    .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).strokeBorder(PanelColor.fieldStroke, lineWidth: PanelMetric.hairline))
            }
        }
    }
}

/// A status pill ("Paused", "Failed", "JavaScript on"): coloured text on a wash of the same colour.
struct PanelBadge: View {
    let text: String
    var tint: Color = PanelColor.textSecondary
    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(tint)
            .padding(.horizontal, PanelSpace.s - 1).padding(.vertical, 2)
            .background(Capsule().fill(tint.opacity(0.12)))
    }
}

// MARK: Layout

/// Lays children out left to right and wraps to a new line when the width runs out: button rows that must stay readable
/// in a narrow panel.
struct PanelFlowLayout: Layout {
    var spacing: CGFloat = PanelSpace.s
    var lineSpacing: CGFloat = PanelSpace.s

    private func arrange(_ subviews: Subviews, width: CGFloat) -> (positions: [CGPoint], size: CGSize) {
        var positions: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            let size = subview.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width { x = 0; y += lineHeight + lineSpacing; lineHeight = 0 }
            positions.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (positions, CGSize(width: widest, height: y + lineHeight))
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(subviews, width: proposal.width ?? .infinity).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let laid = arrange(subviews, width: bounds.width)
        for (subview, position) in zip(subviews, laid.positions) {
            subview.place(at: CGPoint(x: bounds.minX + position.x, y: bounds.minY + position.y), proposal: .unspecified)
        }
    }
}

// MARK: Keyboard focus ring

/// The panel focus ring, drawn when the control it wraps holds keyboard focus. `@FocusState` bound with `.focused` follows
/// the Button (or field) it is applied to, so it does not rely on `@Environment(\.isFocused)` inside a ButtonStyle.
struct PanelFocusRing: ViewModifier {
    var radius: CGFloat = PanelRadius.small
    var inset: CGFloat = -2
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content
            .focused($focused)
            .overlay(
                RoundedRectangle(cornerRadius: radius - inset, style: .continuous)
                    .inset(by: inset)
                    .strokeBorder(PanelColor.focusRing, lineWidth: 2)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            )
    }
}

private extension View {
    /// The environment-wide style, applied without the ring (it would wrap a whole container).
    func plainButtonStyle<S: ButtonStyle>(_ style: S) -> some View { buttonStyle(style) }
}

extension View {
    /// Panel buttons: the style plus the focus ring. This overload is chosen for the panel styles, so every
    /// `Button(...).buttonStyle(PanelButtonStyle(...))` in a panel gets the ring at the Button itself.
    func buttonStyle(_ style: PanelButtonStyle) -> some View { plainButtonStyle(style).modifier(PanelFocusRing()) }
    func buttonStyle(_ style: PanelIconButtonStyle) -> some View { plainButtonStyle(style).modifier(PanelFocusRing(inset: -1)) }
    func buttonStyle(_ style: PanelChipStyle) -> some View { plainButtonStyle(style).modifier(PanelFocusRing()) }
    /// A style set on a container (a root or a group of buttons): no ring around the group.
    func panelContainerButtonStyle<S: ButtonStyle>(_ style: S) -> some View { plainButtonStyle(style) }
}

// MARK: Segmented control

/// A segmented choice; drawn as the kit's pill (`PanelPillPicker`): a quiet track with a raised neutral thumb, no accent
/// fill. Each segment is a Button with its title as accessibility label and the selected trait; the group carries `label`
/// and the selected title as value. Segments take keyboard focus individually and show the panel focus ring.
struct PanelSegmentedControl<Value: Hashable>: View {
    let label: String
    let options: [(title: String, value: Value)]
    @Binding var selection: Value
    var width: CGFloat?

    var body: some View {
        PanelPillPicker(label: label, options: options, selection: $selection, width: width)
    }
}
