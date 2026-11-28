import AppKit
import SwiftUI

/// A standard color well with a circular face; clicking it opens the system color panel.
struct BoostColorNode: NSViewRepresentable {
    @Binding var color: Color
    let label: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeNSView(context: Context) -> CircularColorWell {
        let well = CircularColorWell()
        well.isBordered = false
        well.isContinuous = true
        well.target = context.coordinator
        well.action = #selector(Coordinator.changed(_:))
        well.setAccessibilityLabel(label)
        return well
    }
    /// The shared colour panel belongs to no window of ours; closing the editor closes it too, so it is not left open (and
    /// restored at the next launch).
    static func dismantleNSView(_ well: CircularColorWell, coordinator: Coordinator) {
        well.deactivate()
        if NSColorPanel.sharedColorPanelExists { NSColorPanel.shared.orderOut(nil) }
    }
    func updateNSView(_ well: CircularColorWell, context: Context) {
        context.coordinator.input = self
        well.color = NSColor(color)
        well.setAccessibilityLabel(label)
        well.needsDisplay = true
    }
    final class Coordinator: NSObject {
        var input: BoostColorNode
        init(_ input: BoostColorNode) { self.input = input }
        @objc func changed(_ sender: NSColorWell) { input.color = Color(nsColor: sender.color) }
    }
    final class CircularColorWell: NSColorWell {
        override var acceptsFirstResponder: Bool { true }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        /// A well inside a sheet or a floating editor window does not always get the system's own activation: the window
        /// must be key, the well active and the shared colour panel shown (and usable while a sheet is up).
        override func mouseDown(with event: NSEvent) {
            window?.makeKeyAndOrderFront(nil)
            window?.makeFirstResponder(self)
            activate(true)
            let panel = NSColorPanel.shared
            // Never saved for restoring: it would reopen at the next launch, apart from any editor.
            panel.isRestorable = false
            panel.worksWhenModal = true
            panel.color = color
            panel.orderFront(nil)
        }
        override func draw(_ dirtyRect: NSRect) {
            let circle = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4))
            color.setFill(); circle.fill()
            NSColor.white.setStroke(); circle.lineWidth = 4; circle.stroke()
            if isActive {
                NSColor.keyboardFocusIndicatorColor.setStroke()
                let focus = NSBezierPath(ovalIn: bounds.insetBy(dx: 1, dy: 1)); focus.lineWidth = 1; focus.stroke()
            }
        }
    }
}
