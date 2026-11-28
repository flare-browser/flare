import SwiftUI

/// Overlay for the transient `FeedbackModel` toast. It is laid over the whole content area and aligned to the top, so
/// it shows just below the page toolbar whether or not the sidebar is visible. By default it never takes clicks or
/// focus; VoiceOver is told through `FeedbackModel`'s announcement rather than by moving focus here.
///
/// With `interactive` (the Chromium window) a toast is dismissed by a click or a swipe to the right, shows its optional
/// action button, and holds its timer while the pointer is over it. Toasts stack when the model's `stackLimit` allows:
/// the newest is at the bottom and older ones are dimmed and slightly smaller.
struct FeedbackToast: View {
    @ObservedObject var model: FeedbackModel
    /// Distance from the window top to the toast: the window chrome allowance (34) plus the 40pt toolbar and a gap, so
    /// the default clears the toolbar with the sidebar hidden. Pass a smaller value when the sidebar is shown.
    var topInset: CGFloat = 82
    /// Clicks, swipes, hover and the action button. Off keeps the original click-through toast.
    var interactive = false
    /// Where the bubbles are, in the window's global space, whenever they change. A host that lets clicks pass through
    /// its empty areas (Flare's page area belongs to Chromium's view) uses it to keep clicks on the bubbles.
    var onFrames: (([CGRect]) -> Void)? = nil
    @Environment(\.flareReducedMotion) private var reduced
    @Environment(\.accessibilityReduceMotion) private var systemReduced
    private var reduceMotion: Bool { reduced || systemReduced }

    var body: some View {
        let toasts = model.toasts
        VStack(spacing: 8) {
            ForEach(Array(toasts.enumerated()), id: \.element.id) { index, toast in
                let depth = toasts.count - 1 - index
                ToastBubble(toast: toast, model: model, interactive: interactive, reduceMotion: reduceMotion)
                    .scaleEffect(reduceMotion ? 1 : 1 - 0.04 * CGFloat(depth))
                    .opacity(depth == 0 ? 1 : max(0.45, 0.78 - 0.18 * Double(depth - 1)))
                    .allowsHitTesting(interactive)
                    .transition(reduceMotion ? .identity : .opacity.combined(with: .offset(y: -8)).combined(with: .scale(scale: 0.96, anchor: .top)))
            }
        }
        .padding(.top, topInset)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onPreferenceChange(ToastFramesKey.self) { onFrames?(Array($0.values)) }
        .animation(reduceMotion ? nil : FlareMotion.selection(false), value: toasts)
        // The frame around the bubbles has no hit-testable content, so it is click-through even when `interactive`.
        .allowsHitTesting(interactive)
    }
}

private struct ToastFramesKey: PreferenceKey {
    static var defaultValue: [Int: CGRect] = [:]
    static func reduce(value: inout [Int: CGRect], nextValue: () -> [Int: CGRect]) { value.merge(nextValue()) { $1 } }
}

/// Horizontal offset of a toast being swiped. The CLT toolchain has no `@State` macro, so it is an object.
private final class ToastDrag: ObservableObject { @Published var x: CGFloat = 0 }

private struct ToastBubble: View {
    let toast: FeedbackModel.Toast
    let model: FeedbackModel
    let interactive: Bool
    let reduceMotion: Bool
    @Environment(\.colorScheme) private var scheme
    @StateObject private var drag = ToastDrag()

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: toast.kind == .success ? "checkmark" : "exclamationmark.circle")
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(toast.kind == .success ? Color.green : Color.orange)
            Text(toast.message).lineLimit(2)
            if interactive, let action = toast.action {
                Button(action.title) { model.perform(toast.id) }
                    .buttonStyle(ToastActionStyle())
            }
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(.primary)
        .padding(.horizontal, 13).padding(.vertical, 8)
        // Tap, swipe and hover live on the bubble's background, under the content, so the action button above them
        // receives its own click instead of the bubble dismissing itself first.
        .background(Capsule().fill(.regularMaterial)
            .modifier(ToastInteraction(enabled: interactive, id: toast.id, model: model, drag: drag, reduceMotion: reduceMotion)))
        .overlay(Capsule().strokeBorder(Color.primary.opacity(FlareChrome.hairline(scheme)), lineWidth: 0.5).allowsHitTesting(false))
        .background(GeometryReader { geometry in
            Color.clear.preference(key: ToastFramesKey.self, value: [toast.id: geometry.frame(in: .global)])
        })
        .shadow(color: .black.opacity(scheme == .dark ? 0.3 : 0.16), radius: FlareChrome.Shadow.rest.radius, y: FlareChrome.Shadow.rest.y)
        .frame(maxWidth: 420)
        .offset(x: drag.x)
        .opacity(1 - min(0.6, Double(max(0, drag.x)) / 240))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(toast.message)
        .modifier(ToastAccessibilityActions(toast: toast, model: model, interactive: interactive))
    }
}

private struct ToastInteraction: ViewModifier {
    let enabled: Bool
    let id: Int
    let model: FeedbackModel
    @ObservedObject var drag: ToastDrag
    let reduceMotion: Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .contentShape(Capsule())
                .onTapGesture { model.dismiss(id) }
                .gesture(DragGesture(minimumDistance: 8)
                    .onChanged { drag.x = max(0, $0.translation.width) }
                    .onEnded { value in
                        if value.translation.width > 60 || value.predictedEndTranslation.width > 140 { model.dismiss(id) }
                        else if reduceMotion { drag.x = 0 }
                        else { withAnimation(.easeOut(duration: FlareChrome.Duration.hover)) { drag.x = 0 } }
                    })
                .onHover { inside in if inside { model.pause(id) } else { model.resume(id) } }
        } else { content }
    }
}

private struct ToastAccessibilityActions: ViewModifier {
    let toast: FeedbackModel.Toast
    let model: FeedbackModel
    let interactive: Bool

    func body(content: Content) -> some View {
        if interactive {
            if let action = toast.action {
                content
                    .accessibilityAction(named: action.title) { model.perform(toast.id) }
                    .accessibilityAction(named: "Dismiss") { model.dismiss(toast.id) }
            } else {
                content.accessibilityAction(named: "Dismiss") { model.dismiss(toast.id) }
            }
        } else { content }
    }
}

private struct ToastActionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ToastActionLabel(label: configuration.label, pressed: configuration.isPressed)
    }
}

private struct ToastActionLabel<Label: View>: View {
    let label: Label
    let pressed: Bool
    @StateObject private var hover = Flag()
    var body: some View {
        label
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(.primary)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Capsule().fill(Color.accentColor.opacity(pressed ? 0.42 : hover.on ? 0.32 : 0.22)))
            .onHover { hover.on = $0 }
    }
}
