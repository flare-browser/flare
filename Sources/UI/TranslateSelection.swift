import AppKit
import SwiftUI
#if canImport(Translation)
import Translation
#endif

/// Edit ▸ Translate Selection: the system translation popover (macOS 14.4 and later) for the text selected on the
/// page. Translation runs in macOS; Flare sends the text nowhere itself.
@MainActor
enum TranslateSelection {
    private static var panel: NSPanel?

    static var isAvailable: Bool {
        if #available(macOS 14.4, *) { return true }
        return false
    }

    /// Presents the system popover for `text` near `window`, or does nothing before macOS 14.4.
    static func show(_ text: String, near window: NSWindow?) {
        panel?.close()
        guard #available(macOS 14.4, *) else { return }
        let host = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 1, height: 1), styleMask: [.borderless, .nonactivatingPanel],
                           backing: .buffered, defer: false)
        host.isReleasedWhenClosed = false
        host.backgroundColor = .clear
        host.hasShadow = false
        host.level = .floating
        host.contentViewController = NSHostingController(rootView: TranslationAnchor(text: text) { [weak host] in host?.close() })
        if let window {
            host.setFrameOrigin(NSPoint(x: window.frame.midX, y: window.frame.midY + window.frame.height * 0.2))
        }
        host.orderFront(nil)
        panel = host
    }
}

/// A one-point view that presents the system translation popover and closes its panel when it is dismissed.
@available(macOS 14.4, *)
private struct TranslationAnchor: View {
    let text: String
    let done: () -> Void
    @StateObject private var shown = Flag()

    var body: some View {
        Color.clear.frame(width: 1, height: 1)
            .translationPresentation(isPresented: Binding(get: { shown.on }, set: { if !$0 { shown.on = false; done() } }), text: text)
            .onAppear { shown.on = true }
    }
}
