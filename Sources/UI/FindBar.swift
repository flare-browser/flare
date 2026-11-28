import SwiftUI

/// Find in page: the engine does the matching (`FindPage.find`); this is the bar, shared by both apps. ⏎ / ⇧⏎ go to the
/// next / previous match, Esc closes it. WebKit reports whether a match exists, not how many, so there Flare counts the
/// visible text for "3 of 12"; Chromium reports the count and the highlighted match itself.
struct FindBar: View {
    @ObservedObject var find: FindModel
    /// When set, Tab in the field steps to the next match (Shift-Tab the previous) instead of leaving the bar. The Chromium
    /// app sets it, where an unhandled Tab would move into the page view behind the bar.
    var tabStepsMatches = false
    /// When set (with `tabStepsMatches`), the arrows and Done take keyboard focus: Option-Tab in the field moves onto them, Tab and
    /// Shift-Tab walk them, Space or Return acts, Escape closes. WebKit leaves it off and keeps its behaviour.
    var keyboardControls = false
    @FocusState private var focused: FindControl?
    @Environment(\.colorScheme) private var scheme
    private func keys(_ control: FindControl) -> FindControlKeys { FindControlKeys(enabled: keyboardControls, control: control, focus: $focused, find: find) }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(FindBarInk.hint(scheme)).accessibilityHidden(true)
            CommandTextField(text: find.query, focusToken: find.focusToken, placeholder: "Find in page", fontSize: 13,
                             onChange: { find.setQuery($0) },
                             onSubmit: { shift in shift ? find.previous() : find.next() },
                             onCancel: { find.close() },
                             onTab: {
                                 guard tabStepsMatches else { return false }
                                 if keyboardControls, NSEvent.modifierFlags.contains(.option) { focused = .previous; return true }
                                 if NSEvent.modifierFlags.contains(.shift) { find.previous() } else { find.next() }
                                 return true
                             })
                .frame(width: 180, height: 22)
            if find.status == .notFound {
                // A status, not an error or a destructive action: quiet secondary ink, as the match count.
                Text("No matches").font(.system(size: 11, weight: .medium)).foregroundStyle(FindBarInk.label(scheme)).accessibilityLabel("No matches")
            } else if let label = find.position.label {
                Text(label).font(.system(size: 11).monospacedDigit()).foregroundStyle(FindBarInk.label(scheme)).accessibilityLabel("Match \(label)")
            }
            IconButton(symbol: "chevron.up", help: "Previous Match (⇧⌘G)", enabled: !find.query.isEmpty) { find.previous() }
                .modifier(keys(.previous))
            IconButton(symbol: "chevron.down", help: "Next Match (⌘G)", enabled: !find.query.isEmpty) { find.next() }
                .modifier(keys(.next))
            if find.canAskPage {
                Button("Ask on Page") { find.askPage() }.controlSize(.small)
                    .help("Ask a question about this page using your local model")
            }
            Button("Done") { find.close() }.controlSize(.small).frame(minHeight: 28).accessibilityLabel("Close find bar")
                .modifier(keys(.done))
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Find in page")
        .padding(.horizontal, 10).padding(.vertical, 5)
        .background(FindBarBacking(scheme: scheme))
        .overlay(RoundedRectangle(cornerRadius: FlareChrome.Radius.row, style: .continuous)
            .strokeBorder(Color.primary.opacity(FlareChrome.hairline(scheme) * 1.5), lineWidth: 0.75))
        .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.20), radius: FlareChrome.Shadow.rest.radius + 3, y: FlareChrome.Shadow.rest.y + 1)
        .padding(10)
        .transition(.opacity.combined(with: .move(edge: .top)))
    }

}

/// The bar sits over arbitrary page content, so its text never depends on what is behind it: a blurred material under a
/// near-opaque fill of the scheme's own surface colour, with ink strengths chosen to hold WCAG contrast on that fill
/// (`ChromiumThemeContrast` ratios: 4.5 for text, 3 for icons) even over a pure black or white page.
enum FindBarInk {
    /// Opacity of the fill over the material.
    static let fillOpacity = 0.94
    /// The fill colour (sRGB grey) in each scheme.
    static func surface(_ scheme: ColorScheme) -> Double { scheme == .dark ? 0.16 : 0.97 }
    /// Alpha of the label colour for counts and statuses (text) and for the search glyph (icon).
    static let labelAlpha = 0.88
    static let hintAlpha = 0.80
    static func label(_ scheme: ColorScheme) -> Color { Color.primary.opacity(labelAlpha) }
    static func hint(_ scheme: ColorScheme) -> Color { Color.primary.opacity(hintAlpha) }
}

private struct FindBarBacking: View {
    let scheme: ColorScheme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: FlareChrome.Radius.row, style: .continuous)
        shape.fill(.regularMaterial).overlay(shape.fill(Color(white: FindBarInk.surface(scheme)).opacity(FindBarInk.fillOpacity)))
    }
}

fileprivate enum FindControl: Int, CaseIterable { case previous, next, done }

/// Keyboard focus, Space/Return, Tab and Escape for one find-bar control; a no-op unless `enabled`.
fileprivate struct FindControlKeys: ViewModifier {
    let enabled: Bool
    let control: FindControl
    let focus: FocusState<FindControl?>.Binding
    let find: FindModel
    @Environment(\.colorScheme) private var scheme

    /// The ring follows the bar's own focus state when it owns focus; otherwise the shared ring tracks the system's.
    func body(content: Content) -> some View {
        if enabled { focusable(content).overlay(ring) } else { content.flareFocusRing(radius: FlareChrome.Radius.control) }
    }

    private var ring: some View {
        RoundedRectangle(cornerRadius: FlareChrome.Radius.control + 1.5, style: .continuous).inset(by: -1.5)
            .strokeBorder(FlareChrome.focusRing(scheme), lineWidth: 2)
            .opacity(focus.wrappedValue == control ? 1 : 0).allowsHitTesting(false)
    }

    @ViewBuilder private func focusable(_ content: Content) -> some View {
        if #available(macOS 14.0, *) {
            content.focusable().focused(focus, equals: control)
                .onKeyPress(.space) { activate(); return .handled }
                .onKeyPress(.return) { activate(); return .handled }
                .onKeyPress(.escape) { find.close(); return .handled }
                .onKeyPress(.tab) {
                    let all = FindControl.allCases
                    let step = NSEvent.modifierFlags.contains(.shift) ? all.count - 1 : 1
                    focus.wrappedValue = all[(control.rawValue + step) % all.count]
                    return .handled
                }
        } else {
            content.focusable().focused(focus, equals: control)
        }
    }

    private func activate() {
        switch control {
        case .previous: if !find.query.isEmpty { find.previous() }
        case .next: if !find.query.isEmpty { find.next() }
        case .done: find.close()
        }
    }
}
