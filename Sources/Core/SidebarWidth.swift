import Foundation

/// The sidebar's width rules, shared by the WebKit app's resize handle and the Chromium sidebar so both clamp, save and
/// collapse the same way.
enum SidebarWidthRule {
    static let range = 220.0...380.0
    /// Dragging the edge this far left of the narrowest width collapses the sidebar when released.
    static let collapseThreshold = 150.0

    /// The width the sidebar may be saved at.
    static func clamped(_ width: Double) -> Double { min(range.upperBound, max(range.lowerBound, width)) }
    /// A drag that ended at `raw` hides the sidebar instead of resizing it.
    static func collapses(_ raw: Double) -> Bool { raw < collapseThreshold }
}
