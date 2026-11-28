import AppKit
import SwiftUI

// The Library's Spaces board. Pure projection and routing first (tested windowlessly), then the
// views. No @State (use Flag/@StateObject); macOS 13.

// MARK: - Projection

struct LibraryPageRow: Identifiable, Equatable {
    enum Kind: Equatable {
        case page(url: String?, icon: String?)
        case folder(collapsed: Bool)
    }
    var id: UUID
    var title: String
    var kind: Kind
    var depth: Int
}

struct LibraryColumn: Identifiable, Equatable {
    var id: UUID
    var name: String
    var badge: String
    var glyph: WorkspaceGlyph?
    /// The Space's emoji, shown in place of the letter.
    var emoji: String? = nil
    var profileName: String
    var isCurrent: Bool
    var selectedID: UUID?
    var pinned: [LibraryPageRow]
    var today: [LibraryPageRow]
    var hasToday: Bool
    var isEmpty: Bool { pinned.isEmpty && today.isEmpty }
}

enum LibraryProjection {
    static let emptyText = "Nothing here yet. Open this Space and start browsing."

    static func columns(_ data: ChromiumLibraryData, query: String) -> [LibraryColumn] {
        data.spaces.compactMap { column($0, data: data, query: query) }
    }

    static func profileName(of space: UUID, in data: ChromiumLibraryData) -> String {
        guard let id = data.spaceProfiles[space], let profile = data.profiles.first(where: { $0.id == id }) else { return ProfileDocument.defaultName }
        return profile.name
    }

    private static func column(_ space: Workspace, data: ChromiumLibraryData, query: String) -> LibraryColumn? {
        let filtering = !SearchText.tokens(query).isEmpty
        let nameMatches = SearchText.matches(query, in: [space.name])
        var pinned = pinRows(space.pinTree)
        var today = space.tabs.map(row)
        if filtering && !nameMatches {
            pinned = pinned.filter { matches($0, query) }
            today = today.filter { matches($0, query) }
            if pinned.isEmpty && today.isEmpty { return nil }
        }
        return LibraryColumn(id: space.id, name: space.name, badge: space.plainBadge, glyph: space.glyph, emoji: ChromiumSpaceMark.emoji(space.icon),
                             profileName: profileName(of: space.id, in: data), isCurrent: space.id == data.current,
                             selectedID: space.selectedID, pinned: pinned, today: today, hasToday: !space.tabs.isEmpty)
    }

    private static func matches(_ row: LibraryPageRow, _ query: String) -> Bool {
        guard case .page(let url, _) = row.kind else { return false }
        return SearchText.matches(query, in: [row.title, url ?? ""])
    }

    static func pinRows(_ nodes: [PinNode]) -> [LibraryPageRow] {
        nodes.rows().map { entry in
            switch entry.node {
            case .folder(let folder):
                return LibraryPageRow(id: folder.id, title: folder.name, kind: .folder(collapsed: folder.collapsed), depth: entry.depth)
            case .page(let page):
                return LibraryPageRow(id: page.id, title: page.displayTitle,
                                      kind: .page(url: page.url.isEmpty ? nil : page.url, icon: page.customIcon),
                                      depth: entry.depth)
            }
        }
    }

    static func row(_ tab: TabRecord) -> LibraryPageRow {
        var title = tab.title
        if title.isEmpty { title = tab.url.flatMap { URL(string: $0)?.host } ?? "New Tab" }
        return LibraryPageRow(id: tab.id, title: title, kind: .page(url: tab.url, icon: nil), depth: 0)
    }
}

// MARK: - Routing and actions

/// Where a rail entry goes: shown inside the Library, or handed to an existing panel through `act`.
enum LibraryRoute: Equatable {
    case inline
    case action(String)
    case command(String)

    static func of(_ section: LibrarySection) -> LibraryRoute {
        switch section {
        case .media, .spaces: return .inline
        case .downloads: return .action("showDownloads")
        case .boosts: return .action("showBoosts")
        case .archive: return .action("showArchive")
        case .history: return .command("IDC_SHOW_HISTORY")
        }
    }

    /// The rail of Spaces.
    static let rail: [LibrarySection] = [.media, .downloads, .spaces, .boosts, .archive]

    static func railTitle(_ section: LibrarySection) -> String { section == .archive ? "Archived Tabs" : section.title }

    /// A section the rail can show: inline ones draw their own content, the others a hosting page for their panel.
    static func isOnRail(_ section: LibrarySection) -> Bool { rail.contains(section) }

    /// The rail entry `step` places from `section` (arrow keys), stopping at the ends; nil when `section` is not on the rail.
    static func neighbor(of section: LibrarySection, step: Int) -> LibrarySection? {
        guard let index = rail.firstIndex(of: section) else { return nil }
        return rail[min(rail.count - 1, max(0, index + step))]
    }

    /// What a panel-backed section's page says when it has no list of its own to show, and its one action.
    static func hosting(_ section: LibrarySection) -> (message: String, button: String) {
        switch section {
        case .downloads: return ("Everything you save from the web, newest first, ready to open or drag into place.", "Open Downloads")
        case .boosts: return ("Your own styles and tweaks for the sites you visit, applied as you browse.", "Open Site Styles")
        case .archive: return ("Tabs you close, and the ones Flare tidies away, rest here until you bring them back.", "Open Archived Tabs")
        default: return ("", "Open")
        }
    }
}

/// Sidebar action JSON (`ChromiumSidebarAction` keys; UUIDs uppercase). Nil fields are left out.
enum LibraryActions {
    static func data(_ operation: String, record: UUID? = nil, workspace: UUID? = nil, profile: UUID? = nil, name: String? = nil,
                     command: String? = nil, newTab: Bool? = nil, enabled: Bool? = nil, folder: UUID? = nil, anchor: UUID? = nil) -> Data {
        var body: [String: Any] = ["operation": operation]
        if let record { body["record"] = record.uuidString }
        if let workspace { body["workspace"] = workspace.uuidString }
        if let profile { body["profile"] = profile.uuidString }
        if let name { body["name"] = name }
        if let command { body["command"] = command }
        if let newTab { body["newTab"] = newTab }
        if let enabled { body["enabled"] = enabled }
        if let folder { body["folder"] = folder.uuidString }
        if let anchor { body["anchor"] = anchor.uuidString }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    static func route(_ route: LibraryRoute) -> Data? {
        switch route {
        case .inline: return nil
        case .action(let operation): return data(operation)
        case .command(let command): return data("command", command: command)
        }
    }
}

/// A page row dragged between Space columns. The prefix keeps foreign strings from being read as a page.
enum LibraryDrag {
    static let prefix = "flare.library.page:"
    static func token(_ id: UUID) -> String { prefix + id.uuidString }
    static func page(_ token: String) -> UUID? { token.hasPrefix(prefix) ? UUID(uuidString: String(token.dropFirst(prefix.count))) : nil }
    /// A whole Space column, dragged by its header to reorder the Spaces.
    static let spacePrefix = "flare.library.space:"
    static func spaceToken(_ id: UUID) -> String { spacePrefix + id.uuidString }
    static func space(_ token: String) -> UUID? { token.hasPrefix(spacePrefix) ? UUID(uuidString: String(token.dropFirst(spacePrefix.count))) : nil }
    /// Where `moving` goes when dropped on `target`'s column: it takes that column's place, so dragging right lands after
    /// it and dragging left lands before it. Returns the Space to go before (nil for last), or nil for no move.
    static func reorder(_ moving: UUID, onto target: UUID, order: [UUID]) -> (before: UUID?, valid: Bool) {
        guard moving != target, let from = order.firstIndex(of: moving), let to = order.firstIndex(of: target) else { return (nil, false) }
        if from > to { return (target, true) }
        return (to + 1 < order.count ? order[to + 1] : nil, true)
    }
}

/// A column's tint: the Space theme's colour points as a gradient over an opaque ground (neutral grey wash for a plain Space).
enum LibraryTint {
    static let neutral = "#8A8A8E"

    /// The theme's colour points for the column gradient; one point is repeated so a gradient still has two ends.
    static func stops(_ theme: WorkspaceTheme?) -> [String] {
        guard let theme else { return [neutral, neutral] }
        let hexes = theme.points.compactMap { WorkspaceTheme.rgb($0.hex) == nil ? nil : $0.hex }
        return hexes.count >= 2 ? hexes : [hexes.first ?? neutral, hexes.first ?? neutral]
    }

    /// Opacity of the theme wash over the column's ground: follows the theme's intensity, kept visible and short of opaque.
    static func strength(_ theme: WorkspaceTheme?, current: Bool) -> Double {
        guard let theme else { return 0.18 }
        return min(0.7, max(0.34, 0.3 + theme.intensity * 0.55)) + (current ? 0.05 : 0)
    }

    /// The column's opaque ground under its wash: light or dark by the theme's appearance, else by the window's.
    static func ground(_ theme: WorkspaceTheme?, windowDark: Bool) -> Double {
        switch theme?.appearance ?? .system {
        case .light: return 0.965
        case .dark: return 0.115
        case .system: return windowDark ? 0.15 : 0.93
        }
    }

    /// Text and icon scheme that reads on the blended column (ground plus wash), from its luminance, not the system scheme.
    static func columnScheme(_ theme: WorkspaceTheme?, windowDark: Bool, current: Bool = false) -> ColorScheme {
        let base = ground(theme, windowDark: windowDark)
        let channels = stops(theme).compactMap(WorkspaceTheme.rgb)
        let n = Double(channels.count)
        let mean = (channels.reduce(0) { $0 + $1.r } / n, channels.reduce(0) { $0 + $1.g } / n, channels.reduce(0) { $0 + $1.b } / n)
        let a = strength(theme, current: current)
        let blend = (base + (mean.0 - base) * a, base + (mean.1 - base) * a, base + (mean.2 - base) * a)
        return ChromiumThemeContrast.luminance(blend) < ChromiumThemeContrast.crossover ? .dark : .light
    }
}

// MARK: - Board

/// What the board does for a user's choice; the panel supplies it. `dismiss` is true when the choice leaves the Library.
struct LibraryBoardActions {
    var perform: (_ data: Data, _ dismiss: Bool) -> Void
    func open(_ space: UUID) { perform(LibraryActions.data("selectWorkspace", workspace: space), true) }
    func openPage(_ id: UUID) { perform(LibraryActions.data("openPage", record: id), true) }
    func move(_ id: UUID, to space: UUID) { perform(LibraryActions.data("movePage", record: id, workspace: space), false) }
    func close(_ id: UUID) { perform(LibraryActions.data("closePage", record: id), false) }
    func theme(_ space: UUID) { perform(LibraryActions.data("editWorkspaceTheme", workspace: space), false) }
    func tidy(_ space: UUID) { perform(LibraryActions.data("tidyTabs", workspace: space), false) }
    func clear(_ space: UUID) { perform(LibraryActions.data("clearToday", workspace: space), false) }
    func assign(_ space: UUID, profile: UUID?) { perform(LibraryActions.data("assignProfile", workspace: space, profile: profile), false) }
    func newSpace() { perform(LibraryActions.data("beginNewSpace"), true) }
    /// Expands or collapses a pinned folder, as the sidebar does; the Library stays open and redraws from the new tree.
    func toggleFolder(_ id: UUID) { perform(LibraryActions.data("toggleFolder", folder: id), false) }
    /// Moves a Space before `before` (last when nil); every window and the board show the new order.
    func reorder(_ space: UUID, before: UUID?) { perform(LibraryActions.data("moveWorkspace", workspace: space, anchor: before), false) }
}

private enum LibraryMetrics {
    static let columnWidth: CGFloat = 300
    static let radius: CGFloat = 16
    static let rowHeight: CGFloat = 34
}

struct LibrarySpacesBoard: View {
    let columns: [LibraryColumn]
    let themes: [UUID: WorkspaceTheme]
    let spaces: [(id: UUID, name: String)]
    let profiles: [ChromiumProfiles.Profile]
    let filter: String
    let clearFilter: () -> Void
    let actions: LibraryBoardActions
    var tidyEnabled = true

    var body: some View {
        if columns.isEmpty && !SearchText.tokens(filter).isEmpty {
            LibraryEmptyState(symbol: "magnifyingglass", title: "No Spaces or pages match",
                              message: "Nothing matches “\(filter.trimmingCharacters(in: .whitespacesAndNewlines))”.", button: "Clear Filter", action: clearFilter)
        } else if columns.isEmpty {
            LibraryEmptyState(symbol: "square.grid.2x2", title: "No Spaces yet",
                              message: "A Space keeps its own tabs, pins and theme. Make one to start sorting your browsing.", button: "New Space", action: actions.newSpace)
        } else {
            // The board is centred when it fits and scrolls sideways, with soft edges, when it does not.
            GeometryReader { proxy in
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(Array(columns.enumerated()), id: \.element.id) { index, column in
                            LibrarySpaceColumn(column: column, theme: themes[column.id], index: index,
                                               spaces: spaces, profiles: profiles, actions: actions)
                                .frame(width: LibraryMetrics.columnWidth)
                                .environment(\.libraryTidyEnabled, tidyEnabled)
                        }
                        LibraryAddSpaceButton(action: actions.newSpace)
                    }
                    .padding(.horizontal, PanelKitMetric.gutter).padding(.vertical, 6)
                    .frame(minWidth: proxy.size.width, maxHeight: .infinity, alignment: .top)
                }
                .scrollIndicators(.hidden)
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.015),
                                             .init(color: .black, location: 0.985), .init(color: .clear, location: 1)],
                                     startPoint: .leading, endPoint: .trailing))
            }
        }
    }
}

/// A calm empty page: a symbol, one line of help and at most one clear action.
struct LibraryEmptyState: View {
    let symbol: String
    let title: String
    let message: String
    var button: String?
    var action: () -> Void = {}
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(Color.primary.opacity(0.5))
            Text(title).font(.system(size: 16, weight: .semibold))
            Text(message).font(.system(size: 12.5)).foregroundStyle(Color.primary.opacity(0.65)).multilineTextAlignment(.center).frame(maxWidth: 360)
            if let button { LibraryPillButton(title: button, prominent: true, action: action).padding(.top, 4) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(40)
        .accessibilityElement(children: .combine)
    }
}

private struct LibraryAddSpaceButton: View {
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button(action: action) {
            Image(systemName: "plus").font(.system(size: 15, weight: .medium)).foregroundStyle(Color.primary.opacity(0.85))
                .frame(width: 38, height: 38)
                .background(Circle().fill(Color.primary.opacity(hover.on ? 0.22 : 0.12)))
                .scaleEffect(hover.on && !reduced ? 1.08 : 1)
        }
        .buttonStyle(.plain).onHover { hover.on = $0 }
        .animation(reduced ? nil : .spring(response: 0.28, dampingFraction: 0.7), value: hover.on)
        .padding(.top, 40).help("New Space").accessibilityLabel("New Space")
    }
}

private struct LibrarySpaceColumn: View {
    let column: LibraryColumn
    let theme: WorkspaceTheme?
    let index: Int
    let spaces: [(id: UUID, name: String)]
    let profiles: [ChromiumProfiles.Profile]
    let actions: LibraryBoardActions
    @StateObject private var appeared = Flag()
    @StateObject private var targeted = Flag()
    @StateObject private var landed = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 8) {
            LibrarySpaceHeader(column: column, actions: actions)
            LibrarySpaceRows(column: column, spaces: spaces, actions: actions)
            LibrarySpaceFooter(column: column, spaces: spaces, profiles: profiles, actions: actions)
        }
        // Text and icons follow the blended column's luminance, so pastel, saturated, light and dark themes all read.
        .environment(\.colorScheme, LibraryTint.columnScheme(theme, windowDark: scheme == .dark, current: column.isCurrent))
        .padding(14).frame(maxHeight: .infinity)
        .background(fill)
        .overlay(RoundedRectangle(cornerRadius: LibraryMetrics.radius, style: .continuous)
            .strokeBorder(Color.primary.opacity(targeted.on ? 0.55 : (column.isCurrent ? 0.28 : 0)), lineWidth: targeted.on ? 2 : 1.5))
        // The landing of a page dropped on the column itself: a brief wash and a small settle (the lists play their own).
        .overlay(RoundedRectangle(cornerRadius: LibraryMetrics.radius, style: .continuous)
            .fill(PanelPalette.current.color.opacity(landed.on ? 0.16 : 0)).allowsHitTesting(false))
        .scaleEffect(landed.on && !reduced ? ChromiumSpaceDragMetrics.landingScale : 1)
        .opacity(appeared.on || reduced ? 1 : 0).offset(y: appeared.on || reduced ? 0 : 16)
        .animation(reduced ? nil : .spring(response: 0.42, dampingFraction: 0.86).delay(Double(min(index, 6)) * 0.045), value: appeared.on)
        .animation(LibraryMotion.hover(reduced), value: targeted.on)
        .onAppear { appeared.on = true }
        // Drag a column (anywhere but its rows) onto another to reorder the Spaces.
        .draggable(LibraryDrag.spaceToken(column.id)) {
            HStack(spacing: 8) {
                LibrarySpaceMark(column: column)
                Text(column.name).font(.system(size: 13, weight: .semibold)).lineLimit(1)
            }.padding(.horizontal, 12).frame(height: 32).background(Capsule().fill(.regularMaterial))
        }
        .dropDestination(for: String.self) { tokens, _ in
            if let space = tokens.compactMap(LibraryDrag.space).first {
                let move = LibraryDrag.reorder(space, onto: column.id, order: spaces.map(\.id))
                guard move.valid else { return false }
                actions.reorder(space, before: move.before)
                return true
            }
            guard let id = tokens.compactMap(LibraryDrag.page).first else { return false }
            // A page already in this column does not move, so it does not land.
            let moved = !(column.pinned + column.today).contains { $0.id == id }
            actions.move(id, to: column.id)
            if moved { landed.land(reduced: reduced) }
            return true
        } isTargeted: { targeted.on = $0 }
        .accessibilityElement(children: .contain).accessibilityLabel(column.name)
        .accessibilityAddTraits(column.isCurrent ? .isSelected : [])
    }

    private var fill: some View {
        let shape = RoundedRectangle(cornerRadius: LibraryMetrics.radius, style: .continuous)
        let stops = LibraryTint.stops(theme).map { WorkspaceTheme.color($0) }
        let level = LibraryTint.strength(theme, current: column.isCurrent)
        let ground = LibraryTint.ground(theme, windowDark: scheme == .dark)
        let angle = theme?.angle ?? WorkspaceTheme.defaultAngle
        let radians = angle * .pi / 180
        let from = UnitPoint(x: 0.5 - 0.5 * cos(radians), y: 0.5 - 0.5 * sin(radians))
        let to = UnitPoint(x: 0.5 + 0.5 * cos(radians), y: 0.5 + 0.5 * sin(radians))
        return ZStack {
            shape.fill(Color(white: ground))
            shape.fill(LinearGradient(colors: stops, startPoint: from, endPoint: to).opacity(level))
        }
    }
}

/// The column's emoji, glyph or letter.
private struct LibrarySpaceMark: View {
    let column: LibraryColumn
    var body: some View {
        ChromiumSpaceDotMark(badge: column.badge, glyph: column.glyph, emoji: column.emoji).frame(width: 20)
    }
}

private struct LibrarySpaceHeader: View {
    let column: LibraryColumn
    let actions: LibraryBoardActions
    var body: some View {
        HStack(spacing: 8) {
            Button { actions.open(column.id) } label: {
                HStack(spacing: 8) {
                    LibrarySpaceMark(column: column)
                    Text(column.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).modifier(PanelFocusRing(radius: 8)).accessibilityLabel("Open \(column.name)")
            Spacer(minLength: 0)
            profileChip
            IconButton(symbol: "paintbrush.pointed", help: "Edit Space Theme") { actions.theme(column.id) }
                .flareFocusRing(radius: FlareChrome.Radius.control)
        }.frame(height: 34)
    }
    private var profileChip: some View {
        HStack(spacing: 4) {
            Image(systemName: "person.crop.circle").font(.system(size: 10.5))
            Text(column.profileName).font(.system(size: 11.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(Color.primary.opacity(0.7)).padding(.horizontal, 8).frame(height: 22)
        .background(Capsule().fill(Color.primary.opacity(0.10)))
        .frame(maxWidth: 120).help("Profile: \(column.profileName)").accessibilityLabel("Profile \(column.profileName)")
    }
}

private struct LibrarySpaceRows: View {
    let column: LibraryColumn
    let spaces: [(id: UUID, name: String)]
    let actions: LibraryBoardActions
    @Environment(\.libraryTidyEnabled) private var tidyEnabled
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                // Each list takes pages dragged from another column: the pinned list at its end, today's at its top.
                VStack(alignment: .leading, spacing: 2) { ForEach(column.pinned) { row in rowView(row, pinned: true) } }
                    .modifier(LibrarySpaceAreaDrop(space: column.id, holds: Set(column.pinned.map(\.id)), placement: .pinnedEnd, actions: actions))
                LibraryTidyDivider(canClear: column.hasToday, tidy: { actions.tidy(column.id) }, clear: { actions.clear(column.id) })
                VStack(alignment: .leading, spacing: 2) { ForEach(column.today) { row in rowView(row, pinned: false) } }
                    .modifier(LibrarySpaceAreaDrop(space: column.id, holds: Set(column.today.map(\.id)),
                                                   placement: ChromiumSpacePlacement(area: .regular, before: column.today.first?.id), actions: actions))
                if column.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(LibraryProjection.emptyText).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.65))
                        Button("Open \(column.name)") { actions.open(column.id) }.buttonStyle(PanelButtonStyle(compact: true))
                    }.padding(.vertical, 12).padding(.horizontal, 8)
                }
            }
        }.scrollIndicators(.hidden)
    }

    @ViewBuilder private func rowView(_ row: LibraryPageRow, pinned: Bool) -> some View {
        switch row.kind {
        case .folder(let collapsed):
            LibraryFolderRow(title: row.title, collapsed: collapsed) { actions.toggleFolder(row.id) }.padding(.leading, CGFloat(row.depth) * 12)
        case .page(let url, let icon):
            LibraryPageRowView(row: row, url: url, icon: icon, selected: column.selectedID == row.id, pinned: pinned,
                               otherSpaces: spaces.filter { $0.id != column.id }, actions: actions)
                .padding(.leading, CGFloat(row.depth) * 12)
        }
    }
}

/// A pinned folder: a button that expands or collapses it (the chevron and folder glyph show which), like the sidebar's.
private struct LibraryFolderRow: View {
    let title: String
    let collapsed: Bool
    let toggle: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 6) {
                Image(systemName: collapsed ? "chevron.right" : "chevron.down").font(.system(size: 9.5, weight: .bold)).frame(width: 12)
                    .foregroundStyle(Color.primary.opacity(0.6)).accessibilityHidden(true)
                Image(systemName: collapsed ? "folder" : "folder.fill").font(.system(size: 12.5)).accessibilityHidden(true)
                Text(title).font(.system(size: 12.5, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, minHeight: LibraryMetrics.rowHeight, alignment: .leading).padding(.horizontal, 8)
            .foregroundStyle(Color.primary.opacity(0.8))
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.09 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(LibraryPressStyle(shape: RoundedRectangle(cornerRadius: 9, style: .continuous)))
        .modifier(PanelFocusRing(radius: 9))
        .onHover { hover.on = $0 }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .help(collapsed ? "Expand folder" : "Collapse folder")
        .accessibilityLabel(title).accessibilityValue(collapsed ? "Collapsed" : "Expanded")
        .accessibilityHint(collapsed ? "Expands the folder" : "Collapses the folder")
    }
}

private struct LibraryTidyDivider: View {
    let canClear: Bool
    let tidy: () -> Void
    let clear: () -> Void
    var showsTidy = true
    var body: some View {
        HStack(spacing: 8) {
            Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 1)
            if showsTidy {
            Button(action: tidy) { Label("Tidy", systemImage: "sparkles").labelStyle(.titleAndIcon).frame(minHeight: PanelKitMetric.control).contentShape(Rectangle()) }
                .modifier(PanelFocusRing(radius: 6)).help("Group this Space's tabs")
            Rectangle().fill(Color.primary.opacity(0.18)).frame(width: 1, height: 11)
            }
            Button(action: clear) { Label("Clear", systemImage: "archivebox").labelStyle(.titleAndIcon).frame(minHeight: PanelKitMetric.control).contentShape(Rectangle()) }
                .modifier(PanelFocusRing(radius: 6)).disabled(!canClear).help("Archive ordinary tabs; keep pins and Favorites")
        }
        .buttonStyle(.plain).font(.system(size: 11.5, weight: .medium)).foregroundStyle(Color.primary.opacity(0.55)).padding(.vertical, 4)
    }
}

private struct LibraryPageRowView: View {
    let row: LibraryPageRow
    let url: String?
    let icon: String?
    let selected: Bool
    let pinned: Bool
    let otherSpaces: [(id: UUID, name: String)]
    let actions: LibraryBoardActions
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button { actions.openPage(row.id) } label: {
            HStack(spacing: 10) {
                LibraryPageIcon(url: url, emoji: icon)
                Text(row.title).font(.system(size: 13)).lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8).frame(height: LibraryMetrics.rowHeight)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(selected ? 0.16 : (hover.on ? 0.09 : 0))))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).modifier(PanelFocusRing(radius: 9)).onHover { hover.on = $0 }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .draggable(LibraryDrag.token(row.id))
        .contextMenu {
            Button("Open") { actions.openPage(row.id) }
            if !otherSpaces.isEmpty { moveMenu }
            Button(pinned ? "Unload Pinned Page" : "Close Tab") { actions.close(row.id) }
        }
        .accessibilityLabel(row.title)
    }

    private var moveMenu: some View {
        Menu("Move to Space") { ForEach(otherSpaces, id: \.id) { target in Button(target.name) { actions.move(row.id, to: target.id) } } }
    }
}

/// A site's icon when one is known, else an emoji the user chose, else a symbol. Redraws as icons finish loading.
private struct LibraryPageIcon: View {
    let url: String?
    let emoji: String?
    @ObservedObject private var ticker = LibraryFaviconTicker.shared

    var body: some View {
        Group {
            if let emoji { Text(emoji).font(.system(size: 13)) }
            else if let image = ChromiumFavicons.shared.image(for: url, isPrivate: false) { Image(nsImage: image).resizable().interpolation(.high).scaledToFit() }
            else { Image(systemName: "globe").font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.55)) }
        }.frame(width: 18, height: 18).id(ticker.tick)
    }
}

@MainActor
final class LibraryFaviconTicker: ObservableObject {
    static let shared = LibraryFaviconTicker()
    @Published private(set) var tick = 0
    private var token: NSObjectProtocol?
    private init() {
        token = NotificationCenter.default.addObserver(forName: ChromiumFavicons.didChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick += 1 }
        }
    }
}

private struct LibrarySpaceFooter: View {
    let column: LibraryColumn
    let spaces: [(id: UUID, name: String)]
    let profiles: [ChromiumProfiles.Profile]
    let actions: LibraryBoardActions
    @Environment(\.libraryTidyEnabled) private var tidyEnabled
    var body: some View {
        HStack {
            IconButton(symbol: "arrow.right.circle", help: "Open Space") { actions.open(column.id) }
                .flareFocusRing(radius: FlareChrome.Radius.control)
            Spacer()
            Menu {
                Button("Open Space") { actions.open(column.id) }
                Button("Edit Theme…") { actions.theme(column.id) }
                Button("Tidy Tabs") { actions.tidy(column.id) }
                Button("Clear Today") { actions.clear(column.id) }.disabled(!column.hasToday)
                profileMenu
            } label: { Image(systemName: "ellipsis").font(.system(size: 13, weight: .semibold)).frame(width: 30, height: 28) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(Color.primary.opacity(0.7))
                .help("More for \(column.name)").accessibilityLabel("More for \(column.name)")
        }
    }
    private var profileMenu: some View {
        Menu("Profile") {
            Button(ProfileDocument.defaultName) { actions.assign(column.id, profile: nil) }
            ForEach(profiles) { profile in Button(profile.name) { actions.assign(column.id, profile: profile.id) } }
        }
    }
}

/// Whether the Tidy Powerup is on, for the Library's Space columns (the sidebar's rule: Tidy shows only then).
private struct LibraryTidyEnabledKey: EnvironmentKey { static let defaultValue = true }
extension EnvironmentValues {
    var libraryTidyEnabled: Bool {
        get { self[LibraryTidyEnabledKey.self] }
        set { self[LibraryTidyEnabledKey.self] = newValue }
    }
}
