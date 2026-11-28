import AppKit
import SwiftUI

// The sidebar's "+" menu panel (New Space, New Folder | New Site Style | New Split, New Tab) with
// shortcut hints from the snapshot's `shortcutHints`, so remapped keys show correctly. No @State; macOS 13.

/// One entry of the "+" menu. Raw values are the `shortcutHints` keys.
enum ChromiumCreateItem: String, CaseIterable, Identifiable {
    case newSpace, newFolder, newBoost, newSplit, newTab
    var id: String { rawValue }

    var title: String {
        switch self {
        case .newSpace: return "New Space"
        case .newFolder: return "New Folder"
        case .newBoost: return "New Site Style"
        case .newSplit: return "New Split"
        case .newTab: return "New Tab"
        }
    }
    /// SF Symbols available on macOS 13.
    var symbol: String {
        switch self {
        case .newSpace: return "plus.square.on.square"
        case .newFolder: return "folder"
        case .newBoost: return "wand.and.stars"
        case .newSplit: return "rectangle.split.2x1"
        case .newTab: return "plus.square"
        }
    }
    /// The sidebar action an item sends; nil for New Space, which opens the sidebar's own panel.
    var operation: ChromiumSidebarAction.Operation? {
        switch self {
        case .newSpace: return nil
        case .newFolder: return .createFolder
        case .newBoost: return .newBoost
        case .newSplit: return .newSplit
        case .newTab: return .new
        }
    }
}

enum ChromiumCreateMenu {
    /// The menu's groups in display order; a divider separates each group.
    static let groups: [[ChromiumCreateItem]] = [[.newSpace, .newFolder], [.newBoost], [.newSplit, .newTab]]

    /// The hint shown beside an item: the snapshot's display string, or nil when the command has no shortcut.
    static func hint(for item: ChromiumCreateItem, in hints: [String: String]) -> String? {
        guard let raw = hints[item.rawValue] else { return nil }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty || text.count > 16 ? nil : text
    }

    /// A hint drawn with one glyph per key: one glyph per key, separated by thin spaces.
    static func spaced(_ hint: String) -> String { hint.map(String.init).joined(separator: "\u{2009}") }
}

/// The "+" button at the right of the bottom bar and its dark menu panel (`ChromiumAnchoredPanel`, as Page Tools uses).
struct ChromiumCreateButton: View {
    @ObservedObject var model: ChromiumSidebarModel
    let hints: [String: String]
    @StateObject private var panel = ChromiumAnchoredPanel()
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let open = panel.isOpen
        Button {
            panel.toggle(edge: .bottom, theme: nil, scheme: .dark) { close in
                ChromiumCreatePopover(hints: hints) { item in
                    close()
                    model.create(item)
                }
            }
        } label: {
            Image(systemName: "plus").font(.system(size: 15, weight: .medium))
                .foregroundStyle(Color.primary.opacity(hover.on || open ? 0.9 : 0.7))
                .rotationEffect(.degrees(open && !reduced ? 45 : 0))
                .frame(width: 30, height: 30)
                .background(Circle().fill(Color.primary.opacity(hover.on || open ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced)).flareFocusRing(radius: 15)
        .background(ChromiumPanelAnchor(panel: panel))
        .onHover { hover.on = $0 }
        .animation(reduced ? nil : .spring(response: 0.3, dampingFraction: 0.75), value: open)
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .help("New Space, Folder, Site Style, Split or Tab")
        .accessibilityLabel("Create").accessibilityHint("Opens a menu of new items")
    }
}

/// The popover's content: grouped rows with a symbol, a title and the shortcut hint. Always dark.
struct ChromiumCreatePopover: View {
    let hints: [String: String]
    let choose: (ChromiumCreateItem) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(ChromiumCreateMenu.groups.enumerated()), id: \.offset) { index, group in
                if index > 0 {
                    Rectangle().fill(Color.white.opacity(0.14)).frame(height: 0.5).padding(.horizontal, 8).padding(.vertical, 4)
                        .accessibilityHidden(true)
                }
                ForEach(group) { item in
                    ChromiumCreateRow(item: item, hint: ChromiumCreateMenu.hint(for: item, in: hints)) { choose(item) }
                }
            }
        }
        .padding(8)
        .frame(width: 244)
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Create")
    }
}

private struct ChromiumCreateRow: View {
    let item: ChromiumCreateItem
    let hint: String?
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: item.symbol).font(.system(size: 15, weight: .regular)).frame(width: 24, height: 24)
                Text(item.title).font(.system(size: 13.5, weight: .medium)).lineLimit(1)
                Spacer(minLength: 8)
                if let hint {
                    Text(ChromiumCreateMenu.spaced(hint)).font(.system(size: 12, weight: .regular, design: .rounded))
                        .foregroundStyle(Color.white.opacity(0.6))
                }
            }
            .foregroundStyle(Color.white.opacity(0.94))
            .padding(.horizontal, 8).frame(height: 36)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(hover.on ? 0.12 : 0)))
            .contentShape(Rectangle())
        }
        // A menu row dims when pressed; it does not shrink.
        .buttonStyle(ChromiumMenuRowStyle()).flareFocusRing(radius: 8)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .accessibilityLabel(hint.map { "\(item.title), \($0)" } ?? item.title)
    }
}

/// Pressed state for a menu row: a stronger wash, no scaling.
struct ChromiumMenuRowStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyleConfiguration) -> some View {
        configuration.label
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(configuration.isPressed ? 0.08 : 0)))
    }
}

// MARK: Space marks in the bottom bar

/// What a Space's mark in the bottom bar shows, and how big its target is.
enum ChromiumSpaceMark {
    /// The mark's hit target: well above the 24 pt minimum.
    static let slot: CGFloat = 30
    /// The Space's emoji for its mark, or nil to show its glyph or letter. A single letter or digit is the letter the neutral
    /// chrome already draws; anything else must pass the store's own one-emoji check.
    static func emoji(_ icon: String?) -> String? {
        guard let icon = icon?.trimmingCharacters(in: .whitespacesAndNewlines), !icon.isEmpty else { return nil }
        if icon.count == 1, let first = icon.first, first.isLetter || first.isNumber { return nil }
        return SessionSanitizer.cleanIcon(icon)
    }
}

/// A Space's mark: its Flare glyph if one is set, else its emoji, else its letter. Decorative; callers label the control.
struct ChromiumSpaceDotMark: View {
    let badge: String
    let glyph: WorkspaceGlyph?
    var emoji: String? = nil
    var body: some View {
        if glyph == nil, let emoji {
            Text(emoji).font(.system(size: 15)).accessibilityHidden(true)
        } else {
            WorkspaceMark(badge: badge, glyph: glyph, size: 15)
        }
    }
}
