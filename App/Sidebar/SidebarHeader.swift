import AppKit
import SwiftUI

// Sidebar header (Ask-style): a Space switcher control ("[icon] Work ⌄" with Switch, Edit and New Space) and a "Search anything"
// field that filters the sites already in the sidebar (Favorites, pinned pages and folders, today's tabs). New Tab (the row,
// ⌘T) is what opens the command bar. The rules are pure so the layout suite can check them. No @State; macOS 13.

/// Words, counts and enablement for the header controls.
enum ChromiumSidebarHeaderRule {
    /// Every header target is at least this tall and wide (the panel kit's control size).
    static let target: CGFloat = PanelKitMetric.control
    static let searchHeight: CGFloat = 32
    /// The Space name reads at 14 pt beside a 16 pt mark, level with the tab rows.
    static let nameSize: CGFloat = 14
    static let iconSize: CGFloat = 16
    static let searchPlaceholder = "Search anything"
    static let searchHelp = "Filter the tabs, pinned pages and favorites in this sidebar"
    static let noMatches = "No matches"

    /// The Space control's label: the Space's name, with the window's profile when it is not Default.
    static func controlLabel(name: String, profile: String?) -> String {
        let shown = name.isEmpty ? "Space" : name
        return profile.map { "\(shown), profile \($0)" } ?? shown
    }
    /// A switch entry for the Space menu: its title and whether it is the one shown.
    static func switchEntries(_ spaces: [ChromiumSidebarLayout.Space], current: UUID) -> [(id: UUID, title: String, current: Bool)] {
        spaces.map { ($0.id, $0.name.isEmpty ? "Untitled Space" : $0.name, $0.id == current) }
    }
}

/// What the sidebar shows while the search field holds text: only the rows whose title or address match, in display order.
enum ChromiumSidebarFilter {
    struct Plan: Equatable {
        var favorites: [UUID] = []
        /// Pinned rows (folders that match or hold a match, with all of a matching folder's pages), folders always expanded.
        var pinned: [PinRow] = []
        var tabs: [UUID] = []
        /// The page Return selects: first favorite, else first pinned page, else first tab.
        var first: UUID?
        var isEmpty: Bool { favorites.isEmpty && pinned.isEmpty && tabs.isEmpty }
        var count: Int { favorites.count + pinned.count + tabs.count }
    }

    static func isActive(_ filter: String) -> Bool { !SearchText.tokens(filter).isEmpty }

    /// Every word of `filter` is in the title, the host or the address.
    static func matches(_ filter: String, title: String, url: String?) -> Bool {
        let host = url.flatMap { URL(string: $0)?.host } ?? ""
        return SearchText.matches(filter, in: [title, host, url ?? ""])
    }

    /// nil when the filter is blank (the sidebar shows everything). `liveTitle` is an open tab's current title.
    static func plan(workspace: Workspace, filter: String, liveTitle: (UUID) -> String? = { _ in nil }) -> Plan? {
        guard isActive(filter) else { return nil }
        var plan = Plan()
        plan.favorites = workspace.favorites.filter { matches(filter, title: $0.displayTitle, url: $0.url) }.map(\.id)
        plan.pinned = pinned(workspace.pinTree, filter: filter, depth: 0, parentMatches: false)
        plan.tabs = workspace.tabs.filter {
            matches(filter, title: ChromiumTabRename.shownTitle(custom: $0.customTitle, live: liveTitle($0.id), stored: $0.title), url: $0.url)
        }.map(\.id)
        plan.first = plan.favorites.first
            ?? plan.pinned.first(where: { if case .page = $0.node { return true } else { return false } })?.id
            ?? plan.tabs.first
        return plan
    }

    private static func pinned(_ nodes: [PinNode], filter: String, depth: Int, parentMatches: Bool) -> [PinRow] {
        nodes.flatMap { node -> [PinRow] in
            switch node {
            case .page(let page):
                return parentMatches || matches(filter, title: page.displayTitle, url: page.url) ? [PinRow(node: node, depth: depth)] : []
            case .folder(let folder):
                let own = parentMatches || matches(filter, title: folder.name, url: nil)
                let children = pinned(folder.children, filter: filter, depth: depth + 1, parentMatches: own)
                return own || !children.isEmpty ? [PinRow(node: node, depth: depth)] + children : []
            }
        }
    }
}

extension ChromiumSidebarModel {
    var sidebarFilterPlan: ChromiumSidebarFilter.Plan? {
        snapshot.workspaceLayout.flatMap { layout in
            ChromiumSidebarFilter.plan(workspace: layout.workspace, filter: sidebarFilter) { livePage($0)?.title }
        }
    }
    func setSidebarFilter(_ text: String) { if sidebarFilter != text { sidebarFilter = text } }
    /// Escape: clears the filter, showing every row again.
    func clearSidebarFilter() { sidebarFilter = "" }
    /// Return: selects the first match and ends the search. False, changing nothing, with no match.
    @discardableResult
    func submitSidebarFilter() -> Bool {
        guard let first = sidebarFilterPlan?.first else { return false }
        sidebarFilter = ""
        send(.selectPage, record: first)
        return true
    }
}

/// "[Space icon] Name ⌄": opens a menu to switch Space, edit this one or make a new one. Private and blank windows keep it
/// (they have a single Space) with only the entries that apply.
struct ChromiumSpaceHeaderControl: View {
    @ObservedObject var model: ChromiumSidebarModel
    let layout: ChromiumSidebarLayout
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var workspace: Workspace { layout.workspace }
    private var profile: String? { layout.windowProfile.flatMap { id in layout.profiles.first { $0.id == id } }?.name }
    var body: some View {
        let current = layout.spaces.first { $0.id == workspace.id }
        Menu {
            ForEach(ChromiumSidebarHeaderRule.switchEntries(layout.spaces, current: workspace.id), id: \.id) { entry in
                Button { model.send(.selectWorkspace, workspace: entry.id) } label: {
                    if entry.current { Label(entry.title, systemImage: "checkmark") } else { Text(entry.title) }
                }
            }
            Divider()
            Button("Edit Space…") { model.send(.editWorkspaceTheme, workspace: workspace.id) }
            Button("Rename Space…") { model.editName(current) }.disabled(current == nil)
            Button("New Space…") { model.beginNewSpace() }.disabled(!model.canCreateSpace)
        } label: {
            HStack(spacing: 8) {
                WorkspaceMark(workspace: workspace, size: ChromiumSidebarHeaderRule.iconSize).frame(width: ChromiumSidebarHeaderRule.iconSize + 4)
                Text(workspace.name.isEmpty ? "Space" : workspace.name)
                    .font(.system(size: ChromiumSidebarHeaderRule.nameSize, weight: .semibold)).lineLimit(1).truncationMode(.tail)
                if let profile {
                    Text(profile).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 1).background(Capsule().fill(Color.primary.opacity(0.10)))
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(.secondary)
            }
            .padding(.horizontal, 10).frame(maxWidth: .infinity).frame(height: ChromiumSidebarHeaderRule.searchHeight)
            .background(RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .menuStyle(.borderlessButton).menuIndicator(.hidden).frame(maxWidth: .infinity)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .flareFocusRing(radius: SidebarMetrics.rowRadius)
        .help("Switch, edit or create a Space")
        .accessibilityLabel(ChromiumSidebarHeaderRule.controlLabel(name: workspace.name, profile: profile))
        .accessibilityHint("Opens the Space menu")
    }
}

/// "Search anything": a rounded text field that filters the sidebar's rows as you type. Esc clears it, Return selects the
/// first match. It never opens the command bar.
struct ChromiumSidebarSearchField: View {
    @ObservedObject var model: ChromiumSidebarModel
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let palette = SidebarPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
            CommandTextField(text: model.sidebarFilter, focusToken: model.sidebarFilterFocus, placeholder: ChromiumSidebarHeaderRule.searchPlaceholder, fontSize: 13,
                             onChange: { model.setSidebarFilter($0) }, onSubmit: { _ in model.submitSidebarFilter() },
                             onCancel: { model.clearSidebarFilter() })
                .frame(height: 20)
            if !model.sidebarFilter.isEmpty {
                Button { model.clearSidebarFilter() } label: {
                    Image(systemName: "xmark.circle.fill").font(.system(size: 12)).foregroundStyle(.secondary)
                        .frame(width: 20, height: 20).contentShape(Rectangle())
                }.buttonStyle(.plain).help("Clear search (Esc)").accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 10).frame(height: ChromiumSidebarHeaderRule.searchHeight)
        .background(shape.fill(Color.primary.opacity(palette.tile + (hover.on ? palette.tileHover : 0))))
        .overlay(shape.strokeBorder(Color.primary.opacity(FlareChrome.hairline(scheme)), lineWidth: 0.5))
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .help(ChromiumSidebarHeaderRule.searchHelp)
        .accessibilityElement(children: .contain).accessibilityLabel("Search sidebar")
    }
}
