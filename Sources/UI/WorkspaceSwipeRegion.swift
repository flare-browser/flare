import SwiftUI
import AppKit

/// Feeds precise horizontal trackpad scrolls inside this view's bounds to a `WorkspaceSwipeModel`.
/// The local monitor is bounded to this rectangle and its window, and is removed with the view. Mouse wheels,
/// momentum and vertical intent pass through. Losing key status, leaving the window, being disabled or being
/// removed cancels an active gesture. `isEnabled` is read per event, so it may reflect live state.
struct WorkspaceSwipeRegion: NSViewRepresentable {
    @ObservedObject var model: WorkspaceSwipeModel
    var reduceMotion = false
    var isEnabled: () -> Bool = { true }
    @Environment(\.accessibilityReduceMotion) private var systemReduced

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }
    func makeNSView(context: Context) -> NSView {
        let coordinator = context.coordinator
        let view = RegionView()
        view.windowChanged = { [weak coordinator] in coordinator?.cancel() }
        coordinator.view = view
        update(coordinator)
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak coordinator] event in
            let consumed = MainActor.assumeIsolated { coordinator?.handle(event) ?? false }
            return consumed ? nil : event
        }
        coordinator.resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil, queue: .main) { [weak coordinator] note in
            MainActor.assumeIsolated {
                if let window = note.object as? NSWindow, window === coordinator?.view?.window { coordinator?.cancel() }
            }
        }
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {
        if context.coordinator.model !== model { context.coordinator.cancel() }
        update(context.coordinator)
    }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let monitor = coordinator.monitor { NSEvent.removeMonitor(monitor) }
        if let observer = coordinator.resignObserver { NotificationCenter.default.removeObserver(observer) }
        (view as? RegionView)?.windowChanged = nil
        coordinator.monitor = nil; coordinator.resignObserver = nil
        coordinator.cancel()
    }
    private func update(_ coordinator: Coordinator) {
        coordinator.model = model
        coordinator.reduced = systemReduced || reduceMotion
        coordinator.isEnabled = isEnabled
    }

    final class RegionView: NSView {
        var windowChanged: (() -> Void)?
        override func viewWillMove(toWindow newWindow: NSWindow?) {
            if newWindow !== window { windowChanged?() }
            super.viewWillMove(toWindow: newWindow)
        }
    }

    @MainActor final class Coordinator {
        var model: WorkspaceSwipeModel
        weak var view: NSView?
        var reduced = false
        var isEnabled: () -> Bool = { true }
        var monitor: Any?
        var resignObserver: Any?
        init(model: WorkspaceSwipeModel) { self.model = model }
        /// Publishes only when a gesture is in flight, so mounting and updates stay quiet.
        func cancel() { if model.swipe.active { model.cancel() } }

        func handle(_ event: NSEvent) -> Bool {
            guard let view, let window = view.window, event.window === window else { return false }
            guard isEnabled() else {
                cancel()
                return false
            }
            guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return false }
            if event.phase.contains(.began) {
                guard view.bounds.contains(view.convert(event.locationInWindow, from: nil)),
                      (model.context()?.count ?? 0) > 1 else { return false }
                model.begin()
            }
            guard model.swipe.active else { return false }
            let claimed = model.change(dx: event.scrollingDeltaX, dy: event.scrollingDeltaY)
            if event.phase.contains(.ended) || event.phase.contains(.cancelled) {
                withAnimation(FlareMotion.chrome(reduced)) {
                    model.end(cancelled: event.phase.contains(.cancelled))
                }
            }
            return claimed
        }
    }
}
