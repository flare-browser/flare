import SwiftUI
import AppKit

/// Short, interruptible transitions. Pointer tracking itself always runs without animation.
enum FlareMotion {
    static func hover(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.12) }
    static func selection(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.15) }
    /// Sidebar, panels and the command bar. The sidebar toggle completes in about 0.15 s (screen recording, 2026-10-28);
    /// the earlier spring reached position at a similar time but kept redrawing for half a second.
    static func chrome(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.18) }
}
private struct FlareReducedMotionKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var flareReducedMotion: Bool {
        get { self[FlareReducedMotionKey.self] }
        set { self[FlareReducedMotionKey.self] = newValue }
    }
}

struct FlarePressStyle: ButtonStyle {
    @Environment(\.flareReducedMotion) private var reduced
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed && !(reduced || systemReduced) ? 0.97 : 1)
            .animation(FlareMotion.hover(reduced || systemReduced), value: configuration.isPressed)
    }
}

/// Local UI flag. The CLT toolchain lacks SwiftUI's macro plugin, so @State is unavailable; @StateObject works.
final class Flag: ObservableObject { @Published var on = false }

/// How an `IconButton` looks and reports itself. Enabled is the caller's `enabled` and an enclosing `.disabled` together.
enum IconButtonRule {
    static let disabledOpacity = 0.4
    static func isEnabled(_ enabled: Bool, environment: Bool) -> Bool { enabled && environment }
    /// Disabled buttons dim as a whole and show no hover plate.
    static func opacity(enabled: Bool) -> Double { enabled ? 1 : disabledOpacity }
    static func hovering(_ hover: Bool, enabled: Bool) -> Bool { hover && enabled }
}

struct IconButton: View {
    let symbol: String
    let help: String
    var enabled = true
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.flareReducedMotion) private var reduced
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    @Environment(\.isEnabled) private var environmentEnabled

    var body: some View {
        let live = IconButtonRule.isEnabled(enabled, environment: environmentEnabled)
        let plate = IconButtonRule.hovering(hover.on, enabled: live)
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 30, height: 28)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.primary.opacity(plate ? 0.14 : 0.04)))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(plate ? 0.18 : 0.08), lineWidth: 0.5))
                .contentShape(Rectangle())
        }
        .buttonStyle(FlarePressStyle())
        .animation(FlareMotion.hover(reduced || systemReduced), value: hover.on)
        .accessibilityLabel(help)
        .foregroundStyle(Color.primary.opacity(0.78))
        .opacity(IconButtonRule.opacity(enabled: live))
        .disabled(!enabled)
        .onHover { hover.on = $0 }
        .help(help)
    }
}

