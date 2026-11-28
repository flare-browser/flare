import AppKit
import SwiftUI

// The compact theme picker. A dotted colour field with one handle per colour, appearance buttons,
// swatch pages, a wave for intensity and a dial for grain. Edits preview in the picker at once; the Space is saved only at
// commit points (the end of a drag, a tap), so a drag never rewrites the layout many times a second.
// No @State (the CLT build has no SwiftUI macros): per-gesture values live in @GestureState and small ObservableObjects.

// MARK: Pure logic

/// Colour and geometry rules for the picker, free of views so they can be tested without a window.
enum ThemePickerMath {
    /// Distance in points within which a press grabs an existing handle instead of moving the selected one.
    static let grabRadius: Double = 22

    /// A unit-square location for a pointer position on a square field of `side` points. Unknown extents give the centre.
    static func fieldUnit(_ location: CGPoint, side: CGFloat) -> (x: Double, y: Double) {
        (ThemeCanvasGeometry.unit(Double(location.x), extent: Double(side)), ThemeCanvasGeometry.unit(Double(location.y), extent: Double(side)))
    }

    /// Keeps a handle inside the field's colour disc, where the position still maps to a distinct colour.
    static func clampToDisc(x: Double, y: Double) -> (x: Double, y: Double) {
        let dx = (x.isFinite ? x : 0.5) - 0.5, dy = (y.isFinite ? y : 0.5) - 0.5
        let distance = hypot(dx, dy)
        guard distance > 0.5 else { return (0.5 + dx, 0.5 + dy) }
        return (0.5 + dx / distance * 0.5, 0.5 + dy / distance * 0.5)
    }

    /// The handle nearest a press on a field of `side` points, within `grabRadius`; nil when none is close enough.
    static func nearestHandle(to location: CGPoint, in points: [ThemeColorPoint], side: CGFloat) -> UUID? {
        points.map { point -> (UUID, Double) in
            let position = ThemeColorField.position(of: point.hex)
            return (point.id, hypot(position.x * Double(side) - Double(location.x), position.y * Double(side) - Double(location.y)))
        }
        .filter { $0.1 <= grabRadius }
        .min { $0.1 < $1.1 }?.0
    }

    /// Width of a swatch page arrow: at least the 24 pt target even in the narrow sidebar card.
    static func arrowWidth(compact: Bool) -> CGFloat { compact ? 24 : 26 }

    /// One arrow key on a slider-like control (the intensity wave, the grain dial): `step` up or down, kept within 0...1.
    static func nudge(_ value: Double, up: Bool, step: Double) -> Double {
        let base = value.isFinite ? value : 0
        return min(1, max(0, base + (up ? step : -step)))
    }

    /// One arrow key on a colour handle: the colour a `step` of the field to the right, left, up or down of `hex`, kept in the disc.
    /// The same move the handle's VoiceOver adjustment makes, so both routes land on the same colour.
    static let handleKeyStep: Double = 0.04
    static func nudgedHex(_ hex: String, dx: Double, dy: Double) -> String {
        let position = ThemeColorField.position(of: hex)
        let moved = clampToDisc(x: position.x + dx, y: position.y + dy)
        return ThemeColorField.hex(atX: moved.x, y: moved.y)
    }

    /// WCAG relative luminance of a valid hex colour; nil for anything else.
    static func luminance(_ hex: String) -> Double? {
        guard let rgb = WorkspaceTheme.rgb(hex) else { return nil }
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b)
    }

    static func contrast(_ a: Double, _ b: Double) -> Double {
        (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// Approximate luminance of the picker's surface: the appearance's base, pulled toward the theme's colours by its intensity.
    static func surfaceLuminance(_ theme: WorkspaceTheme, systemDark: Bool) -> Double {
        let dark = theme.appearance == .dark || (theme.appearance == .system && systemDark)
        let base = dark ? 0.02 : 0.9
        let tints = theme.points.compactMap { luminance($0.hex) }
        guard !tints.isEmpty else { return base }
        let weight = min(1, max(0, theme.intensity))
        return base * (1 - weight) + (tints.reduce(0, +) / Double(tints.count)) * weight
    }

    /// Whether glyphs drawn over the theme should be light. Follows the surface's luminance, not the system appearance.
    static func inkIsLight(_ theme: WorkspaceTheme, systemDark: Bool) -> Bool {
        let surface = surfaceLuminance(theme, systemDark: systemDark)
        return contrast(1, surface) >= contrast(0, surface)
    }

    /// The scheme the picker's own controls draw in (focus rings, help tags, anything AppKit colours): the one that matches
    /// its glyphs on the previewed theme, so the picker never mixes the system's appearance with the theme's ink.
    static func inkScheme(_ theme: WorkspaceTheme, systemDark: Bool) -> ColorScheme {
        inkIsLight(theme, systemDark: systemDark) ? .dark : .light
    }

    /// A second colour that sits well with `hex`: a third of the way round the field, at least moderately saturated.
    static func companion(of hex: String) -> String {
        guard let rgb = WorkspaceTheme.rgb(hex) else { return WorkspaceTheme.defaultSecondary }
        let (hue, saturation) = ThemeColorField.hueSaturation(rgb)
        return ThemeColorField.hexFrom(hue: hue + 1.0 / 3, saturation: max(0.35, saturation), brightness: ThemeColorField.brightness)
    }

    /// The wave's vertical offset at `x`: flat when subtle, more pronounced as the intensity grows.
    static func waveOffset(at x: Double, value: Double) -> Double {
        (2 + 9 * min(1, max(0, value))) * sin(x / 10)
    }

    /// Handle diameter on a field of `side` points: 32 on the floating panel's field, smaller on a narrow one.
    static func handleSize(side: CGFloat) -> CGFloat {
        guard side.isFinite else { return 32 }
        return min(32, max(22, side * 0.1))
    }

    /// A slider value for a pointer at `x` along a track of `width` points with `inset` at each end.
    static func sliderValue(x: Double, width: Double, inset: Double = 8) -> Double {
        guard x.isFinite, width.isFinite, width > inset * 2 else { return 0 }
        return min(1, max(0, (x - inset) / (width - inset * 2)))
    }

    /// The grain after dragging by `delta` points from `start`.
    static func dialValue(start: Double, delta: Double) -> Double {
        min(1, max(0, start + (delta.isFinite ? delta : 0) / 120))
    }
}

/// The swatch pages: a neutral page, Flare's colour pages from `ThemeColorField`, then the theme presets.
enum ThemeSwatchPage: Equatable {
    case colors([String])
    case themes([ThemePreset])
}

enum ThemeSwatches {
    static let neutral = ["#FFFFFF", "#EBEBEB", "#D4D4D4", "#B8B8B8", "#808080", "#5E5E5E", "#333333", "#1A1A1A", "#000000"]
    static let pages: [ThemeSwatchPage] = [.colors(neutral)] + ThemeColorField.presetPages.map { .colors($0) } + [.themes(WorkspaceTheme.presets)]
    /// Every page holds at most this many swatches, so the row keeps one width.
    static let slots = 9
    static func clamp(_ page: Int) -> Int { min(max(page, 0), pages.count - 1) }
}

// MARK: Draft

/// The theme being edited in the picker. `preview` changes only what the picker shows; `commit` stores the Space once and
/// only when the theme differs from what was last stored or shown at the start.
@MainActor
final class ThemePickerDraft: ObservableObject {
    struct Grab: Equatable { var id: UUID; var x: Double; var y: Double }

    @Published private(set) var theme: WorkspaceTheme
    @Published var selected: UUID
    @Published var page = 0
    @Published var error: String?
    @Published private(set) var savedWhileMonochrome = false
    /// While a handle is dragged it follows the pointer exactly; otherwise it sits where its colour maps on the field.
    @Published private(set) var grab: Grab?
    let monochromeActive: Bool
    /// Save attempts so far (a drag of any length is one).
    private(set) var saveCount = 0
    /// Supplies the parent's reason when `save` refuses.
    var failureReason: (() -> String?)?
    /// Called with every changed theme as it is previewed (a drag's intermediate values too), for a parent that shows the
    /// draft live somewhere else. It never stores anything; `save` is still the only commit.
    var onChange: ((WorkspaceTheme) -> Void)?
    private var saved: WorkspaceTheme
    private var dragOrigin: (x: Double, y: Double) = (0.5, 0.5)
    private var dragMoved = false
    /// Called by every `commit`, even when nothing changed, so a parent that throttles `onChange` can take the final theme.
    var onSettle: ((WorkspaceTheme) -> Void)?
    private let save: (WorkspaceTheme?) -> Bool

    /// `theme` is the Space's own theme, nil when it uses the app default; `inherited` is what the app default looks like.
    init(theme: WorkspaceTheme?, inherited: WorkspaceTheme?, monochromeActive: Bool, save: @escaping (WorkspaceTheme?) -> Bool) {
        let start = (theme ?? inherited ?? Self.neutralStart).sanitized()
        self.theme = start
        saved = start
        selected = start.points[0].id
        self.monochromeActive = monochromeActive
        self.save = save
    }

    /// One grey colour in the middle, for a Space with no theme and no app default to show.
    static var neutralStart: WorkspaceTheme {
        WorkspaceTheme(points: [ThemeColorPoint(id: UUID(), x: 0.5, y: 0.5, hex: "#6B7280")], intensity: WorkspaceTheme.defaultIntensity, finish: .gradient)
    }

    var noise: Double { theme.pattern == .grain ? theme.textureStrength : 0 }
    var canAddColor: Bool { theme.points.count < ThemeColorField.maxPickerColors && theme.canAddPoint }
    var canRemoveColor: Bool { theme.canRemovePoint }
    var hasUncommittedChange: Bool { theme != saved }

    func position(of point: ThemeColorPoint) -> (x: Double, y: Double) {
        if let grab, grab.id == point.id { return (grab.x, grab.y) }
        return ThemeColorField.position(of: point.hex)
    }

    // MARK: Preview and commit

    func preview(_ change: (inout WorkspaceTheme) -> Void) {
        var next = theme
        change(&next)
        next = next.sanitized()
        guard next != theme else { return }
        theme = next
        onChange?(next)
        error = nil
        savedWhileMonochrome = false
        if theme.point(selected) == nil { selected = theme.points.last?.id ?? theme.points[0].id }
    }

    /// Stores the Space when the theme changed. A refusal keeps the draft and shows why.
    @discardableResult
    func commit() -> Bool {
        guard theme != saved else { onSettle?(theme); return true }
        saveCount += 1
        if save(theme) {
            saved = theme
            error = nil
            savedWhileMonochrome = monochromeActive
            return true
        }
        error = failureReason?() ?? "This workspace could not be updated."
        return false
    }

    /// A tap: preview and commit as one step.
    func apply(_ change: (inout WorkspaceTheme) -> Void) {
        preview(change)
        commit()
    }

    // MARK: Actions

    func setAppearance(_ appearance: Appearance) { apply { $0.appearance = appearance } }

    func setSelectedColor(_ hex: String) {
        let id = selected
        apply { $0.setPointColor(id, hex: hex) }
    }

    func apply(preset: ThemePreset) {
        apply { $0.apply(preset) }
        selected = theme.points[0].id
    }

    func addColor() {
        guard canAddColor else { return }
        let base = theme.point(selected)?.hex ?? theme.points[0].hex
        var added: UUID?
        apply { added = $0.addPoint(hex: ThemePickerMath.companion(of: base)) }
        if let added { selected = added }
    }

    func removeSelected() {
        guard canRemoveColor, let index = theme.points.firstIndex(where: { $0.id == selected }) else { return }
        let id = selected
        apply { $0.removePoint(id) }
        if theme.point(selected) == nil { selected = theme.points[min(index, theme.points.count - 1)].id }
    }

    func setIntensity(unit: Double) {
        preview { $0.intensity = min(1, max(0, unit)) * WorkspaceTheme.intensityRange.upperBound }
    }

    func setNoise(_ value: Double, commitNow: Bool = false) {
        let clamped = min(1, max(0, value))
        preview { theme in
            if clamped < 0.02 { if theme.pattern == .grain { theme.pattern = .none } } else { theme.pattern = .grain; theme.textureStrength = clamped }
        }
        if commitNow { commit() }
    }

    func stepNoise() { setNoise(ThemeColorField.nextNoise(after: noise), commitNow: true) }

    // MARK: Field drag

    /// One pointer event of a drag on the field: the first picks the handle (the nearest one, else the selected one).
    func dragField(start: CGPoint, location: CGPoint, side: CGFloat) {
        if grab == nil {
            let id = ThemePickerMath.nearestHandle(to: start, in: theme.points, side: side) ?? selected
            let origin = theme.point(id).map { ThemeColorField.position(of: $0.hex) } ?? (x: 0.5, y: 0.5)
            dragOrigin = origin; dragMoved = false
            grab = Grab(id: id, x: origin.x, y: origin.y)
            selected = id
        }
        guard let current = grab, side > 0 else { return }
        // A plain click only selects; the colour changes once the pointer really moves, as an offset from where the handle was.
        if !dragMoved { guard hypot(location.x - start.x, location.y - start.y) >= 3 else { return }; dragMoved = true }
        let clamped = ThemePickerMath.clampToDisc(x: dragOrigin.x + Double(location.x - start.x) / Double(side),
                                                  y: dragOrigin.y + Double(location.y - start.y) / Double(side))
        grab = Grab(id: current.id, x: clamped.x, y: clamped.y)
        selected = current.id
        let hex = ThemeColorField.hex(atX: clamped.x, y: clamped.y)
        preview { $0.setPointColor(current.id, hex: hex) }
    }

    /// The pointer was released: the one commit point of a drag.
    func endField() {
        grab = nil
        commit()
    }
}

// MARK: Motion

enum ThemePickerMotion {
    static let glide = Animation.spring(response: 0.38, dampingFraction: 0.74)
    static let press = Animation.spring(response: 0.22, dampingFraction: 0.62)
    static let page = Animation.spring(response: 0.42, dampingFraction: 0.86)
}

private struct PickerPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.88 : 1)
            .animation(ThemePickerMotion.press, value: configuration.isPressed)
    }
}

// MARK: Picker

/// The picker on the theme's own surface. Glyph colour follows the surface's luminance, so it reads on pale and dark themes.
struct ThemeColorPicker: View {
    @ObservedObject var draft: ThemePickerDraft
    /// Opens the full designer; nil (the embedded picker) leaves the button out.
    let advanced: (() -> Void)?
    /// A fixed-width card (the floating panel) or one that takes the width it is given (inside the sidebar).
    let compact: Bool
    static let width: CGFloat = 382

    init(draft: ThemePickerDraft, advanced: @escaping () -> Void) { self.draft = draft; self.advanced = advanced; compact = false }

    /// The picker inside another panel: it fills the width offered, with no Advanced button.
    init(embedded draft: ThemePickerDraft) { self.draft = draft; advanced = nil; compact = true }

    var body: some View {
        ThemePickerContent(draft: draft, advanced: advanced, compact: compact)
            .workspaceThemeAppearance(draft.theme)
    }
}

private struct ThemePickerContent: View {
    @ObservedObject var draft: ThemePickerDraft
    let advanced: (() -> Void)?
    let compact: Bool
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    static let inset: CGFloat = 13
    static let compactInset: CGFloat = 10

    private var inset: CGFloat { compact ? Self.compactInset : Self.inset }
    private var radius: CGFloat { compact ? 16 : 22 }

    var body: some View {
        let inkScheme = ThemePickerMath.inkScheme(draft.theme, systemDark: scheme == .dark)
        let ink = inkScheme == .dark ? Color.white : Color(white: 0.08)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        VStack(spacing: compact ? 10 : 14) {
            field(ink)
            PickerSwatches(draft: draft, ink: ink, compact: compact)
            PickerControls(draft: draft, ink: ink, compact: compact)
            if draft.monochromeActive { notice(ink, "Flare is monochrome, so this theme shows once custom Space themes are on (Settings > Appearance).") }
            if let error = draft.error { notice(ink, error) }
        }
        // The controls follow the previewed theme's ink; the surface below keeps the scheme the theme is drawn in.
        .environment(\.colorScheme, inkScheme)
        .padding(inset)
        .frame(width: compact ? nil : ThemeColorPicker.width)
        .frame(maxWidth: compact ? .infinity : nil)
        .background(WorkspaceThemeSurface(theme: draft.theme).clipShape(shape))
        .clipShape(shape)
        .overlay(shape.strokeBorder(ink.opacity(0.14), lineWidth: 0.5))
        .animation(ThemePickerMotion.page, value: draft.error)
        // Springs and swatch paging stand still under Reduce Motion.
        .transaction { if reduced { $0.animation = nil } }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme color")
    }

    /// The floating panel's field has one fixed size; the embedded one is square at whatever width it is offered.
    @ViewBuilder private func field(_ ink: Color) -> some View {
        if compact {
            GeometryReader { geometry in
                PickerField(draft: draft, ink: ink, advanced: advanced, side: geometry.size.width, compact: true)
            }.aspectRatio(1, contentMode: .fit)
        } else {
            PickerField(draft: draft, ink: ink, advanced: advanced, side: ThemeColorPicker.width - Self.inset * 2, compact: false)
        }
    }

    private func notice(_ ink: Color, _ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(ink.opacity(0.75)).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
    }
}

// MARK: Field

private struct PickerField: View {
    @ObservedObject var draft: ThemePickerDraft
    let ink: Color
    let advanced: (() -> Void)?
    let side: CGFloat
    let compact: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 16, style: .continuous).fill(ink.opacity(0.07))
            PickerDotGrid(ink: ink)
            ForEach(draft.theme.points) { point in
                PickerHandle(draft: draft, point: point, side: side, ink: ink)
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .local)
            .onChanged { draft.dragField(start: $0.startLocation, location: $0.location, side: side) }
            .onEnded { _ in draft.endField() })
        .overlay(alignment: .top) { PickerModeRow(draft: draft, ink: ink, compact: compact).padding(.top, compact ? 8 : 14) }
        .overlay(alignment: .bottom) { PickerCountRow(draft: draft, ink: ink, compact: compact).padding(.bottom, compact ? 8 : 14) }
        .overlay(alignment: .bottomTrailing) {
            if let advanced {
                Button(action: advanced) {
                    Text("Advanced").font(.system(size: 11, weight: .medium)).foregroundStyle(ink.opacity(0.7))
                        .padding(.horizontal, 8).padding(.vertical, 5).contentShape(Rectangle())
                }
                .buttonStyle(PickerPressStyle()).padding(8).help("Open the full theme designer").accessibilityLabel("Advanced theme editor")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Color field")
    }
}

private struct PickerDotGrid: View {
    let ink: Color
    var body: some View {
        Canvas { context, size in
            let spacing: CGFloat = 17
            var path = Path()
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width { path.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)); x += spacing }
                y += spacing
            }
            context.fill(path, with: .color(ink.opacity(0.2)))
        }
        .accessibilityHidden(true)
    }
}

private struct PickerHandle: View {
    @ObservedObject var draft: ThemePickerDraft
    let point: ThemeColorPoint
    let side: CGFloat
    let ink: Color

    var body: some View {
        let position = draft.position(of: point)
        let target = CGPoint(x: position.x * side, y: position.y * side)
        let selected = point.id == draft.selected
        let size = ThemePickerMath.handleSize(side: side)
        Circle().fill(WorkspaceTheme.color(point.hex))
            .frame(width: size, height: size)
            .overlay(Circle().strokeBorder(Color.white, lineWidth: size < 28 ? 3 : 3.5))
            .scaleEffect(selected ? 1.12 : 0.92)
            .shadow(color: .black.opacity(0.3), radius: 3, y: 1)
            // Keyboard: Tab reaches the handle and the arrow keys move it, through the same edit the drag makes.
            .focusable()
            .flareFocusRing(radius: size / 2)
            .onMoveCommand { direction in
                let step = ThemePickerMath.handleKeyStep
                let move: (dx: Double, dy: Double)
                switch direction {
                case .left: move = (-step, 0)
                case .right: move = (step, 0)
                case .up: move = (0, -step)
                case .down: move = (0, step)
                @unknown default: return
                }
                let hex = ThemePickerMath.nudgedHex(point.hex, dx: move.dx, dy: move.dy)
                draft.selected = point.id
                draft.apply { _ = $0.setPointColor(point.id, hex: hex) }
            }
            .position(target)
            .animation(draft.grab == nil ? ThemePickerMotion.glide : nil, value: target)
            .animation(ThemePickerMotion.press, value: selected)
            .accessibilityElement()
            .accessibilityLabel("Color \(point.hex)")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .accessibilityAdjustableAction { direction in
                let hex = ThemePickerMath.nudgedHex(point.hex, dx: direction == .increment ? ThemePickerMath.handleKeyStep : -ThemePickerMath.handleKeyStep, dy: 0)
                draft.selected = point.id
                draft.apply { _ = $0.setPointColor(point.id, hex: hex) }
            }
    }
}

private struct PickerModeRow: View {
    @ObservedObject var draft: ThemePickerDraft
    let ink: Color
    let compact: Bool
    private static let modes: [(Appearance, String, String)] = [(.system, "sparkles", "Automatic"), (.light, "sun.max", "Light"), (.dark, "moon.fill", "Dark")]

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Self.modes, id: \.0) { mode, symbol, title in
                let on = draft.theme.appearance == mode
                Button { draft.setAppearance(mode) } label: {
                    Image(systemName: symbol).font(.system(size: 14, weight: .medium))
                        .foregroundStyle(ink.opacity(on ? 1 : 0.6))
                        .frame(width: compact ? 30 : 34, height: compact ? 30 : 34)
                        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(ink.opacity(on ? 0.16 : 0)))
                        .contentShape(Rectangle())
                }
                .buttonStyle(PickerPressStyle())
                .animation(ThemePickerMotion.glide, value: on)
                .help(title).accessibilityLabel(title).accessibilityAddTraits(on ? .isSelected : [])
            }
        }
    }
}

private struct PickerCountRow: View {
    @ObservedObject var draft: ThemePickerDraft
    let ink: Color
    let compact: Bool
    var body: some View {
        HStack(spacing: 10) {
            countButton("minus", "Remove color", draft.canRemoveColor) { draft.removeSelected() }
            countButton("plus", "Add color", draft.canAddColor) { draft.addColor() }
        }
    }

    private func countButton(_ symbol: String, _ help: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(ink.opacity(enabled ? 0.75 : 0.25))
                .frame(width: compact ? 30 : 34, height: compact ? 30 : 34).contentShape(Rectangle())
        }
        .buttonStyle(PickerPressStyle()).disabled(!enabled).help(help).accessibilityLabel(help)
    }
}

// MARK: Swatches

private struct PickerSwatches: View {
    @ObservedObject var draft: ThemePickerDraft
    let ink: Color
    let compact: Bool

    var body: some View {
        let page = ThemeSwatches.clamp(draft.page)
        HStack(spacing: compact ? 3 : 6) {
            arrow("chevron.left", "Previous colors", page > 0) { go(page - 1) }
            ZStack {
                swatches(ThemeSwatches.pages[page]).id(page)
                    .transition(.asymmetric(insertion: .opacity.combined(with: .scale(scale: 0.94)), removal: .opacity))
            }
            .frame(maxWidth: .infinity)
            arrow("chevron.right", "More colors", page < ThemeSwatches.pages.count - 1) { go(page + 1) }
        }
    }

    private func go(_ page: Int) { withAnimation(ThemePickerMotion.page) { draft.page = ThemeSwatches.clamp(page) } }

    private func arrow(_ symbol: String, _ help: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 13, weight: .semibold)).foregroundStyle(ink.opacity(enabled ? 0.7 : 0.2))
                .frame(width: ThemePickerMath.arrowWidth(compact: compact), height: 32).contentShape(Rectangle())
        }
        .buttonStyle(PickerPressStyle()).disabled(!enabled).help(help).accessibilityLabel(help)
    }

    /// The floating panel shows a page as one row; the narrow sidebar wraps it to rows of five (two rows on every page).
    @ViewBuilder private func swatches(_ page: ThemeSwatchPage) -> some View {
        if compact {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(maximum: 26), spacing: 5), count: 5), spacing: 5) { swatchButtons(page) }
        } else {
            HStack(spacing: 6) { swatchButtons(page) }
        }
    }

    @ViewBuilder private func swatchButtons(_ page: ThemeSwatchPage) -> some View {
        Group {
            switch page {
            case .colors(let list):
                ForEach(list, id: \.self) { hex in
                    Button { draft.setSelectedColor(hex) } label: { dot(WorkspaceTheme.color(hex)) }
                        .buttonStyle(PickerPressStyle()).help("Use this color").accessibilityLabel("Color \(hex)")
                }
            case .themes(let presets):
                ForEach(presets) { preset in
                    Button { draft.apply(preset: preset) } label: { presetDot(preset) }
                        .buttonStyle(PickerPressStyle()).help(preset.name).accessibilityLabel("\(preset.name) style")
                }
            }
        }
    }

    private func dot(_ color: Color) -> some View {
        Circle().fill(color).frame(width: compact ? nil : 25, height: compact ? nil : 25).aspectRatio(1, contentMode: .fit).overlay(Circle().strokeBorder(ink.opacity(0.22), lineWidth: 0.5))
    }

    private func presetDot(_ preset: ThemePreset) -> some View {
        var theme = preset.theme
        theme.finish = theme.finish == .glass ? .gradient : theme.finish
        theme.appearance = draft.theme.appearance
        return WorkspaceThemeSurface(theme: theme).frame(width: compact ? nil : 25, height: compact ? nil : 25).aspectRatio(1, contentMode: .fit).clipShape(Circle())
            .overlay(Circle().strokeBorder(ink.opacity(0.22), lineWidth: 0.5))
    }
}

// MARK: Intensity wave and grain dial

private struct PickerControls: View {
    @ObservedObject var draft: ThemePickerDraft
    let ink: Color
    let compact: Bool
    var body: some View {
        HStack(spacing: compact ? 8 : 16) {
            PickerWave(value: draft.theme.intensity / WorkspaceTheme.intensityRange.upperBound, ink: ink,
                       change: { draft.setIntensity(unit: $0) }, end: { draft.commit() })
                .frame(width: compact ? nil : 224, height: compact ? 40 : 44)
                .frame(maxWidth: compact ? .infinity : nil)
            PickerDial(value: draft.noise, ink: ink, change: { draft.setNoise($0) }, end: { draft.commit() }, step: { draft.stepNoise() })
                .frame(width: compact ? 52 : 84, height: 40)
        }
    }
}

/// Intensity as a wave: flat when subtle, more pronounced as the colours get stronger. Drag or click along it.
private struct PickerWave: View {
    let value: Double
    let ink: Color
    let change: (Double) -> Void
    let end: () -> Void
    @GestureState private var pressing = false

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, height = geometry.size.height
            let thumbX = 8 + CGFloat(value) * (width - 16)
            ZStack {
                Canvas { context, size in
                    let style = StrokeStyle(lineWidth: 2.5, lineCap: .round)
                    context.stroke(Self.wave(width: size.width, height: size.height, value: value, limit: size.width), with: .color(ink.opacity(0.28)), style: style)
                    context.stroke(Self.wave(width: size.width, height: size.height, value: value, limit: thumbX), with: .color(ink.opacity(0.85)), style: style)
                }
                Capsule().fill(Color.white).frame(width: 12, height: 30).shadow(color: .black.opacity(0.3), radius: 2, y: 1)
                    .scaleEffect(pressing ? 1.12 : 1).animation(ThemePickerMotion.press, value: pressing)
                    .position(x: thumbX, y: height / 2)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0)
                .updating($pressing) { _, state, _ in state = true }
                .onChanged { change(ThemePickerMath.sliderValue(x: Double($0.location.x), width: Double(width))) }
                .onEnded { _ in end() })
        }
        .help("Intensity")
        .focusable()
        .flareFocusRing(radius: 8)
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: change(ThemePickerMath.nudge(value, up: false, step: 0.05)); end()
            case .right, .up: change(ThemePickerMath.nudge(value, up: true, step: 0.05)); end()
            @unknown default: break
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Intensity")
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            change(ThemePickerMath.nudge(value, up: direction == .increment, step: 0.05)); end()
        }
    }

    private static func wave(width: CGFloat, height: CGFloat, value: Double, limit: CGFloat) -> Path {
        var path = Path()
        let mid = height / 2
        var x: CGFloat = 4
        path.move(to: CGPoint(x: x, y: mid))
        while x <= min(limit, width - 4) {
            path.addLine(to: CGPoint(x: x, y: mid + CGFloat(ThemePickerMath.waveOffset(at: Double(x), value: value))))
            x += 2
        }
        return path
    }
}

private final class DialDrag: ObservableObject {
    var start: Double?
    var moved = false
}

/// Grain: a dial with ticks. A click steps through none, light, medium, strong and full; dragging sets it.
private struct PickerDial: View {
    let value: Double
    let ink: Color
    let change: (Double) -> Void
    let end: () -> Void
    let step: () -> Void
    @StateObject private var drag = DialDrag()
    @GestureState private var pressing = false

    var body: some View {
        ZStack {
            Canvas { context, size in
                let center = CGPoint(x: size.width / 2, y: size.height / 2), radius = min(size.width, size.height) / 2 - 1
                for i in 0..<24 {
                    let angle = Double(i) / 24 * 2 * .pi
                    var tick = Path()
                    tick.move(to: CGPoint(x: center.x + (radius - 4) * sin(angle), y: center.y - (radius - 4) * cos(angle)))
                    tick.addLine(to: CGPoint(x: center.x + radius * sin(angle), y: center.y - radius * cos(angle)))
                    context.stroke(tick, with: .color(ink.opacity(Double(i) / 24 < value ? 0.85 : 0.25)), lineWidth: 1.5)
                }
            }
            .frame(width: 38, height: 38)
            Circle().fill(ink.opacity(0.3 + 0.4 * value)).frame(width: 22, height: 22)
                .overlay(PickerGrain(amount: value, ink: ink).clipShape(Circle()))
                .scaleEffect(pressing ? 0.92 : 1).animation(ThemePickerMotion.press, value: pressing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0)
            .updating($pressing) { _, state, _ in state = true }
            .onChanged { gesture in
                if drag.start == nil { drag.start = value }
                if abs(gesture.translation.width) > 3 || abs(gesture.translation.height) > 3 {
                    drag.moved = true
                    change(ThemePickerMath.dialValue(start: drag.start ?? 0, delta: Double(gesture.translation.width - gesture.translation.height)))
                }
            }
            .onEnded { _ in
                if drag.moved { end() } else { step() }
                drag.start = nil
                drag.moved = false
            })
        .help("Grain: click to step, drag to adjust")
        .focusable()
        .flareFocusRing(radius: 10)
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: change(ThemePickerMath.nudge(value, up: false, step: 0.25)); end()
            case .right, .up: change(ThemePickerMath.nudge(value, up: true, step: 0.25)); end()
            @unknown default: break
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Grain")
        .accessibilityValue(value < 0.02 ? "None" : "\(Int((value * 100).rounded())) percent")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { step() }
        .accessibilityAdjustableAction { direction in
            change(ThemePickerMath.nudge(value, up: direction == .increment, step: 0.25)); end()
        }
    }
}

private struct PickerGrain: View {
    let amount: Double
    let ink: Color
    var body: some View {
        Canvas { context, size in
            guard amount > 0.01 else { return }
            var seed: UInt64 = 7
            func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
            var path = Path()
            for _ in 0..<Int(40 + 120 * amount) { path.addRect(CGRect(x: next() * size.width, y: next() * size.height, width: 1, height: 1)) }
            context.fill(path, with: .color(ink.opacity(0.5 * amount)))
        }
    }
}
