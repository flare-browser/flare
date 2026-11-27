import SwiftUI
import AppKit

extension WorkspaceTheme {
    /// nil means "follow the system"; otherwise the chrome drawn over this theme must use the chosen scheme.
    var forcedColorScheme: ColorScheme? {
        switch appearance {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
    var forcedNSAppearance: NSAppearance? {
        switch appearance {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

private struct ThemeSchemeModifier: ViewModifier {
    let forced: ColorScheme?
    @Environment(\.colorScheme) private var inherited
    func body(content: Content) -> some View { content.environment(\.colorScheme, forced ?? inherited) }
}

extension View {
    /// Draws this view in the theme's chosen light/dark appearance; a nil or system theme changes nothing.
    func workspaceThemeAppearance(_ theme: WorkspaceTheme?) -> some View { modifier(ThemeSchemeModifier(forced: theme?.forcedColorScheme)) }
}

/// The one renderer for a workspace theme: an effective base, a color field anchored at the theme's points, and an
/// optional texture. The app window and the theme designer both draw this view, so previews cannot drift from the app.
/// It is deterministic: every layer is a bounded Canvas that redraws only when the theme or its size changes.
struct WorkspaceThemeSurface: View {
    let theme: WorkspaceTheme
    @Environment(\.colorScheme) private var inheritedScheme

    init(theme: WorkspaceTheme) { self.theme = theme }

    var body: some View {
        let theme = theme.sanitized()
        let dark = (theme.forcedColorScheme ?? inheritedScheme) == .dark
        ZStack {
            ThemeBaseLayer(finish: theme.finish, appearance: theme.appearance, dark: dark)
            ThemeFieldLayer(theme: theme)
            if theme.pattern != .none && theme.textureStrength > 0 { ThemeTextureLayer(theme: theme, dark: dark) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

private struct ThemeBaseLayer: View {
    let finish: SidebarFinish
    let appearance: Appearance
    let dark: Bool
    var body: some View {
        if finish == .glass { ThemeGlassMaterial(appearance: appearance) }
        else {
            switch appearance {
            case .system: Color(nsColor: .windowBackgroundColor)
            case .light: Color(white: 0.965)
            case .dark: Color(white: 0.115)
            }
        }
    }
}

private struct ThemeGlassMaterial: NSViewRepresentable {
    let appearance: Appearance
    private func apply(_ view: NSVisualEffectView) {
        view.appearance = appearance == .light ? NSAppearance(named: .aqua) : appearance == .dark ? NSAppearance(named: .darkAqua) : nil
    }
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar; view.blendingMode = .behindWindow; view.state = .followsWindowActiveState
        apply(view)
        return view
    }
    func updateNSView(_ view: NSVisualEffectView, context: Context) { apply(view) }
}

/// Soft glows centred on each point. Solid draws the first point as a flat wash.
private struct ThemeFieldLayer: View {
    let theme: WorkspaceTheme
    var body: some View {
        let alpha = min(0.95, theme.intensity * 1.25)
        let anchors: [(color: Color, x: Double, y: Double)] = theme.points.compactMap { point in
            WorkspaceTheme.rgb(point.hex).map { (Color(red: $0.r, green: $0.g, blue: $0.b), point.x, point.y) }
        }
        let solid = theme.finish == .solid
        Canvas { context, size in
            guard alpha > 0, size.width > 1, size.height > 1, let lead = anchors.first else { return }
            let bounds = Path(CGRect(origin: .zero, size: size))
            if solid { context.fill(bounds, with: .color(lead.color.opacity(alpha))); return }
            let radius = 0.8 * max(size.width, size.height)
            for anchor in anchors {
                let glow = Gradient(stops: [.init(color: anchor.color.opacity(alpha), location: 0),
                                            .init(color: anchor.color.opacity(alpha * 0.45), location: 0.5),
                                            .init(color: anchor.color.opacity(0), location: 1)])
                context.fill(bounds, with: .radialGradient(glow, center: CGPoint(x: anchor.x * size.width, y: anchor.y * size.height), startRadius: 0, endRadius: radius))
            }
        }
    }
}

private struct ThemeTextureLayer: View {
    let theme: WorkspaceTheme
    let dark: Bool
    var body: some View {
        let strength = theme.textureStrength
        let ink = (dark ? Color.white : Color.black).opacity(0.06 + 0.34 * strength)
        Canvas { context, size in
            guard size.width > 1, size.height > 1, let mark = ThemeTexture.path(theme.pattern, size: size, angle: theme.angle, strength: strength) else { return }
            if mark.filled { context.fill(mark.path, with: .color(ink)) }
            else { context.stroke(mark.path, with: .color(ink), lineWidth: 0.5 + 0.6 * strength) }
        }
    }
}

/// Texture geometry. Spacing grows with the surface so mark counts stay bounded however large the window gets.
enum ThemeTexture {
    static let maxMarks = 4096

    static func path(_ pattern: ThemePattern, size: CGSize, angle: Double, strength: Double) -> (path: Path, filled: Bool)? {
        let w = size.width, h = size.height
        var path = Path()
        switch pattern {
        case .none:
            return nil
        case .dots:
            let spacing = max(14, (w * h / Double(maxMarks)).squareRoot())
            let radius = 0.8 + 0.9 * strength
            var y = spacing / 2
            while y < h {
                var x = spacing / 2
                while x < w { path.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2)); x += spacing }
                y += spacing
            }
            return (path, true)
        case .grid:
            let spacing = max(24, max(w, h) / 80)
            var x = spacing
            while x < w { path.move(to: CGPoint(x: x, y: 0)); path.addLine(to: CGPoint(x: x, y: h)); x += spacing }
            var y = spacing
            while y < h { path.move(to: CGPoint(x: 0, y: y)); path.addLine(to: CGPoint(x: w, y: y)); y += spacing }
            return (path, false)
        case .diagonal:
            let spacing = max(14, (w + h) / 120)
            let r = angle * .pi / 180
            let normal = CGPoint(x: cos(r), y: sin(r)), along = CGPoint(x: -sin(r), y: cos(r))
            let reach = hypot(w, h)
            let projections = [CGPoint.zero, CGPoint(x: w, y: 0), CGPoint(x: 0, y: h), CGPoint(x: w, y: h)].map { $0.x * normal.x + $0.y * normal.y }
            guard let low = projections.min(), let high = projections.max() else { return nil }
            var k = (low / spacing).rounded(.up)
            while k * spacing < high {
                let center = CGPoint(x: normal.x * k * spacing, y: normal.y * k * spacing)
                path.move(to: CGPoint(x: center.x - along.x * reach, y: center.y - along.y * reach))
                path.addLine(to: CGPoint(x: center.x + along.x * reach, y: center.y + along.y * reach))
                k += 1
            }
            return (path, false)
        case .grain:
            // Deterministic speckle: the same surface size always draws the same grain, so redraws don't shimmer.
            let count = min(maxMarks, Int(w * h / 90))
            var seed: UInt64 = 0x5241_5947_5241_494E
            func next() -> Double { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Double(seed >> 11) / Double(1 << 53) }
            let size = 0.6 + 0.6 * strength
            for _ in 0..<count { path.addRect(CGRect(x: next() * w, y: next() * h, width: size, height: size)) }
            return (path, true)
        case .waves:
            let spacing = max(20, h / 50), step = max(5, w / 160), amplitude = 3 + 3 * strength
            var row: CGFloat = 0
            var y = spacing / 2
            while y < h {
                let phase: CGFloat = row * 0.7
                path.move(to: CGPoint(x: 0, y: y + amplitude * CGFloat(sin(Double(phase)))))
                var x = step
                while x <= w + step {
                    let angle = Double(x / 48 * 2 * .pi + phase)
                    path.addLine(to: CGPoint(x: x, y: y + amplitude * CGFloat(sin(angle)))); x += step
                }
                row += 1; y += spacing
            }
            return (path, false)
        }
    }
}
