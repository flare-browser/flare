import Foundation
import AppKit
import Combine

// Dragging a tab, pinned page, Favorite, folder or split between Spaces. The
// rules here are pure so the layout suite can check them; the drop targets and animations are in SpaceDragViews.swift.
// Every move ends in one `movePages` sidebar action, which the layout owner applies as one saved change (`moveTabs`).

/// Where in a Space a cross-Space drop puts the pages. Raw values are the `movePages` action's `name`.
enum ChromiumSpaceArea: String, Codable, Equatable { case favorites, pinned, regular }

/// A place in the target Space: the area, the pinned folder (pinned only) and the item the pages go before (end when nil).
struct ChromiumSpacePlacement: Equatable {
    var area: ChromiumSpaceArea
    var folder: UUID? = nil
    var before: UUID? = nil

    /// A drop on the row `target` of the shown Space. The upper edge and centre put the pages before the row, the lower
    /// edge after it, a folder's centre into it. A cross-Space drop never splits: the page has to arrive first.
    static func at(row target: UUID, intent: DropIntent, in workspace: Workspace) -> ChromiumSpacePlacement? {
        if let index = workspace.favorites.firstIndex(where: { $0.id == target }) {
            let ids = workspace.favorites.map(\.id)
            return ChromiumSpacePlacement(area: .favorites, before: intent == .after ? next(after: index, in: ids) : target)
        }
        if let hit = workspace.pinTree.siblings(of: target) {
            if intent == .into, case .folder? = workspace.pinTree.node(target) { return ChromiumSpacePlacement(area: .pinned, folder: target) }
            guard let index = hit.ids.firstIndex(of: target) else { return nil }
            return ChromiumSpacePlacement(area: .pinned, folder: hit.parent, before: intent == .after ? next(after: index, in: hit.ids) : target)
        }
        if let index = workspace.tabs.firstIndex(where: { $0.id == target }) {
            return ChromiumSpacePlacement(area: .regular, before: intent == .after ? next(after: index, in: workspace.tabs.map(\.id)) : target)
        }
        return nil
    }
    /// Where on a row of height `height` a cross-Space drop at `y` lands: a folder's middle third goes into it, otherwise
    /// the upper half is before and the lower half after. `y` is measured below the gap the row opened (`gap` points).
    static func intent(y: Double, height: Double, gap: Double = 0, folder: Bool) -> DropIntent? {
        guard y.isFinite, height.isFinite, gap.isFinite, height > 0, gap >= 0 else { return nil }
        let local = min(max(y - gap, 0), height)
        if folder && local > height / 3 && local < height * 2 / 3 { return .into }
        return local < height / 2 ? .before : .after
    }
    /// The top of today's tabs (the Tidy | Clear divider and the New Tab row): a page dropped there goes first.
    static func todayTop(_ workspace: Workspace) -> ChromiumSpacePlacement {
        ChromiumSpacePlacement(area: .regular, before: workspace.tabs.first?.id)
    }
    /// The end of the pinned area's top level (the Space's name row).
    static let pinnedEnd = ChromiumSpacePlacement(area: .pinned)
    /// The end of the Favorites grid.
    static let favoritesEnd = ChromiumSpacePlacement(area: .favorites)

    private static func next(after index: Int, in ids: [UUID]) -> UUID? { index + 1 < ids.count ? ids[index + 1] : nil }
}

/// What one drag carries out of its Space: the dragged row, or every chosen row when it is one of several, in sidebar
/// order. A pinned folder travels alone with everything in it. Exactly the members of one split move as that split.
struct ChromiumSpaceDragPayload: Equatable {
    static let maxItems = 64
    var ids: [UUID]
    var source: UUID
    var keepsSplit: Bool

    static func make(dragged: UUID, group: [UUID], workspace: Workspace, splitGroups: [[UUID]]) -> ChromiumSpaceDragPayload? {
        let isFolder: Bool
        if case .folder? = workspace.pinTree.node(dragged) { isFolder = true } else { isFolder = false }
        guard isFolder || workspace.selectableIDs.contains(dragged) else { return nil }
        let ids = isFolder || !group.contains(dragged) ? [dragged] : group
        guard !ids.isEmpty, ids.count <= maxItems, Set(ids).count == ids.count,
              ids.allSatisfy({ workspace.selectableIDs.contains($0) || workspace.pinTree.node($0) != nil }) else { return nil }
        let keepsSplit = ids.count > 1 && splitGroups.contains { $0.count == ids.count && Set($0) == Set(ids) }
        return ChromiumSpaceDragPayload(ids: ids, source: workspace.id, keepsSplit: keepsSplit)
    }

    func carries(_ id: UUID) -> Bool { ids.contains(id) }

    /// The sidebar action that moves the payload into `target`, or nil when the drop would change nothing (its own Space
    /// with no place named, which the Space's own rows handle) or is impossible (beside or into one of its own items).
    func request(to target: UUID, placement: ChromiumSpacePlacement?) -> ChromiumSidebarAction? {
        guard target != source else { return nil }
        if let placement {
            if let before = placement.before, carries(before) { return nil }
            if let folder = placement.folder, carries(folder) { return nil }
        }
        return ChromiumSidebarAction(operation: .movePages, workspace: target, name: placement?.area.rawValue, folder: placement?.folder,
                                     anchor: placement?.before, records: ids)
    }
}

/// Hovering a dragged page over another Space's dot opens that Space after `delay` (spring-loaded Spaces). Pure:
/// the view reports entering and leaving, the session's clock asks `due`.
struct ChromiumSpaceSpringRule: Equatable {
    static let delay: TimeInterval = 0.6
    private(set) var hovered: UUID?
    private(set) var since: TimeInterval?
    private(set) var fired = false

    /// Only another Space this window can show: one of the window's profile (a Space of another profile opens in another
    /// window, which would end the drag here). Dropping on any dot still moves the pages.
    static func canSpring(to space: UUID, shown: UUID, spaceProfile: UUID?, windowProfile: UUID?, carrying: Bool) -> Bool {
        carrying && space != shown && spaceProfile == windowProfile
    }
    /// The pointer entered a dot. The same dot again keeps its clock; another one starts over.
    mutating func enter(_ space: UUID, at time: TimeInterval) {
        guard hovered != space else { return }
        hovered = space; since = time; fired = false
    }
    /// The pointer left a dot. Leaving one that is no longer hovered (entered another first) changes nothing.
    mutating func exit(_ space: UUID) {
        guard hovered == space else { return }
        reset()
    }
    mutating func reset() { hovered = nil; since = nil; fired = false }
    /// The Space to open now, once per entry.
    mutating func due(at now: TimeInterval) -> UUID? {
        guard let hovered, let since, !fired, now - since + 1e-6 >= Self.delay else { return nil }
        fired = true
        return hovered
    }
    /// How far the countdown has run, 0 to 1, for the dot's ring.
    func progress(at now: TimeInterval) -> Double {
        guard let since, !fired else { return fired ? 1 : 0 }
        return min(max((now - since) / Self.delay, 0), 1)
    }
}

/// One drag's life: the payload, the Space shown, whether it was spring-switched, and how it ends. Pure.
struct ChromiumSpaceDragState: Equatable {
    /// The mouse must stay up this long before a drag with no drop counts as cancelled: the drop arrives after the
    /// button is released, and a drop must never be mistaken for a cancel.
    static let releaseGrace: TimeInterval = 0.15
    /// How long moved rows stay collapsed after a drop, until the new layout replaces them.
    static let landingHold: TimeInterval = 0.45

    var payload: ChromiumSpaceDragPayload?
    /// The other Space whose dot is under the pointer.
    var overSpace: UUID?
    /// The Space shown before the first spring opened another one.
    var switchedFrom: UUID?
    var dropped = false
    var releasedAt: TimeInterval?

    var active: Bool { payload != nil }

    /// In their own Space the rows being dragged fold away while the drag is over another Space's dot, and stay folded
    /// once dropped; anywhere else they are in place. In the Space they land in they are never folded, so they can arrive.
    func collapses(_ id: UUID, shown: UUID?) -> Bool {
        guard let payload, payload.carries(id), shown == nil || shown == payload.source else { return false }
        return dropped || (overSpace.map { $0 != payload.source } ?? false)
    }
    /// Whether a drop in the shown Space comes from another Space (the rows there open a gap for it).
    func isForeign(shown: UUID?) -> Bool {
        guard let payload, let shown else { return false }
        return payload.source != shown
    }

    mutating func begin(_ next: ChromiumSpaceDragPayload) { self = ChromiumSpaceDragState(payload: next) }
    mutating func springOpened(from shown: UUID) { if switchedFrom == nil { switchedFrom = shown } }
    mutating func markDropped() { dropped = true }

    enum Outcome: Equatable {
        /// Still dragging.
        case none
        /// Dropped: clear after `landingHold`.
        case landed
        /// Cancelled (Escape, or released where nothing took it): the rows spring back, and the Space shown before a
        /// spring-switch comes back.
        case cancelled(restore: UUID?)
    }
    /// One tick of the session's clock: `buttonDown` is the left mouse button, `escape` the Escape key.
    mutating func tick(now: TimeInterval, buttonDown: Bool, escape: Bool, shown: UUID?) -> Outcome {
        guard active else { return .none }
        if dropped { return .landed }
        if escape { return .cancelled(restore: restoreTarget(shown: shown)) }
        if buttonDown { releasedAt = nil; return .none }
        if releasedAt == nil { releasedAt = now }
        guard let releasedAt, now - releasedAt + 1e-6 >= Self.releaseGrace else { return .none }
        return .cancelled(restore: restoreTarget(shown: shown))
    }
    private func restoreTarget(shown: UUID?) -> UUID? {
        guard let switchedFrom, switchedFrom != shown else { return nil }
        return switchedFrom
    }
}

/// The window's drag session: published state for the rows and dots, and a clock that runs only while a drag is active.
@MainActor
final class ChromiumSpaceDragSession: ObservableObject {
    @Published private(set) var state = ChromiumSpaceDragState()
    @Published private(set) var spring = ChromiumSpaceSpringRule()
    /// The page that just landed, for its row's arrival animation.
    @Published private(set) var landed: UUID?
    private var clock: Timer?
    private var shown: () -> UUID? = { nil }
    private var select: (UUID) -> Void = { _ in }

    func begin(_ payload: ChromiumSpaceDragPayload, shown: @escaping () -> UUID?, select: @escaping (UUID) -> Void) {
        self.shown = shown; self.select = select
        state.begin(payload); spring.reset(); landed = nil
        startClock()
    }
    /// A dragged page entered (`space` non-nil) or left the dot of `dot`. `canSpring` comes from `ChromiumSpaceSpringRule`.
    func hover(_ dot: UUID, entered: Bool, canSpring: Bool) {
        guard state.active else { return }
        if entered {
            state.overSpace = dot
            if canSpring { spring.enter(dot, at: Self.now) } else { spring.reset() }
        } else {
            if state.overSpace == dot { state.overSpace = nil }
            spring.exit(dot)
        }
    }
    /// A drop target took the drag; `landing` is the page whose row should play the arrival.
    func dropped(landing: UUID?) {
        guard state.active else { return }
        state.markDropped(); landed = landing; spring.reset()
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    private func startClock() {
        clock?.invalidate()
        let timer = Timer(timeInterval: 1.0 / 20, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        RunLoop.main.add(timer, forMode: .common)  // keeps running in the drag's event-tracking loop
        clock = timer
    }
    private func tick() {
        let now = Self.now
        // The clock ticks 20 times a second: each published value is assigned only when the tick changed it, so the rows and
        // dots observing the session are not re-rendered on every tick of an unchanged drag.
        var nextSpring = spring
        let due = nextSpring.due(at: now)
        if nextSpring != spring { spring = nextSpring }
        if let space = due, state.active, !state.dropped, space != shown() {
            if let current = shown() { state.springOpened(from: current) }
            select(space)
        }
        let buttonDown = NSEvent.pressedMouseButtons & 1 != 0
        let escape = CGEventSource.keyState(.combinedSessionState, key: 0x35)
        var nextState = state
        let outcome = nextState.tick(now: now, buttonDown: buttonDown, escape: escape, shown: shown())
        if nextState != state { state = nextState }
        switch outcome {
        case .none: break
        case .landed:
            stopClock()
            DispatchQueue.main.asyncAfter(deadline: .now() + ChromiumSpaceDragState.landingHold) { [weak self] in self?.finish() }
        case .cancelled(let restore):
            stopClock()
            finish()
            if let restore { select(restore) }
        }
    }
    private func stopClock() { clock?.invalidate(); clock = nil }
    private func finish() {
        guard clock == nil else { return }  // a new drag began meanwhile
        state = ChromiumSpaceDragState(); spring.reset()
    }
}

/// The Library's form of the same move, as action JSON for its `act` callback.
enum ChromiumSpaceMove {
    static func libraryData(_ id: UUID, to space: UUID, placement: ChromiumSpacePlacement?) -> Data {
        var body: [String: Any] = ["operation": "movePages", "workspace": space.uuidString, "records": [id.uuidString]]
        if let placement {
            body["name"] = placement.area.rawValue
            if let folder = placement.folder { body["folder"] = folder.uuidString }
            if let before = placement.before, before != id { body["anchor"] = before.uuidString }
        }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }
}
