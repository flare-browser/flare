import AppKit
import SwiftUI

// Kit replacements for the AppKit controls that draw in the system accent (red under a red system accent): a switch and a
// slider in the panel's Space accent (`panelAccent`), neutral when off. Both respect Reduce Motion and keep keyboard and
// VoiceOver use: the switch is a Toggle, the slider is adjustable and moves with the arrow keys while focused.

/// Sizes of the kit switch: the drawn track and the least hit area around it.
enum PanelKitSwitchMetrics {
    static let minTarget: CGFloat = 24
    static func track(compact: Bool) -> CGSize { CGSize(width: compact ? 26 : 32, height: compact ? 15 : 18) }
}

/// A switch for a kit panel: the accent fill when on, a neutral wash when off, a white knob that springs across.
struct PanelKitSwitchStyle: ToggleStyle {
    /// Draws the Toggle's label before the switch (for a short label such as "JS").
    var showsLabel = false
    var compact = false
    /// The whole row is the control: the Toggle's label (the caller's own layout and type) fills the width before the switch,
    /// so a click anywhere on the row flips it with one source of truth, one focus stop and the switch's accessibility.
    var fillsRow = false
    func makeBody(configuration: Configuration) -> some View {
        PanelKitSwitchBody(configuration: configuration, showsLabel: showsLabel, compact: compact, fillsRow: fillsRow)
    }
}

private struct PanelKitSwitchBody: View {
    let configuration: ToggleStyleConfiguration
    let showsLabel: Bool
    let compact: Bool
    let fillsRow: Bool
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelAccent) private var accent
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let track = PanelKitSwitchMetrics.track(compact: compact), width = track.width, height = track.height
        Button { withAnimation(PanelKitMotion.spring(reduced)) { configuration.isOn.toggle() } } label: {
            HStack(spacing: fillsRow ? 14 : 6) {
                if fillsRow {
                    configuration.label.frame(maxWidth: .infinity, alignment: .leading)
                } else if showsLabel {
                    configuration.label.font(.system(size: 11.5, weight: .medium))
                        .foregroundStyle(Color.primary.opacity(configuration.isOn ? 0.85 : 0.6))
                }
                ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(configuration.isOn ? PanelPalette.fill(accent).color : Color.primary.opacity(scheme == .dark ? 0.2 : 0.14))
                    Circle().fill(Color.white).padding(2)
                        .shadow(color: .black.opacity(0.22), radius: 1, y: 0.5)
                }
                .frame(width: width, height: height)
            }
            // The track keeps its drawn size; the hit area is padded to the 24 pt minimum target.
            .frame(minHeight: PanelKitSwitchMetrics.minTarget)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .modifier(PanelFocusRing(radius: height / 2))
        .opacity(enabled ? 1 : 0.45)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
        .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
    }
}

/// Pure maths of the kit slider: where a value sits on the track and which value a point on the track picks.
enum PanelKitSliderMath {
    /// The 0...1 position of `value` in `range` (clamped; 0 for an empty range).
    static func fraction(_ value: Double, in range: ClosedRange<Double>) -> Double {
        let span = range.upperBound - range.lowerBound
        guard span > 0, value.isFinite else { return 0 }
        return min(1, max(0, (value - range.lowerBound) / span))
    }

    /// The value at `fraction` of the track, snapped to `step` from the lower bound and kept in `range`.
    static func value(at fraction: Double, in range: ClosedRange<Double>, step: Double) -> Double {
        let f = fraction.isFinite ? min(1, max(0, fraction)) : 0
        let raw = range.lowerBound + f * (range.upperBound - range.lowerBound)
        guard step > 0 else { return raw }
        let snapped = range.lowerBound + ((raw - range.lowerBound) / step).rounded() * step
        return min(range.upperBound, max(range.lowerBound, snapped))
    }

    /// One keyboard or VoiceOver step: `step`, or a twentieth of the range when that is larger.
    static func nudge(_ value: Double, up: Bool, in range: ClosedRange<Double>, step: Double) -> Double {
        let amount = max(step, (range.upperBound - range.lowerBound) / 20)
        let next = value + (up ? amount : -amount)
        return Self.value(at: fraction(next, in: range), in: range, step: step)
    }
}

/// A slider for a kit panel: a thin neutral track, the filled part in the accent, a white knob.
struct PanelKitSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var step: Double = 1
    /// What VoiceOver reads as the value.
    var valueText: (Double) -> String = { "\(Int($0.rounded()))" }
    @Environment(\.isEnabled) private var enabled
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelAccent) private var accent

    var body: some View {
        GeometryReader { proxy in
            let knob: CGFloat = 16
            let travel = max(1, proxy.size.width - knob)
            let x = CGFloat(PanelKitSliderMath.fraction(value, in: range)) * travel
            ZStack(alignment: .leading) {
                Capsule().fill(Color.primary.opacity(scheme == .dark ? 0.18 : 0.12)).frame(height: 4)
                Capsule().fill(PanelPalette.fill(accent).color).frame(width: x + knob / 2, height: 4)
                Circle().fill(Color.white).frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.08), lineWidth: 0.5))
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                let fraction = Double((drag.location.x - knob / 2) / travel)
                value = PanelKitSliderMath.value(at: fraction, in: range, step: step)
            })
        }
        .frame(height: 20)
        .focusable()
        .modifier(PanelFocusRing(radius: 10))
        .onMoveCommand { direction in
            switch direction {
            case .left, .down: value = PanelKitSliderMath.nudge(value, up: false, in: range, step: step)
            case .right, .up: value = PanelKitSliderMath.nudge(value, up: true, in: range, step: step)
            @unknown default: break
            }
        }
        .opacity(enabled ? 1 : 0.45)
        .accessibilityElement()
        .accessibilityLabel(label)
        .accessibilityValue(valueText(value))
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: value = PanelKitSliderMath.nudge(value, up: true, in: range, step: step)
            case .decrement: value = PanelKitSliderMath.nudge(value, up: false, in: range, step: step)
            @unknown default: break
            }
        }
    }
}
