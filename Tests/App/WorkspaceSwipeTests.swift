import AppKit
import Combine
import SwiftUI

/// Engine-independent swipe seam: no BrowserState, only a context provider and a commit callback.
@MainActor
func runWorkspaceSwipeSeamTests() {
    let spaces = [UUID(), UUID(), UUID()]
    var current = 0
    var available = true
    var commits: [(Int, WorkspaceSwipeContext)] = []
    let model = WorkspaceSwipeModel(
        context: { available ? WorkspaceSwipeContext(space: spaces[current], index: current, count: spaces.count, width: 220) : nil },
        commit: { target, context in commits.append((target, context)); current = target })
    var published = 0
    let observation = model.objectWillChange.sink { published += 1 }
    defer { observation.cancel() }

    model.change(dx: -100, dy: 0)
    check(!model.swipe.active && model.translation == 0, "seam ignores scrolls before begin")
    model.begin()
    check(model.origin == spaces[0] && published > 0, "begin records the stable origin Space and publishes")
    check(!model.change(dx: -6, dy: 0) && !model.isHorizontal, "seam leaves undecided motion unclaimed")
    check(model.change(dx: -74, dy: 1) && model.isHorizontal, "seam claims locked horizontal motion")
    check(model.translation == -80, "seam translation follows the finger")
    check(abs(model.highlightedIndex - 80.0 / 220) < 0.0001, "seam highlight is fractional")
    model.end()
    check(current == 1 && commits.count == 1 && commits[0].0 == 1 && commits[0].1.space == spaces[0],
          "seam commits once with the origin context")
    check(!model.swipe.active && model.origin == nil && model.translation == 0, "commit resets the gesture")
    model.end()
    check(commits.count == 1, "a finished gesture never commits again")

    model.begin(); model.change(dx: -100, dy: 0); model.end(cancelled: true)
    check(current == 1 && commits.count == 1, "cancelled end does not commit")
    model.begin(); model.change(dx: -100, dy: 0); model.cancel(); model.end()
    check(current == 1 && commits.count == 1, "cancel before end does not commit")

    model.begin(); model.change(dx: -30, dy: 0)
    current = 2
    check(model.translation == 0, "a Space switched elsewhere hides stale translation")
    check(!model.change(dx: -100, dy: 0) && !model.swipe.active, "a stale gesture cancels on the next step")
    model.end()
    check(current == 2 && commits.count == 1, "a stale gesture never commits")

    model.begin(); model.change(dx: -100, dy: 0)
    check(model.translation > -20 && model.translation < 0, "last Space rubber-bands without wrapping")
    model.end()
    check(current == 2 && commits.count == 1, "edge swipe snaps back")

    model.begin(); model.change(dx: 100, dy: 0)
    available = false
    check(model.translation == 0 && model.highlightedIndex == 0, "unknown context shows no displacement")
    model.end()
    check(current == 2 && commits.count == 1 && !model.swipe.active, "unknown context cancels instead of committing")
    available = true

    model.begin(); model.change(dx: 4, dy: 30); model.change(dx: 200, dy: 0)
    check(!model.isHorizontal, "vertical intent never becomes a swipe")
    model.end()
    check(current == 2 && commits.count == 1, "vertical intent never commits")

    // Released pages hold where the finger left them until a slow owner switches the Space, then slide on from there.
    var deferred = 0
    var pending: Int?
    let slow = WorkspaceSwipeModel(
        context: { WorkspaceSwipeContext(space: spaces[deferred], index: deferred, count: spaces.count, width: 220) },
        commit: { target, _ in pending = target })
    slow.begin(); slow.change(dx: -120, dy: 0); slow.end()
    check(pending == 1 && slow.settling == -120 && slow.translation == -120 && abs(slow.highlightedIndex - 120.0 / 220) < 0.0001,
          "a committed release holds its offset until the switch arrives")
    deferred = 1
    check(slow.translation == 0 && slow.highlightedIndex == 1, "the switch releases the hold")
    slow.begin()
    check(slow.settling == nil, "the next gesture clears any hold")
    slow.cancel()

    // A quick flick switches before the distance threshold; a slow drag of the same length does not.
    var flick = WorkspaceSwipe(); flick.begin()
    for _ in 0..<3 { flick.change(dx: -10, dy: 0) }
    check(flick.destination(index: 0, count: 3, width: 220) == 1, "a fast short flick switches")
    var crawl = WorkspaceSwipe(); crawl.begin()
    for _ in 0..<10 { crawl.change(dx: -3, dy: 0) }
    check(crawl.destination(index: 0, count: 3, width: 220) == nil, "a slow short drag snaps back")

    let detached = WorkspaceSwipeModel()
    detached.begin(); detached.change(dx: -100, dy: 0); detached.end()
    check(!detached.swipe.active && detached.highlightedIndex == 0, "a model without context is inert")
}

private final class WorkspaceSwipeSubclass: WorkspaceSwipeModel {}
nonisolated(unsafe) private var swipeEventWindow: NSWindow?
/// An unordered window is not resolved from a synthesized event's window number, so the test pins it.
private final class WindowedScrollEvent: NSEvent { override var window: NSWindow? { swipeEventWindow } }

/// Drives the real local monitor through `NSApp.sendEvent` with an unordered window; nothing is shown on screen.
@MainActor
func runWorkspaceSwipeRegionTests() {
    var subclassPublished = 0
    let subclass = WorkspaceSwipeSubclass()
    let token = subclass.objectWillChange.sink { subclassPublished += 1 }
    subclass.begin()
    check(subclassPublished > 0, "adapter subclasses publish base swipe changes")
    token.cancel()

    let spaces = [UUID(), UUID(), UUID()]
    var current = 0, commits = 0, enabled = true
    let model = WorkspaceSwipeModel(context: { WorkspaceSwipeContext(space: spaces[current], index: current, count: 3, width: 220) },
                                    commit: { target, _ in current = target; commits += 1 })
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    swipeEventWindow = window
    defer { swipeEventWindow = nil }
    let host = NSHostingView(rootView: HStack(spacing: 0) {
        WorkspaceSwipeRegion(model: model, isEnabled: { enabled }).frame(width: 240)
        Color.clear
    })
    host.frame = window.contentView?.bounds ?? .zero
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    func send(x: Double, dx: Int32 = 0, dy: Int32 = 0, phase: Int64 = 0, momentum: Int64 = 0, precise: Bool = true) {
        guard let event = CGEvent(scrollWheelEvent2Source: nil, units: precise ? .pixel : .line, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0) else { return }
        event.setIntegerValueField(.scrollWheelEventIsContinuous, value: precise ? 1 : 0)
        event.setIntegerValueField(.scrollWheelEventScrollPhase, value: phase)
        event.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
        let point = window.convertPoint(toScreen: NSPoint(x: x, y: 200))
        event.location = CGPoint(x: point.x, y: (NSScreen.screens.first?.frame.height ?? 0) - point.y)
        guard let scroll = NSEvent(cgEvent: event) else { return }
        object_setClass(scroll, WindowedScrollEvent.self)
        NSApp.sendEvent(scroll)
    }
    let began: Int64 = 1, changed: Int64 = 2, ended: Int64 = 4, cancelled: Int64 = 8

    send(x: 50, phase: began); send(x: 50, dx: -90, phase: changed)
    check(model.isHorizontal, "region feeds precise horizontal scrolls to the model")
    send(x: 50, phase: ended)
    check(current == 1 && commits == 1 && !model.swipe.active, "region ends and commits once")
    send(x: 400, phase: began)
    check(!model.swipe.active, "region ignores gestures beginning outside its bounds")
    send(x: 50, phase: began, precise: false)
    check(!model.swipe.active, "region passes mouse wheels through")
    send(x: 50, dx: -90, momentum: 1)
    check(!model.swipe.active, "region passes momentum through")
    send(x: 50, phase: began); send(x: 50, dy: 40, phase: changed)
    check(model.swipe.active && !model.isHorizontal, "region leaves vertical intent unclaimed")
    send(x: 50, phase: ended)
    check(current == 1 && commits == 1, "vertical intent never commits")
    send(x: 50, phase: began); send(x: 50, dx: -90, phase: changed); send(x: 50, phase: cancelled)
    check(current == 1 && commits == 1 && !model.swipe.active, "cancelled trackpad phase never commits")
    send(x: 50, phase: began); send(x: 50, dx: -90, phase: changed)
    enabled = false; send(x: 50, dx: -10, phase: changed); enabled = true
    check(!model.swipe.active, "disabled region cancels an active swipe")
    send(x: 50, phase: began); send(x: 50, dx: -90, phase: changed)
    NotificationCenter.default.post(name: NSWindow.didResignKeyNotification, object: window)
    check(!model.swipe.active, "window resign cancels an active swipe")
    send(x: 50, phase: began); send(x: 50, dx: -90, phase: changed)
    window.contentView = NSView()
    check(!model.swipe.active, "removing the region cancels an active swipe")
    send(x: 50, phase: began)
    check(!model.swipe.active && current == 1 && commits == 1, "removed region no longer captures scrolls")
}
