import SwiftUI
import AppKit

// Drop targets and motion for dragging pages between Spaces (rules in SpaceDrag.swift). Every drop target here uses
// `dropDestination`: an `onDrop` delegate on (or behind) a drag source stops the drag from starting on macOS.

enum ChromiumSpaceDragMetrics {
    /// The gap a row opens above itself for a page arriving from another Space.
    static let gap: CGFloat = 14
    static func gapMotion(_ reduced: Bool) -> Animation? { reduced ? nil : .spring(response: 0.26, dampingFraction: 0.78) }
    /// Moved rows folding away, and springing back when the drag is cancelled.
    static func collapseMotion(_ reduced: Bool) -> Animation? { reduced ? nil : .spring(response: 0.32, dampingFraction: 0.8) }
    static func dotMotion(_ reduced: Bool) -> Animation? { reduced ? nil : .spring(response: 0.28, dampingFraction: 0.6) }
    /// A page landing in a Library column: a springy settle in, a calmer spring out. With Reduce Motion only the tint fades.
    static let landingScale: CGFloat = 1.02
    static let landingHold: TimeInterval = 0.5
    static func landingIn(_ reduced: Bool) -> Animation { reduced ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.55) }
    static func landingOut(_ reduced: Bool) -> Animation { reduced ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85) }
}

extension ChromiumSidebarModel {
    /// A row's drag item. SwiftUI evaluates it when the drag starts, which also opens this window's drag session.
    func spaceDragToken(_ record: UUID) -> String {
        beginSpaceDrag(record)
        return record.uuidString
    }
    func beginSpaceDrag(_ record: UUID) {
        guard NSEvent.pressedMouseButtons & 1 != 0, !snapshot.isPrivate, let layout = snapshot.workspaceLayout,
              let payload = ChromiumSpaceDragPayload.make(dragged: record, group: dragGroup(for: record), workspace: layout.workspace,
                                                          splitGroups: layout.splitGroups) else { return }
        spaceDrag.begin(payload, shown: { [weak self] in self?.snapshot.workspaceLayout?.workspace.id },
                        select: { [weak self] in self?.send(.selectWorkspace, workspace: $0) })
    }
    /// A drag no row announced (a split pill's chip): read the dragged record from the drag pasteboard while it is over
    /// one of this window's Space targets.
    func adoptDraggedRecord() {
        guard !spaceDrag.state.active, let text = NSPasteboard(name: .drag).string(forType: .string), let id = UUID(uuidString: text) else { return }
        beginSpaceDrag(id)
    }
    /// Whether `id` is the page (or one of the pages) a drag from another Space carries into the Space shown.
    func carriesForeign(_ id: UUID) -> Bool {
        let state = spaceDrag.state
        return state.isForeign(shown: snapshot.workspaceLayout?.workspace.id) && state.payload?.carries(id) == true
    }
    /// Moves the drag that carries `id` into `target` at `placement` (nil: the Space's own rule, kind kept, at the end).
    /// True when the move was sent.
    func dropAcrossSpaces(_ id: UUID, into target: UUID, placement: ChromiumSpacePlacement?) -> Bool {
        guard !snapshot.isPrivate, let layout = snapshot.workspaceLayout else { return false }
        let carried = spaceDrag.state.payload.flatMap { $0.carries(id) ? $0 : nil }
        guard let payload = carried ?? ChromiumSpaceDragPayload.make(dragged: id, group: dragGroup(for: id), workspace: layout.workspace,
                                                                     splitGroups: layout.splitGroups),
              let request = payload.request(to: target, placement: placement) else { return false }
        multi.clear()
        spaceDrag.dropped(landing: payload.ids.first)
        send(request)
        return true
    }
    /// The dragged row's title for its preview.
    func spaceDragTitle(_ record: UUID) -> String {
        if let live = livePage(record)?.title, !live.isEmpty { return live }
        guard let workspace = snapshot.workspaceLayout?.workspace else { return "" }
        if let saved = (workspace.favorites + workspace.pinnedPages).first(where: { $0.id == record }) { return saved.displayTitle }
        return workspace.tabs.first { $0.id == record }?.title ?? ""
    }
}

/// What follows the pointer: the page's icon and title on a small raised card.
struct ChromiumSpaceDragPreview: View {
    let title: String
    let icon: NSImage?
    var body: some View {
        HStack(spacing: 8) {
            if let icon { Image(nsImage: icon).resizable().frame(width: 16, height: 16) }
            else { Image(systemName: "globe").font(.system(size: 12)).frame(width: 16, height: 16) }
            Text(title.isEmpty ? "New Tab" : title).font(.system(size: 12.5)).lineLimit(1)
        }
        .padding(.horizontal, 10).frame(width: 200, height: 30, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(.regularMaterial))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
    }
}

/// A Space dot in the bottom bar as a drop target: it grows and fills while a page is over it, a ring counts down the
/// spring-open delay, and a drop moves the pages there.
/// Reordering Spaces: a Space's mark is dragged along the bottom bar and dropped on another mark to take its place.
enum ChromiumSpaceReorder {
    /// The drag carries this text, so a page drop (a bare page id) and a Space drag are never confused.
    static let prefix = "flare-space:"
    static func payload(_ id: UUID) -> String { prefix + id.uuidString }
    static func space(from text: String) -> UUID? {
        text.hasPrefix(prefix) ? UUID(uuidString: String(text.dropFirst(prefix.count))) : nil
    }
    /// Where `moving` goes when dropped on `target`'s mark: it takes the target's place, landing after it when dragged
    /// rightward and before it when dragged leftward. nil: nothing changes. `.some(nil)`: last.
    static func anchor(moving: UUID, onto target: UUID, order: [UUID]) -> UUID?? {
        guard moving != target, let from = order.firstIndex(of: moving), let to = order.firstIndex(of: target) else { return nil }
        if to < from { return .some(target) }
        return .some(to + 1 < order.count ? order[to + 1] : nil)
    }
}

struct ChromiumSpaceDotDrop: ViewModifier {
    @ObservedObject var model: ChromiumSidebarModel
    @ObservedObject var session: ChromiumSpaceDragSession
    let layout: ChromiumSidebarLayout
    let space: ChromiumSidebarLayout.Space
    @StateObject private var targeted = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content
            .scaleEffect(targeted.on && !reduced ? 1.28 : 1)
            .background(Capsule().fill(model.spaceAccent.opacity(targeted.on ? 0.3 : 0)).allowsHitTesting(false))
            .overlay { if targeted.on && session.spring.hovered == space.id { ChromiumSpaceSpringRing(session: session, reduced: reduced, accent: ChromiumSpaceSpringRing.accent(tint: space.tint)) } }
            .animation(ChromiumSpaceDragMetrics.dotMotion(reduced), value: targeted.on)
            .dropDestination(for: String.self) { items, _ in
                targeted.on = false
                if items.count == 1, let moving = ChromiumSpaceReorder.space(from: items[0]) {
                    guard let anchor = ChromiumSpaceReorder.anchor(moving: moving, onto: space.id, order: layout.spaces.map(\.id)) else { return false }
                    model.send(.moveWorkspace, workspace: moving, anchor: anchor)
                    return true
                }
                guard items.count == 1, let id = UUID(uuidString: items[0]) else { return false }
                return model.dropAcrossSpaces(id, into: space.id, placement: nil)
            } isTargeted: { entered in
                targeted.on = entered
                if entered { model.adoptDraggedRecord() }
                let spring = ChromiumSpaceSpringRule.canSpring(to: space.id, shown: layout.workspace.id, spaceProfile: space.profile,
                                                                windowProfile: layout.windowProfile, carrying: session.state.active)
                session.hover(space.id, entered: entered, canSpring: spring)
            }
    }
}

/// The countdown ring around a hovered dot: full when the Space opens.
struct ChromiumSpaceSpringRing: View {
    @ObservedObject var session: ChromiumSpaceDragSession
    let reduced: Bool
    /// The target Space's accent (the ring is anchored to its dot, not to the Space being shown).
    let accent: Color
    /// The accent of a Space's tint: the panel palette's calm colour for a one-colour theme, the calm blue for a Space with none.
    static func accent(tint: String?) -> Color {
        guard let tint else { return PanelPalette.fallback.color }
        return PanelPalette.accent(for: WorkspaceTheme(primary: tint, secondary: tint, intensity: 0.5, finish: .solid)).color
    }
    var body: some View {
        TimelineView(.periodic(from: .now, by: reduced ? 0.1 : 1.0 / 60)) { _ in
            Circle().trim(from: 0, to: session.spring.progress(at: ProcessInfo.processInfo.systemUptime))
                .stroke(accent, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .padding(2)
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// A moved row folds away while its drag is over another Space and springs back if the drag is cancelled; a row that
/// just arrived pulses once. With Reduce Motion the fold is immediate and the arrival only tints.
struct ChromiumSpaceDragRow: ViewModifier {
    @ObservedObject var session: ChromiumSpaceDragSession
    let id: UUID
    let shown: UUID?
    var folds = true
    @StateObject private var arriving = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        let collapsed = session.state.collapses(id, shown: shown)
        content
            .scaleEffect(arriving.on && !reduced ? 1.035 : 1)
            .background(RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous)
                .fill(PanelPalette.current.color.opacity(arriving.on ? 0.22 : 0)).allowsHitTesting(false))
            .frame(maxHeight: folds && collapsed ? 0 : nil, alignment: .top)
            .opacity(collapsed ? 0 : 1)
            .allowsHitTesting(!collapsed)
            .animation(ChromiumSpaceDragMetrics.collapseMotion(reduced), value: collapsed)
            .onAppear(perform: arrive)
            .onChange(of: session.landed) { _ in arrive() }
    }
    private func arrive() {
        guard session.landed == id, !arriving.on else { return }
        withAnimation(reduced ? .easeOut(duration: 0.15) : .spring(response: 0.3, dampingFraction: 0.55)) { arriving.on = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.55) {
            withAnimation(reduced ? .easeOut(duration: 0.2) : .spring(response: 0.4, dampingFraction: 0.85)) { arriving.on = false }
        }
    }
}

/// An area of the shown Space that takes pages from another Space: the Space's name row (end of the pinned area), the
/// Tidy | Clear divider and the New Tab row (top of today's tabs). Pages of this Space are left to the rows' own drops.
struct ChromiumSpaceAreaDrop: ViewModifier {
    @ObservedObject var model: ChromiumSidebarModel
    let placement: () -> ChromiumSpacePlacement
    @StateObject private var targeted = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content
            .padding(.bottom, targeted.on ? ChromiumSpaceDragMetrics.gap : 0)
            .background(RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous)
                .fill(model.spaceAccent.opacity(targeted.on ? 0.16 : 0)).allowsHitTesting(false))
            .animation(ChromiumSpaceDragMetrics.gapMotion(reduced), value: targeted.on)
            .dropDestination(for: String.self) { items, _ in
                targeted.on = false
                guard items.count == 1, let id = UUID(uuidString: items[0]), model.carriesForeign(id),
                      let shown = model.snapshot.workspaceLayout?.workspace.id else { return false }
                return model.dropAcrossSpaces(id, into: shown, placement: placement())
            } isTargeted: { entered in
                targeted.on = entered && model.spaceDrag.state.isForeign(shown: model.snapshot.workspaceLayout?.workspace.id)
            }
    }
}

extension LibraryBoardActions {
    /// Moves a page into an area of a Space's column (the Library's pinned list or today's list).
    func place(_ id: UUID, in space: UUID, at placement: ChromiumSpacePlacement) {
        perform(ChromiumSpaceMove.libraryData(id, to: space, placement: placement), false)
    }
}

/// A Library column's pinned or today list as a drop target: it opens a gap at its top and takes pages from other
/// columns. A page already in this list is left alone (the column's own drop moves pages between Spaces).
struct LibrarySpaceAreaDrop: ViewModifier {
    let space: UUID
    let holds: Set<UUID>
    let placement: ChromiumSpacePlacement
    let actions: LibraryBoardActions
    @StateObject private var targeted = Flag()
    @StateObject private var landed = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    func body(content: Content) -> some View {
        content
            .padding(.top, targeted.on ? ChromiumSpaceDragMetrics.gap : 0)
            .frame(maxWidth: .infinity, minHeight: 20, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(targeted.on ? 0.08 : 0)).allowsHitTesting(false))
            // The landing: the column list takes a brief accent wash and a small settle, as a row arriving in the sidebar does.
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(PanelPalette.current.color.opacity(landed.on ? 0.22 : 0)).allowsHitTesting(false))
            .scaleEffect(landed.on && !reduced ? ChromiumSpaceDragMetrics.landingScale : 1, anchor: .top)
            .contentShape(Rectangle())
            .animation(ChromiumSpaceDragMetrics.gapMotion(reduced), value: targeted.on)
            .dropDestination(for: String.self) { tokens, _ in
                targeted.on = false
                guard let id = tokens.compactMap(LibraryDrag.page).first, !holds.contains(id) else { return false }
                actions.place(id, in: space, at: placement)
                landed.land(reduced: reduced)
                return true
            } isTargeted: { targeted.on = $0 }
    }
}

extension Flag {
    /// Plays the landing of a dropped page: on with the settle spring, off after `landingHold` with the calmer one.
    func land(reduced: Bool) {
        withAnimation(ChromiumSpaceDragMetrics.landingIn(reduced)) { on = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + ChromiumSpaceDragMetrics.landingHold) { [weak self] in
            withAnimation(ChromiumSpaceDragMetrics.landingOut(reduced)) { self?.on = false }
        }
    }
}

extension ChromiumSidebarModel {
    /// The shown Space's accent for drop highlights (PanelPalette: the theme's first colour that is neither red nor grey,
    /// calmed; calm blue without a theme), instead of the system accent.
    var spaceAccent: Color { PanelPalette.accent(for: chromeTheme).color }
}
