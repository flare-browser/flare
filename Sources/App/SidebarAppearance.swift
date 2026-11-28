import SwiftUI
import AppKit

/// Shared sizing so drop-position math in `SidebarItemDrag` always matches the rendered row.
enum SidebarMetrics {
    // 36 pt rows on a 41 pt pitch, 14 pt regular titles,
    // bare 16 pt site icons, 10 pt corners.
    static let rowHeight: CGFloat = 36
    /// row pill radius about 12 (was 10).
    static let rowRadius: CGFloat = 12
    static let rowSpacing: CGFloat = 3
    /// The chosen interface font (Settings ▸ Appearance); empty family is the system font. Set from the stored settings.
    static var fontFamily = ""
    static var fontSize = CGFloat(AppSettings.defaultUIFontSize)
    /// `Font.custom(family, size:)` for a chosen family, else `.system(size:)`; `delta` offsets the chosen size.
    static func font(_ delta: CGFloat = 0, weight: Font.Weight = .regular) -> Font {
        let size = fontSize + delta
        return (fontFamily.isEmpty ? Font.system(size: size) : Font.custom(fontFamily, size: size)).weight(weight)
    }
    static var titleFont: Font { font() }
    /// The selected row's title is a touch heavier (medium) so it reads in light themes where the fill is faint.
    static var selectedTitleFont: Font { font(weight: .medium) }
    /// Squircle favourite tiles, wider than tall (, 4:3), about 40 pt high at a 242 pt sidebar; `tileHeight` is that nominal height for drop math.
    static let tileHeight: CGFloat = 46
    static let tileAspect: CGFloat = 1.5
    /// The row is filled: one to four Favorites take that many columns, more wrap at four.
    static func favoriteColumns(_ count: Int) -> Int { min(max(count, 1), tileColumns) }
    static let tileSpacing: CGFloat = 8
    /// Favorites are a row of square tiles: four per row, each as tall as it is wide.
    static let tileColumns = 4
    /// Tile corner radius, about 12.5 (medium confidence).
    static let tileRadius: CGFloat = 12
    /// Alpha of `Color.primary` in dark appearance (macOS labelColor is white at 85%); every fill below is scaled by it so the
    /// composited pixel, not the nominal alpha, matches.
    static let labelAlpha: Double = 0.85
    /// Unselected row title: the brightest title pixel is (223,227,232) on (54,71,97) in selected and unselected rows alike,
    /// which is white at 0.841/0.848/0.854. Opacity 1 on `Color.primary` composites to 0.85 (was 0.83, composited 0.71, Flare (215,211,213)).
    static let titleOpacity: Double = 1.0
    /// Horizontal inset of rows inside the sidebar (226 pt rows at 242 pt).
    static let rowInset: CGFloat = 8
    static let tileIcon: CGFloat = 24
    static let rowIcon: CGFloat = 16
    /// Close/mute hit target (>= 28 pt); the visible hover disc is `closeDisc`.
    static let closeSlot: CGFloat = 28
    static let closeDisc: CGFloat = 22
}

/// Semantic chrome tokens for the Chromium window. One place for radii, hairlines, shadows and
/// motion so the sidebar, command bar, page bar, toasts, Peek and Quick Window agree. Dark values follow measurements where
/// there are any; light values are derived (guesses, tune here). Every colour is a `Color.primary` alpha so it follows the appearance.
enum FlareChrome {
    /// Corner radius scale (points).
    enum Radius {
        static let chip: CGFloat = 5
        static let control: CGFloat = 8
        static let row: CGFloat = 12
        static let panel: CGFloat = 16
        static let card: CGFloat = 6
    }
    /// Hairlines: 1 device pixel (0.5 pt at 2x) drawn as `Color.primary` at this alpha.
    static func hairline(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.12 : 0.13 }
    /// Divider between sidebar sections.
    static func divider(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.14 : 0.12 }
    /// Soft shadow scale: (opacity, blur, y offset).
    enum Shadow {
        static let rest = (opacity: 0.14, radius: CGFloat(8), y: CGFloat(2))
        static let floating = (opacity: 0.22, radius: CGFloat(18), y: CGFloat(6))
        static let overlay = (opacity: 0.30, radius: CGFloat(32), y: CGFloat(12))
    }
    /// Durations (seconds). Hover and selection are 0.12 to 0.15 s ease-out; disclosure 0.15 s.
    enum Duration {
        static let hover: Double = 0.12
        static let selection: Double = 0.15
        static let disclosure: Double = 0.15
        static let toast: Double = 0.2
    }
    /// Text on opaque light surfaces: `.secondary` (about 60% label) is above 4.5:1 on white; `.tertiary` (about 25%) is not, so
    /// small hint text uses `secondary`.
    static func disclosure(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: Duration.disclosure) }
    /// Dimming of an unloaded tab title. Light needs less dimming to stay readable on a pale theme surface.
    static func unloadedOpacity(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.66 : 0.72 }
    /// Focus ring for keyboard-focusable chrome controls.
    static func focusRing(_ scheme: ColorScheme) -> Color { Color.accentColor.opacity(scheme == .dark ? 0.85 : 0.75) }
}

/// Fades the ends of a scrolling list into the sidebar surface. The scrolled content must add `edge` of vertical padding itself so a row at rest is not dimmed (`contentMargins` needs macOS 14).
struct SidebarScrollEdges: ViewModifier {
    var edge: CGFloat = 6
    func body(content: Content) -> some View {
        content
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: edge)
                    Rectangle().fill(.black)
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: edge)
                }
            )
    }
}
extension View {
    func sidebarScrollEdges(_ edge: CGFloat = 6) -> some View { modifier(SidebarScrollEdges(edge: edge)) }
}

/// Alpha values per appearance. Surfaces keep one hue and animate opacity only, so transitions never pass through grey.
struct SidebarPalette {
    let scheme: ColorScheme
    // Dark values are measured overlay alphas (hover 10%, selected 20%, tile 10% / 14.4% hovered). Light values are not
    // measured; they keep the earlier light-to-dark proportions (guesses, tune here).
    /// Nominal alphas for dark: the target white alpha (hover 0.10, selected 0.20, tile 0.10 / 0.144) divided by
    /// `SidebarMetrics.labelAlpha`. Stills against the same-pixel unfilled background gave 0.084 / 0.170 / 0.082 at the old 0.10 / 0.20 / 0.10.
    var hover: Double { scheme == .dark ? 0.10 / SidebarMetrics.labelAlpha : 0.06 }
    var pressed: Double { scheme == .dark ? 0.12 : 0.10 }
    /// Hairline outline of a multi-selected row and keyboard-focused chrome.
    var outline: Double { FlareChrome.hairline(scheme) * 1.7 }
    /// One neutral fill for the selected row; there is no outline or shadow.
    var selected: Double { scheme == .dark ? 0.20 / SidebarMetrics.labelAlpha : 0.12 }
    var tile: Double { scheme == .dark ? 0.10 / SidebarMetrics.labelAlpha : 0.06 }
    /// Extra alpha on a hovered tile (14.4% over 10%).
    var tileHover: Double { scheme == .dark ? 0.044 / SidebarMetrics.labelAlpha : 0.03 }
}

/// Resolves the in-app setting together with the system Reduce Motion preference.
private struct SidebarMotion<Value: Equatable>: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var system
    let setting: Bool
    let animation: (Bool) -> Animation?
    let value: Value

    func body(content: Content) -> some View {
        content.animation(animation(system || setting), value: value)
    }
}

extension View {
    func sidebarAnimation<Value: Equatable>(_ animation: @escaping (Bool) -> Animation?, reduced setting: Bool, value: Value) -> some View {
        modifier(SidebarMotion(setting: setting, animation: animation, value: value))
    }
}

/// Hairline between sidebar sections.
struct SidebarSectionDivider: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Rectangle().fill(Color.primary.opacity(FlareChrome.divider(scheme))).frame(height: 0.5)
            .padding(.horizontal, 6).padding(.vertical, 6).accessibilityHidden(true)
    }
}

/// Selection/hover surface shared by tab rows, folders and tiles.
struct SidebarSurface: View {
    let selected: Bool
    var hovered = false
    var radius: CGFloat = SidebarMetrics.rowRadius
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = SidebarPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        ZStack {
            shape.fill(Color.primary.opacity(hovered && !selected ? palette.hover : 0))
            shape.fill(Color.primary.opacity(selected ? palette.selected : 0))
        }
        .allowsHitTesting(false)
    }
}

/// Press feedback that scales only when motion is allowed.
struct SidebarPressStyle: ButtonStyle {
    var reduced = false

    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        PressBody(configuration: configuration, setting: reduced)
    }

    private struct PressBody: View {
        let configuration: ButtonStyleConfiguration
        let setting: Bool
        @Environment(\.accessibilityReduceMotion) private var system

        var body: some View {
            let reduced = system || setting
            configuration.label
                .scaleEffect(configuration.isPressed && !reduced ? 0.97 : 1)
                .opacity(configuration.isPressed ? 0.85 : 1)
                .animation(FlareMotion.hover(reduced), value: configuration.isPressed)
        }
    }
}

struct CloseTabButton: View {
    let visible: Bool
    let emphasized: Bool
    let help: String
    let reduced: Bool
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            Image(systemName: "xmark")
                .font(.system(size: 9.5, weight: .bold))
                .foregroundStyle(hover.on ? Color.primary : Color.secondary)
                .frame(width: SidebarMetrics.closeDisc, height: SidebarMetrics.closeDisc)
                .background(Circle().fill(Color.primary.opacity(hover.on ? 0.14 : 0)))
                .frame(width: visible ? SidebarMetrics.closeSlot : 0, height: SidebarMetrics.closeSlot)
                .clipped()
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced))
        .onHover { hover.on = $0 }
        .opacity(visible ? (emphasized ? 1 : 0.7) : 0)
        .allowsHitTesting(visible)
        .accessibilityHidden(true)
        .help(help)
        .sidebarAnimation(FlareMotion.hover, reduced: reduced, value: hover.on)
        .sidebarAnimation(FlareMotion.hover, reduced: reduced, value: visible)
    }
}

/// A workspace's identity mark: its glyph symbol if one is set, else its saved letter, else the name's initial.
/// Decorative: callers label the control around it with the workspace name.
struct WorkspaceMark: View {
    let badge: String
    let glyph: WorkspaceGlyph?
    var size: CGFloat = 15

    init(workspace: Workspace, size: CGFloat = 15) {
        self.init(badge:workspace.plainBadge,glyph:workspace.glyph,size:size)
    }
    init(badge: String, glyph: WorkspaceGlyph?, size: CGFloat = 15) {
        self.badge = badge; self.glyph = glyph; self.size = size
    }
    var body: some View {
        Group {
            if let glyph {
                Image(systemName: glyph.symbol).font(.system(size: size, weight: .regular))
            } else {
                Text(badge).font(.system(size: size - 1.5, weight: .semibold, design: .rounded))
            }
        }
        .accessibilityHidden(true)
    }
}

/// Where the sidebar search text matches a title (case and accent blind), for highlighting.
enum SidebarFilterText {
    static func ranges(in title: String, filter: String) -> [Range<String.Index>] {
        var found: [Range<String.Index>] = []
        for token in SearchText.tokens(filter) {
            var from = title.startIndex
            while from < title.endIndex, let r = title.range(of: token, options: [.caseInsensitive, .diacriticInsensitive], range: from..<title.endIndex) {
                found.append(r); from = r.upperBound
            }
        }
        return found
    }
    static func attributed(_ title: String, filter: String) -> AttributedString {
        var text = AttributedString(title)
        for r in ranges(in: title, filter: filter) {
            guard let range = Range(r, in: text) else { continue }
            text[range].inlinePresentationIntent = .stronglyEmphasized
            text[range].backgroundColor = Color.accentColor.opacity(0.28)
        }
        return text
    }
}

/// Engine-neutral content for an existing sidebar row. Actions remain with its caller.
struct SidebarPageLabel<Icon: View>: View {
    let title: String
    let selected: Bool
    var host: String? = nil
    /// The sidebar search text: matching parts of the title are drawn emphasised.
    var highlight = ""
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        HStack(spacing: 10) {
            icon()
            Text(SidebarFilterText.attributed(title, filter: highlight)).font(selected ? SidebarMetrics.selectedTitleFont : SidebarMetrics.titleFont).lineLimit(1).truncationMode(.tail)
                .foregroundStyle(selected ? Color.primary : Color.primary.opacity(SidebarMetrics.titleOpacity))
                // The row's highlight fades on selection; the title's weight and colour change at once. Animated, the text's
                // glyphs were interpolated and redrawn on every frame of the fade, most of a tab switch's drawing cost.
                .animation(nil, value: selected)
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .help(host != nil && !host!.isEmpty ? "\(title) — \(host!)" : title)
    }
}

struct SidebarNewTabButton: View {
    /// Shown selected while the command bar is open for a new tab .
    var selected = false
    var reduced = false
    let help: String
    let action: () -> Void
    @StateObject private var hover = Flag()

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "plus").font(.system(size: 12.5, weight: .medium)).frame(width: SidebarMetrics.rowIcon, height: SidebarMetrics.rowIcon)
                    .scaleEffect(hover.on && !reduced ? 1.08 : 1)
                Text("New Tab").font(SidebarMetrics.titleFont)
                Spacer(minLength: 0)
            }
            .padding(.leading, 10).padding(.trailing, 10).frame(height: SidebarMetrics.rowHeight)
            .background(SidebarSurface(selected: selected, hovered: hover.on))
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced))
        .foregroundStyle(selected || hover.on ? Color.primary : Color.secondary)
        .onHover { hover.on = $0 }
        .sidebarAnimation(FlareMotion.hover, reduced: reduced, value: hover.on)
        .accessibilityLabel("New Tab").accessibilityAddTraits(selected ? .isSelected : [])
        .help(help)
    }
}


/// Favorite tile presentation shared by both browser engines.
struct SidebarFavoriteButton<Icon: View>: View {
    let selected: Bool
    let title: String
    var reduced = false
    /// The site's own colour (from its icon): the tile is washed with it.
    var tint: Color? = nil
    let select: () -> Void
    @ViewBuilder var icon: () -> Icon
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = SidebarPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.tileRadius, style: .continuous)
        Button(action: select) {
            ZStack {
                if let tint {
                    shape.fill(tint.opacity(selected ? 0.34 : (hover.on ? 0.24 : 0.15)))
                } else {
                    shape.fill(Color.primary.opacity(selected ? 0 : (hover.on ? palette.tile + palette.tileHover : palette.tile)))
                    SidebarSurface(selected: selected, radius: SidebarMetrics.tileRadius)
                }
                icon()
            }
            .frame(maxWidth: .infinity, minHeight: SidebarMetrics.tileHeight, maxHeight: SidebarMetrics.tileHeight)
            .overlay(shape.strokeBorder(tint.map { $0.opacity(selected ? 0.75 : 0.30) }
                ?? Color.primary.opacity(hover.on && !selected ? FlareChrome.hairline(scheme) * 0.6 : 0), lineWidth: selected && tint != nil ? 1 : 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: .infinity, minHeight: SidebarMetrics.tileHeight, maxHeight: SidebarMetrics.tileHeight)
        .onHover { hover.on = $0; ($0 ? NSCursor.pointingHand : NSCursor.arrow).set() }
        .sidebarAnimation(FlareMotion.hover, reduced: reduced, value: hover.on)
        .sidebarAnimation(FlareMotion.selection, reduced: reduced, value: selected)
        .help(title.isEmpty ? "Favorite" : title)
        .accessibilityLabel(title.isEmpty ? "Favorite" : title)
        .accessibilityHint("Favorite page")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The backing a site icon needs to stay legible: black logos with transparent parts vanish on a dark sidebar and white ones on a light one.
enum SiteIconPlate: Equatable { case none, light, dark }

/// A site icon that knows its plate. Engines that do not compute one hand out plain `NSImage`s, which draw without.
final class SiteIconImage: NSImage {
    var plate: SiteIconPlate = .none
}

/// The original favicon slot. Engine adapters supply the observed image/host.
struct SidebarPageIcon: View {
    @Environment(\.colorScheme) private var colorScheme
    let host:String?
    var image:NSImage? = nil
    var customIcon:String? = nil
    var symbol:String? = nil
    /// The page is still loading. No spinner is drawn: until the site's icon arrives the slot stays quietly empty, and
    /// the letter tile appears only if the page finishes without one, so the icon never flips from a letter to the logo.
    var isLoading = false
    /// A blank New Tab: shows the Flare mark.
    var blankTab = false
    let size:CGFloat
    var body:some View {
        let shape = RoundedRectangle(cornerRadius:size * 0.3,style:.continuous)
        ZStack {
            if let symbol { Image(systemName:symbol).font(.system(size:size * 0.8)).frame(width:size,height:size) }
            else if let customIcon { Text(customIcon).font(.system(size:size * 0.82)).frame(width:size,height:size) }
            else {
                switch FaviconStyle.resolve(hasImage:image != nil,host:host,blankTab:blankTab) {
                case .image:
                    if let image {
                        let plate = (image as? SiteIconImage)?.plate ?? .none
                        if (plate == .light && colorScheme == .dark) || (plate == .dark && colorScheme == .light) {
                            shape.fill(plate == .light ? Color.white.opacity(0.9) : Color.black.opacity(0.7))
                            Image(nsImage:image).resizable().interpolation(.high).aspectRatio(contentMode:.fit).padding(size * 0.1)
                        } else { Image(nsImage:image).resizable().interpolation(.high).aspectRatio(contentMode:.fit) }
                    }
                case .monogram where isLoading:
                    shape.fill(Color.primary.opacity(0.08))
                case .monogram(let letter):
                    // Opaque fill darkened by the contrast owner until the white letter reads at 4.5:1 on every Space.
                    shape.fill(PanelPalette.monogramFill(hue:FaviconStyle.hue(for:host ?? "")).color)
                    Text(letter).font(.system(size:size * 0.55,weight:.bold,design:.rounded)).foregroundStyle(.white)
                case .local:
                    shape.fill(Color.primary.opacity(0.10))
                    Image(systemName:"network").font(.system(size:size * 0.55,weight:.medium)).foregroundStyle(.secondary)
                case .startPage:
                    if let mark = NSApp?.applicationIconImage { Image(nsImage:mark).resizable().interpolation(.high).aspectRatio(contentMode:.fit) }
                    else { Image(systemName:"flame.fill").font(.system(size:size * 0.7)).foregroundStyle(.orange) }
                case .blank:
                    shape.fill(Color.primary.opacity(0.12))
                    Image(systemName:"plus").font(.system(size:size * 0.45,weight:.bold)).foregroundStyle(.secondary)
                }
            }
        }.frame(width:size,height:size).clipShape(shape)
    }
}

/// Keyboard focus ring for a control, drawn from `FlareChrome.focusRing`. `@FocusState` bound with `.focused` tracks the
/// focus of the control this is applied to (a Button, or a container of one), which does not depend on reading
/// `isFocused` inside a ButtonStyle. Only shows while the control holds keyboard focus (Full Keyboard Access or Tab).
struct FlareFocusRingModifier: ViewModifier {
    var radius: CGFloat
    var inset: CGFloat = -1.5
    @FocusState private var focused: Bool
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        content
            .focused($focused)
            .overlay(
                RoundedRectangle(cornerRadius: radius - inset, style: .continuous)
                    .inset(by: inset)
                    .strokeBorder(FlareChrome.focusRing(scheme), lineWidth: 2)
                    .opacity(focused ? 1 : 0)
                    .allowsHitTesting(false)
            )
    }
}

extension View {
    /// The shared keyboard focus ring. `radius` is the control's own corner radius; the ring sits just outside it.
    func flareFocusRing(radius: CGFloat = FlareChrome.Radius.control, inset: CGFloat = -1.5) -> some View {
        modifier(FlareFocusRingModifier(radius: radius, inset: inset))
    }
}

extension View {
    /// Secondary text: the host's token when it supplies one (a Chromium panel passes its 4.5:1 token), otherwise the system
    /// `.secondary` exactly as before.
    @ViewBuilder func flareSecondaryText(_ color: Color?) -> some View {
        if let color { foregroundStyle(color) } else { foregroundStyle(.secondary) }
    }
}


/// The dominant colour of a site icon, for washing its Favorite tile. Near-grey icons give nil (the tile stays neutral).
enum SiteIconTint {
    private static let cache = NSCache<NSImage, NSColor>()
    private static let none = NSColor.clear
    static func color(_ image: NSImage?) -> Color? {
        guard let image else { return nil }
        if let hit = cache.object(forKey: image) { return hit == none ? nil : Color(nsColor: hit) }
        let found = compute(image)
        cache.setObject(found ?? none, forKey: image)
        return found.map { Color(nsColor: $0) }
    }
    private static func compute(_ image: NSImage) -> NSColor? {
        let side = 16
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                         isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        // Weight each pixel by opacity and saturation so a logo's colour wins over white/black outlines.
        var r = 0.0, g = 0.0, b = 0.0, w = 0.0
        for x in 0..<side { for y in 0..<side {
            guard let c = rep.colorAt(x: x, y: y), c.alphaComponent > 0.5 else { continue }
            let maxc = max(c.redComponent, c.greenComponent, c.blueComponent), minc = min(c.redComponent, c.greenComponent, c.blueComponent)
            let sat = maxc == 0 ? 0 : (maxc - minc) / maxc
            let weight = Double(c.alphaComponent) * Double(sat * sat) + 0.001
            r += Double(c.redComponent) * weight; g += Double(c.greenComponent) * weight; b += Double(c.blueComponent) * weight; w += weight
        } }
        guard w > 0.3 else { return nil }
        let color = NSColor(deviceRed: r / w, green: g / w, blue: b / w, alpha: 1)
        return color.saturationComponent < 0.18 ? nil : color
    }
}
