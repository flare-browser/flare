import AppKit
import SwiftUI

// Shared pieces of the Library's pages (Downloads, Site Styles, Archived Tabs) and of the standalone windows that reuse
// them. Everything draws in `Color.primary` opacities so it follows the scheme `chromiumThemeContrast` chose for the Space
// theme underneath. No @State (use Flag/@StateObject); macOS 13 APIs only.

// MARK: - Day grouping

/// The day bands a dated list is shown in, newest first.
enum LibraryDay: String, CaseIterable, Hashable {
    case today, yesterday, earlier

    var title: String {
        switch self {
        case .today: return "Today"
        case .yesterday: return "Yesterday"
        case .earlier: return "Earlier"
        }
    }

    /// The band `date` falls in, seen from `now`. A date after `now` (a clock change) counts as today.
    static func of(_ date: Date, now: Date, calendar: Calendar) -> LibraryDay {
        if date >= now || calendar.isDate(date, inSameDayAs: now) { return .today }
        guard let yesterday = calendar.date(byAdding: .day, value: -1, to: now) else { return .earlier }
        return calendar.isDate(date, inSameDayAs: yesterday) ? .yesterday : .earlier
    }

    /// `items` split into bands in `allCases` order; each band keeps the items' own order and empty bands are left out.
    static func group<Item>(_ items: [Item], date: (Item) -> Date, now: Date, calendar: Calendar) -> [(day: LibraryDay, items: [Item])] {
        var bands: [LibraryDay: [Item]] = [:]
        for item in items { bands[of(date(item), now: now, calendar: calendar), default: []].append(item) }
        return allCases.compactMap { day in bands[day].map { (day, $0) } }
    }
}

/// A site's host for display: lowercased, without a leading `www.`; nil for an address without one.
enum LibraryHost {
    static func of(_ address: String?) -> String? {
        guard let address, let host = URL(string: address)?.host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

// MARK: - Motion

enum LibraryMotion {
    static func spring(_ reduced: Bool) -> Animation? { reduced ? nil : .spring(response: 0.34, dampingFraction: 0.86) }
    static func fade(_ reduced: Bool) -> Animation? { reduced ? nil : .easeInOut(duration: 0.18) }
    static func hover(_ reduced: Bool) -> Animation? { reduced ? nil : .easeOut(duration: 0.12) }
}

// MARK: - Controls

/// The pages' search field: a rounded well with a magnifier and a clear button.
struct LibrarySearchField: View {
    let placeholder: String
    @Binding var text: String
    var width: CGFloat? = 240

    /// The one placeholder every Library page and standalone window uses: "Search downloads", no ellipsis.
    static func placeholder(for title: String) -> String { "Search \(title.lowercased())" }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.primary.opacity(0.55))
                .accessibilityHidden(true)
            TextField(placeholder, text: $text).textFieldStyle(.plain).font(.system(size: 12.5)).accessibilityLabel(placeholder)
            if !text.isEmpty {
                Button { text = "" } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 11)).foregroundStyle(Color.primary.opacity(0.5))
                        .frame(width: PanelKitMetric.control - 4, height: PanelKitMetric.control - 4).contentShape(Rectangle())
                }
                .buttonStyle(.plain).modifier(PanelFocusRing(radius: 6)).help("Clear search").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(width: width, height: 30)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.09)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    }
}

/// Pressed feedback for the Library's capsule and round buttons: a dim wash over their own shape (the kit's pressed value).
struct LibraryPressStyle<S: Shape>: ButtonStyle {
    let shape: S
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.overlay(shape.fill(Color.black.opacity(configuration.isPressed ? 0.12 : 0)).allowsHitTesting(false))
    }
}

/// A capsule text button for page-level actions (Manage Site Styles, Clear finished). `prominent` fills it with the text colour.
struct LibraryPillButton: View {
    let title: String
    var symbol: String? = nil
    var prominent = false
    var destructive = false
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) { label }
            .buttonStyle(LibraryPressStyle(shape: Capsule()))
            .modifier(PanelFocusRing(radius: PanelKitMetric.control / 2))
            .onHover { hover.on = $0 }
            .animation(LibraryMotion.hover(reduced), value: hover.on)
            .opacity(enabled ? 1 : 0.45)
            .accessibilityLabel(title)
    }

    private var label: some View {
        HStack(spacing: 5) {
            if let symbol { Image(systemName: symbol).font(.system(size: 11, weight: .semibold)).accessibilityHidden(true) }
            Text(title).font(.system(size: 12, weight: .semibold)).lineLimit(1)
        }
        .foregroundStyle(foreground)
        .padding(.horizontal, 11).frame(height: 28)
        .background(Capsule().fill(fill))
        .contentShape(Capsule())
    }

    private var foreground: Color {
        if destructive { return PanelInk.danger }
        return prominent ? (scheme == .dark ? .black : .white) : Color.primary.opacity(0.85)
    }

    private var fill: Color {
        if destructive { return PanelInk.danger.opacity(hover.on ? 0.2 : 0.12) }
        if prominent { return Color.primary.opacity(hover.on ? 0.78 : 0.9) }
        return Color.primary.opacity(hover.on ? 0.16 : 0.1)
    }
}

/// A round icon button for a row's or card's hover actions. It always carries its spoken label and a tooltip.
struct LibraryRoundButton: View {
    let symbol: String
    let label: String
    var destructive = false
    var size: CGFloat = PanelKitMetric.control
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    /// Never below 24 pt, whatever a caller asks for.
    private var side: CGFloat { max(size, 24) }

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: side * 0.44, weight: .semibold))
                // A destructive action is red at rest too, so it never looks like a harmless one.
                .foregroundStyle(destructive ? PanelInk.danger : Color.primary.opacity(0.8))
                .frame(width: side, height: side)
                .background(Circle().fill(destructive ? PanelInk.danger.opacity(hover.on ? 0.2 : 0.1) : Color.primary.opacity(hover.on ? 0.16 : 0.08)))
                .contentShape(Circle())
        }
        .buttonStyle(LibraryPressStyle(shape: Circle()))
        .modifier(PanelFocusRing(radius: side / 2))
        .onHover { hover.on = $0 }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .help(label).accessibilityLabel(label)
    }
}

/// An inline two-step confirmation in place of a modal alert: the question and two capsule buttons.
struct LibraryInlineConfirm: View {
    let question: String
    let confirm: String
    let perform: () -> Void
    let cancel: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            Text(question).font(.system(size: 12, weight: .medium)).lineLimit(2)
            Spacer(minLength: 4)
            LibraryPillButton(title: "Keep", action: cancel).keyboardShortcut(.cancelAction)
            LibraryPillButton(title: confirm, destructive: true, action: perform).keyboardShortcut(.defaultAction)
        }
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Headers

/// A page title with an optional count, and the page's own actions on the right.
struct LibraryPageHeader<Trailing: View>: View {
    let title: String
    var detail: String? = nil
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 10) {
            Text(title).font(PanelKitType.title).accessibilityAddTraits(.isHeader)
            if let detail { Text(detail).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.55)) }
            Spacer(minLength: 8)
            trailing()
        }
        .frame(minHeight: 32)
    }
}

/// The small caption above a day band or a group.
struct LibraryBandHeader: View {
    let title: String
    var count: Int? = nil
    var body: some View {
        HStack(spacing: 6) {
            Text(title).font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.62))
            if let count { Text("\(count)").font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(Color.primary.opacity(0.42)) }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6).padding(.top, 14).padding(.bottom, 4)
        .accessibilityElement(children: .combine).accessibilityAddTraits(.isHeader)
    }
}

// MARK: - Surfaces

/// The card and row surface: a translucent wash of the text colour, raised a little on hover or while selected.
struct LibrarySurface: ViewModifier {
    var radius: CGFloat = 12
    var hovered = false
    var selected = false
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Color.primary.opacity(selected ? 0.15 : hovered ? 0.1 : 0.055)))
            .overlay(shape.strokeBorder(Color.primary.opacity(selected ? 0.28 : hovered ? 0.12 : 0.06), lineWidth: selected ? 1.5 : 1))
    }
}

extension View {
    /// A tooltip only when there is text for it (an empty `.help` still installs a tooltip area).
    @ViewBuilder func libraryHelp(_ text: String?) -> some View {
        if let text, !text.isEmpty { help(text) } else { self }
    }

    func librarySurface(radius: CGFloat = 12, hovered: Bool = false, selected: Bool = false) -> some View {
        modifier(LibrarySurface(radius: radius, hovered: hovered, selected: selected))
    }
}

/// A site icon for an address (Archived Tabs, Site Styles): the cached favicon, else a globe. Redraws as icons finish loading.
/// It reads the ordinary profile's favicon store on purpose: its surfaces (archive, Site Style cards) list data the
/// layout owner keeps for Spaces, which a private window does not have, so a private window never reaches them.
struct LibrarySiteIcon: View {
    let address: String?
    var size: CGFloat = 18
    @ObservedObject private var ticker = LibraryFaviconTicker.shared

    var body: some View {
        Group {
            if let image = ChromiumFavicons.shared.image(for: address, isPrivate: false) {
                Image(nsImage: image).resizable().interpolation(.high).scaledToFit()
            } else {
                Image(systemName: "globe").font(.system(size: size * 0.7)).foregroundStyle(Color.primary.opacity(0.55))
            }
        }
        .frame(width: size, height: size).id(ticker.tick).accessibilityHidden(true)
    }
}

// MARK: - Notices

/// An inline banner for a failure, a warning or a note on a Library page: a severity glyph in the kit's theme-aware tint,
/// the text, and an optional dismiss button. VoiceOver hears the severity before the text.
struct LibraryNotice: View {
    let kind: PanelNoticeKind
    let text: String
    var dismiss: (() -> Void)? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: Self.symbol(kind)).font(.system(size: 12, weight: .semibold)).foregroundStyle(Self.tint(kind))
                .frame(height: 16).accessibilityHidden(true)
            Text(text).font(PanelKitType.rowDetail).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Spacer(minLength: 0)
            if let dismiss { LibraryRoundButton(symbol: "xmark", label: "Dismiss", size: 24, action: dismiss) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6).frame(minHeight: PanelKitMetric.control + 8)
        .librarySurface(radius: 10)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(Self.spoken(kind)): \(text)")
    }

    static func symbol(_ kind: PanelNoticeKind) -> String {
        switch kind {
        case .error: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    static func tint(_ kind: PanelNoticeKind) -> Color {
        switch kind {
        case .error: return PanelColor.danger
        case .warning: return PanelColor.warning
        case .success: return PanelColor.success
        case .info: return Color.primary.opacity(0.6)
        }
    }

    static func spoken(_ kind: PanelNoticeKind) -> String {
        switch kind {
        case .error: return "Error"
        case .warning: return "Warning"
        case .success: return "Done"
        case .info: return "Note"
        }
    }
}

// MARK: - Empty states

/// Flare's own drawn art for an empty page, built from shapes so it follows the theme's text colour.
enum LibraryArt { case downloads, boosts, archive, search }

struct LibraryArtwork: View {
    let art: LibraryArt
    @StateObject private var appeared = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            Circle().fill(Color.primary.opacity(0.06)).frame(width: 132, height: 132)
            drawing
        }
        .frame(width: 150, height: 140)
        .offset(y: appeared.on || reduced ? 0 : 6).opacity(appeared.on || reduced ? 1 : 0)
        .animation(reduced ? nil : .spring(response: 0.5, dampingFraction: 0.8), value: appeared.on)
        .onAppear { appeared.on = true }
        .accessibilityHidden(true)
    }

    @ViewBuilder private var drawing: some View {
        switch art {
        case .downloads: LibraryArtDownloads()
        case .boosts: LibraryArtBoosts()
        case .archive: LibraryArtArchive()
        case .search: LibraryArtSearch()
        }
    }
}

private struct LibraryArtSheet: View {
    var tilt: Double
    var lines = 3
    var body: some View {
        RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.primary.opacity(0.13))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.25), lineWidth: 1.2))
            .overlay(alignment: .topLeading) {
                VStack(alignment: .leading, spacing: 5) {
                    ForEach(0..<lines, id: \.self) { index in
                        Capsule().fill(Color.primary.opacity(0.28)).frame(width: index == lines - 1 ? 14 : 24, height: 3)
                    }
                }.padding(8)
            }
            .frame(width: 44, height: 56).rotationEffect(.degrees(tilt))
    }
}

private struct LibraryArtDownloads: View {
    var body: some View {
        ZStack {
            LibraryArtSheet(tilt: -14).offset(x: -22, y: -10)
            LibraryArtSheet(tilt: 10, lines: 2).offset(x: 20, y: -16)
            // A tray with an arrow dropping into it.
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.2)).frame(width: 88, height: 30).offset(y: 34)
            Image(systemName: "arrow.down").font(.system(size: 26, weight: .bold)).foregroundStyle(Color.primary.opacity(0.7)).offset(y: 8)
        }
    }
}

private struct LibraryArtBoosts: View {
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.14)).frame(width: 92, height: 64)
            Capsule().fill(Color.primary.opacity(0.28)).frame(width: 60, height: 6).offset(y: -14)
            Capsule().fill(Color.primary.opacity(0.18)).frame(width: 44, height: 6).offset(x: -8, y: 0)
            Image(systemName: "paintbrush.pointed.fill").font(.system(size: 30)).foregroundStyle(Color.primary.opacity(0.7)).offset(x: 34, y: 22)
            Image(systemName: "sparkle").font(.system(size: 14, weight: .bold)).foregroundStyle(Color.primary.opacity(0.55)).offset(x: -40, y: -34)
        }
    }
}

private struct LibraryArtArchive: View {
    var body: some View {
        ZStack {
            LibraryArtSheet(tilt: -6, lines: 2).offset(x: -10, y: -26)
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.24)).frame(width: 96, height: 20).offset(y: 6)
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.14)).frame(width: 84, height: 42).offset(y: 36)
            Capsule().fill(Color.primary.opacity(0.35)).frame(width: 26, height: 5).offset(y: 30)
        }
    }
}

private struct LibraryArtSearch: View {
    var body: some View {
        ZStack {
            LibraryArtSheet(tilt: 0, lines: 3).offset(x: -10, y: -6)
            Image(systemName: "magnifyingglass").font(.system(size: 38, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.7)).offset(x: 22, y: 20)
        }
    }
}

/// An empty page: the drawing, one line of heading, one of help, and at most one action.
struct LibraryEmptyPage: View {
    let art: LibraryArt
    let title: String
    let message: String
    var button: String? = nil
    var action: () -> Void = {}

    var body: some View {
        VStack(spacing: 10) {
            LibraryArtwork(art: art)
            Text(title).font(.system(size: 16, weight: .semibold)).multilineTextAlignment(.center)
            Text(message).font(.system(size: 12.5)).foregroundStyle(Color.primary.opacity(0.65)).multilineTextAlignment(.center)
                .frame(maxWidth: 340).fixedSize(horizontal: false, vertical: true)
            if let button { LibraryPillButton(title: button, prominent: true, action: action).padding(.top, 6) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(32)
        .accessibilityElement(children: .contain)
    }
}
