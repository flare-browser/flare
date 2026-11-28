import AppKit
import SwiftUI

// A split of today's tabs drawn as one rounded pill with an inner chip per pane, from
// `ChromiumSidebarLayout.splitGroups`. Adapted from the WebKit `SplitRow`. No @State; macOS 13.

/// One entry of today's tab list: a lone tab, or the present members of a split in pane order.
enum ChromiumTabRow: Equatable, Identifiable {
    case tab(UUID)
    case split([UUID])
    var ids: [UUID] {
        switch self {
        case .tab(let id): return [id]
        case .split(let ids): return ids
        }
    }
    /// Unique within one plan: a tab belongs to at most one row.
    var id: UUID { ids[0] }
}

enum ChromiumSplitPlan {
    /// Today's tabs as rows. A split becomes one pill, at the place of its first member in tab order, when at least two of
    /// its members are in `tabs`; members missing from the Space (pinned, closed, or not yet in the snapshot) are left out.
    /// A split with fewer than two present members, a tab listed by a second split, and a split tab without a group stay
    /// lone rows (their row keeps the split chip). Unknown group members never invent rows.
    static func rows(tabs: [UUID], groups: [[UUID]]) -> [ChromiumTabRow] {
        let present = Set(tabs)
        var claimed = Set<UUID>()
        var groupOf: [UUID: Int] = [:]
        var pills: [[UUID]] = []
        for group in groups {
            var members: [UUID] = []
            for id in group where present.contains(id) && !claimed.contains(id) && !members.contains(id) { members.append(id) }
            guard members.count >= 2 else { continue }
            for id in members { claimed.insert(id); groupOf[id] = pills.count }
            pills.append(members)
        }
        var emitted = Set<Int>()
        var seen = Set<UUID>()
        var rows: [ChromiumTabRow] = []
        for id in tabs where seen.insert(id).inserted {
            if let index = groupOf[id] {
                if emitted.insert(index).inserted { rows.append(.split(pills[index])) }
            } else {
                rows.append(.tab(id))
            }
        }
        return rows
    }
}

/// A split of today's tabs: one outer pill holding a chip per pane. A click selects that pane; the menu acts on the split.
struct ChromiumSplitPill: View {
    @ObservedObject var model: ChromiumSidebarModel
    let layout: ChromiumSidebarLayout
    let members: [UUID]
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    private var workspace: Workspace { layout.workspace }
    private var containsSelection: Bool { workspace.selectedID.map(members.contains) ?? false }

    var body: some View {
        let palette = SidebarPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous)
        HStack(spacing: 4) {
            ForEach(members, id: \.self) { record in
                ChromiumSplitChipHalf(model: model, record: record, title: title(record), url: url(record),
                                      selected: workspace.selectedID == record, compact: members.count > 2)
            }
        }
        .padding(4)
        .frame(height: SidebarMetrics.rowHeight)
        .background(shape.fill(Color.primary.opacity(containsSelection ? palette.selected * 0.7 : (hover.on ? palette.hover : palette.tile * 0.6))))
        .overlay(shape.strokeBorder(Color.primary.opacity(containsSelection ? FlareChrome.hairline(scheme) : 0), lineWidth: 0.5))
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .animation(reduced ? nil : ChromiumSidebarMotion.list, value: workspace.selectedID)
        .contextMenu { menu }
        .help(members.map(title).joined(separator: " | "))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Split: \(members.map(title).joined(separator: ", "))")
    }

    private func title(_ record: UUID) -> String {
        let tab = workspace.tabs.first { $0.id == record }
        let text = ChromiumTabRename.shownTitle(custom: tab?.customTitle, live: model.livePage(record)?.title, stored: tab?.title ?? "")
        return text.isEmpty ? "New Tab" : text
    }
    private func url(_ record: UUID) -> String? { model.livePage(record)?.url ?? workspace.tabs.first { $0.id == record }?.url }

    @ViewBuilder private var menu: some View {
        let others = layout.spaces.filter { $0.id != workspace.id }
        let blank = members.contains { id in workspace.tabs.contains { $0.id == id && $0.url == nil } }
        Button("Separate Split (Keep Pages)") { model.send(.separateSplit, record: members[0]) }
        Divider()
        Button("Pin Split") { model.send(.pinPages, records: members) }.disabled(blank)
        Button("Add Split to Favorites") { model.send(.favoritePages, records: members) }.disabled(blank)
        Menu("Move Split to Space") {
            ForEach(others) { space in Button(space.name) { model.send(.movePages, workspace: space.id, records: members) } }
        }.disabled(others.isEmpty)
        Divider()
        Button("Close Split") { model.closeRecords(members) }
    }
}

/// One pane of a split pill: its own rounded chip with the site icon and a truncated title.
private struct ChromiumSplitChipHalf: View {
    @ObservedObject var model: ChromiumSidebarModel
    let record: UUID
    let title: String
    let url: String?
    let selected: Bool
    let compact: Bool
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let live = model.livePage(record)
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius - 4, style: .continuous)
        Button {
            if !model.clickRow(record) { model.send(.selectPage, id: live?.id ?? 0, record: record) }
        } label: {
            HStack(spacing: 7) {
                SidebarPageIcon(host: live?.displayHost ?? url.flatMap { URL(string: $0)?.host }, image: model.favicon(url),
                                isLoading: live?.loading ?? false, size: SidebarMetrics.rowIcon)
                if !compact || selected {
                    Text(title).font(.system(size: 13, weight: selected ? .medium : .regular)).lineLimit(1).truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            // A chip never shrinks below its icon, a compact one keeps the icon centred, and the active chip leads.
            .padding(.horizontal, 8).frame(maxWidth: .infinity, maxHeight: .infinity)
            .frame(minWidth: compact && !selected ? 32 : 56)
            .background(shape.fill(Color.primary.opacity(selected ? (scheme == .dark ? 0.2 : 0.14) : (hover.on ? 0.09 : 0.045))))
            .overlay(shape.strokeBorder(Color.primary.opacity(selected ? 0.18 : 0), lineWidth: 0.5))
            .shadow(color: .black.opacity(selected ? 0.12 : 0), radius: 2, y: 1)
            .contentShape(Rectangle())
        }
        .buttonStyle(SidebarPressStyle(reduced: reduced))
        .flareFocusRing(radius: SidebarMetrics.rowRadius - 4)
        .opacity(live == nil && url != nil ? FlareChrome.unloadedOpacity(scheme) : 1)
        .layoutPriority(selected ? 1 : 0)
        .onHover { hover.on = $0; ($0 ? NSCursor.pointingHand : NSCursor.arrow).set() }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .animation(FlareMotion.selection(reduced), value: selected)
        // The dragged chip shows the page's icon and title (the same card a row's drag shows).
        .draggable(record.uuidString) { ChromiumSpaceDragPreview(title: title, icon: model.favicon(url)) }
        .modifier(ChromiumRowDrop(model: model, record: record, height: SidebarMetrics.rowHeight - 8, accepts: { id in
            model.snapshot.workspaceLayout?.workspace.selectableIDs.contains(id) == true
        }))
        .help(title)
        .accessibilityLabel(title)
        .accessibilityHint("Shows this page of the split. Drag to move it.")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}
