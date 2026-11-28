import AppKit
import SwiftUI

// The Settings window (icon tabs across the top, one pane at a time, one window).
// Called only by LayoutBridge.swift.
// Every save goes through the `save` callback (the layout owner); nothing here writes settings.json. No @State; macOS 13.

/// The Settings panes in toolbar order; raw values are the `pane` ids of FlareLayoutShowSettings and `showSettings`.
enum ChromiumSettingsPane: String, CaseIterable {
    case account, general, profiles, powerups, shortcuts, advanced

    /// Flare's own names: the AI and power features page is "Powerups".
    var title: String {
        switch self {
        case .account: return "Account"
        case .general: return "General"
        case .profiles: return "Profiles"
        case .powerups: return "Powerups"
        case .shortcuts: return "Shortcuts"
        case .advanced: return "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .account: return "person.crop.circle"
        case .general: return "gearshape"
        case .profiles: return "person.2"
        case .powerups: return "bolt.fill"
        case .shortcuts: return "command"
        case .advanced: return "slider.horizontal.3"
        }
    }

    /// The first window size (content points, tab bar included); panes scroll inside it, and the user may resize it (the frame
    /// is remembered, `ChromiumSettingsFrame`). The Settings window is 684x650 pt; the
    /// minimum is 640x440, which keeps the centred tab row clear of the traffic lights.
    static let width: CGFloat = 684
    static let standardHeight: CGFloat = 650
    static let minimumSize = NSSize(width: 640, height: 440)
    /// The toolbar tabs, packed and centred: 56 pt pitch (52 pt tab, 4 pt gap) that grows only for a label wider than the tab,
    /// a 24 pt icon row and a 13 pt label .
    static let tabWidth: CGFloat = 52
    static let tabGap: CGFloat = 4
    static var tabPitch: CGFloat { tabWidth + tabGap }
    static let tabHeight: CGFloat = 48
    static let tabIcon: CGFloat = 24
    static let tabLabel: CGFloat = 13
    /// The tab row starts inside the transparent title bar, level with the traffic lights; the packed row is centred, so it
    /// clears them at the narrowest window (`tabsClearTrafficLights`).
    static let tabBarTop: CGFloat = 6
    /// The traffic lights' trailing edge in a standard title bar.
    static let trafficLightsEnd: CGFloat = 78

    /// Whether the centred tab row starts to the right of the traffic lights in a window `width` points wide.
    static func tabsClearTrafficLights(width: CGFloat) -> Bool {
        (width - CGFloat(allCases.count) * tabPitch + tabGap) / 2 > trafficLightsEnd
    }

    /// The packed tab row's width at the standard pitch (a label wider than its tab only grows it).
    static var tabRowWidth: CGFloat { CGFloat(allCases.count) * tabPitch - tabGap }
    /// The whole tab bar: the top inset, one tab and the gap below.
    static let tabBarHeight: CGFloat = tabBarTop + tabHeight + 10

    /// Where the tab row starts in a window `width` points wide: centred, but never left of the traffic lights' edge. The tab
    /// bar lays out with this, and `tabsClearTrafficLights` states the same rule, so a longer title or a new pane cannot
    /// slide a tab under the buttons.
    static func tabRowLeading(width: CGFloat) -> CGFloat {
        Swift.max((width - tabRowWidth) / 2, trafficLightsEnd)
    }

    /// A tab's tooltip: its title, one space, then its shortcut.
    static func tooltip(_ pane: ChromiumSettingsPane) -> String { "\(pane.title) ⌘\(pane.shortcutKey)" }

    /// Command-1 ... Command-6 choose the panes in toolbar order.
    var shortcutKey: String { String((Self.allCases.firstIndex(of: self) ?? 0) + 1) }

    /// The pane for a shortcut digit; nil for anything but "1" through "8".
    static func forShortcut(_ key: String) -> ChromiumSettingsPane? {
        guard let number = Int(key), number >= 1, number <= allCases.count else { return nil }
        return allCases[number - 1]
    }

    /// A pane id from a caller; nil for nil or an unknown name (the caller keeps the last pane).
    static func resolve(_ name: String?) -> ChromiumSettingsPane? { name.flatMap(ChromiumSettingsPane.init(rawValue:)) }

    /// The window height on a screen with `available` points of visible height: the standard height, never beyond the screen
    /// and never below the minimum.
    static func windowHeight(available: CGFloat) -> CGFloat {
        Swift.min(standardHeight, Swift.max(minimumSize.height, available - 60))
    }

    /// How wide a pane's content column may grow. Panes that are long lists of groups (Profiles, Shortcuts) use a wider
    /// column in a wide window; the rest keep the readable form measure and centre.
    var contentMeasure: CGFloat {
        switch self {
        case .profiles, .shortcuts: return Self.wideMeasure
        default: return Self.formMeasure
        }
    }
    static let formMeasure: CGFloat = PanelMetric.formMeasure + 40
    static let wideMeasure: CGFloat = 880
}

/// The remembered Settings window frame: stored as a string, clamped to the minimum size and the screen it is restored on.
enum ChromiumSettingsFrame {
    static let defaultsKey = "FlareSettingsWindowFrame"

    /// The saved frame fitted to `visible`: at least the minimum size, no larger than the screen, moved fully on screen.
    /// nil when nothing usable was saved (the caller uses the standard size, centred).
    static func restored(_ saved: String?, visible: NSRect) -> NSRect? {
        guard let saved, !visible.isEmpty else { return nil }
        let frame = NSRectFromString(saved)
        guard frame.width.isFinite, frame.height.isFinite, frame.origin.x.isFinite, frame.origin.y.isFinite, frame.width > 0, frame.height > 0 else { return nil }
        let minimum = ChromiumSettingsPane.minimumSize
        let width = Swift.min(Swift.max(frame.width, minimum.width), Swift.max(visible.width, minimum.width))
        let height = Swift.min(Swift.max(frame.height, minimum.height), Swift.max(visible.height, minimum.height))
        let x = Swift.min(Swift.max(frame.minX, visible.minX), Swift.max(visible.minX, visible.maxX - width))
        let y = Swift.min(Swift.max(frame.minY, visible.minY), Swift.max(visible.minY, visible.maxY - height))
        return NSRect(x: x, y: y, width: width, height: height)
    }
}

/// Whether a scrolling pane continues below the visible part (drives the bottom fade).
enum ChromiumScrollFade {
    static func hasMore(content: CGFloat, viewport: CGFloat, offset: CGFloat) -> Bool {
        content > viewport + 1 && content - viewport - offset > 8
    }
}

/// How a settings change takes effect, for the helper text of settings that do not apply at once.
enum ChromiumSettingsTiming {
    static let nextLaunch = "Takes effect the next time Flare starts."
    static let nextPage = "Applies to pages you load after the change."
}

/// The chosen pane, shared by the tab bar, the content and the window title.
@MainActor
final class ChromiumSettingsNavigation: ObservableObject {
    @Published var pane: ChromiumSettingsPane
    init(_ pane: ChromiumSettingsPane) { self.pane = pane }
}

@MainActor
enum ChromiumSettingsWindow {
    private static var shown: ChromiumSettingsWindowController?
    private static var lastPane = ChromiumSettingsPane.account

    /// One Settings window. `pane` nil (or unknown) keeps the last pane. `load` returns the owner's settings; `save` writes
    /// through the owner and returns nil or the refusal message; `open` names an existing panel or action: "profiles",
    /// "shortcuts", "siteSearch", "import", "downloads", "defaultBrowser".
    static func show(pane: String?, load: @escaping () -> AppSettings, save: @escaping (AppSettings) -> String?, open: @escaping (String) -> Void) {
        let chosen = ChromiumSettingsPane.resolve(pane)
        if let shown {
            shown.model.reload()
            if let chosen { shown.navigation.pane = chosen }
            shown.window.makeKeyAndOrderFront(nil)
            return
        }
        let controller = ChromiumSettingsWindowController(pane: chosen ?? lastPane, load: load, save: save, open: open)
        shown = controller
        controller.present()
    }

    static func closeAll() { shown?.window.close() }

    fileprivate static func didClose(_ controller: ChromiumSettingsWindowController) {
        guard shown === controller else { return }
        lastPane = controller.navigation.pane
        shown = nil
    }
}

/// Escape closes the window, whichever control has focus.
private final class ChromiumSettingsNSWindow: PanelNSWindow {
    override func cancelOperation(_ sender: Any?) { close() }
}

@MainActor
private final class ChromiumSettingsWindowController: NSObject, NSWindowDelegate {
    let window: NSWindow
    let model: ChromiumSettingsModel
    let navigation: ChromiumSettingsNavigation
    private var observer: Any?
    private var themeObserver: Any?
    private var keyObserver: NSObjectProtocol?

    init(pane: ChromiumSettingsPane, load: @escaping () -> AppSettings, save: @escaping (AppSettings) -> String?, open: @escaping (String) -> Void) {
        model = ChromiumSettingsModel(load: load, save: save, open: open)
        navigation = ChromiumSettingsNavigation(pane)
        let size = NSSize(width: ChromiumSettingsPane.width, height: ChromiumSettingsPane.standardHeight)
        window = ChromiumSettingsNSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                                          backing: .buffered, defer: false)
        super.init()
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.identifier = NSUserInterfaceItemIdentifier("FlareSettings")
        window.title = pane.title
        window.contentMinSize = ChromiumSettingsPane.minimumSize
        // The kit chrome over the active Space's theme: the tabs sit in the transparent title bar beside the traffic lights.
        PanelChrome.dress(window, kind: .wide, theme: PanelSpaceTheme.active())
        themeObserver = PanelChrome.followSpaceTheme(window)
        window.contentView = PanelWindow.hosting(ChromiumSettingsRootView(model: model, navigation: navigation))
        ChromiumKeyLoop.configure(window)
        // @Published emits before the new value is stored; hop to the next main-queue turn so the flush below sees the new pane
        // (flushing inside the emission drew the old pane and left the click one step behind).
        observer = navigation.$pane.removeDuplicates().receive(on: DispatchQueue.main).sink { [weak self] pane in self?.paneChanged(pane) }
        keyObserver = NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.model.reload() }
        }
    }

    deinit { if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) } }

    func present() {
        let visible = (window.screen ?? NSScreen.main)?.visibleFrame ?? .zero
        if let frame = ChromiumSettingsFrame.restored(UserDefaults.standard.string(forKey: ChromiumSettingsFrame.defaultsKey), visible: visible) {
            window.setFrame(frame, display: false)
        } else {
            fit()
            window.center()
        }
        window.makeKeyAndOrderFront(nil)
    }

    private func remember() {
        UserDefaults.standard.set(NSStringFromRect(window.frame), forKey: ChromiumSettingsFrame.defaultsKey)
    }

    func windowDidEndLiveResize(_ notification: Notification) { remember() }
    func windowDidMove(_ notification: Notification) { if window.isVisible { remember() } }

    private func paneChanged(_ pane: ChromiumSettingsPane) {
        window.title = pane.title
        model.error = nil
        // The window keeps its size; make sure the new pane is laid out and drawn even while the app is in the background.
        window.contentView?.needsLayout = true
        window.contentView?.needsDisplay = true
    }

    /// The first size: the standard window, shortened to fit a small screen.
    private func fit() {
        let available = (window.screen ?? NSScreen.main)?.visibleFrame.height ?? 800
        let content = NSRect(origin: .zero, size: NSSize(width: ChromiumSettingsPane.width, height: ChromiumSettingsPane.windowHeight(available: available)))
        window.setContentSize(content.size)
    }

    func windowWillClose(_ notification: Notification) {
        remember()
        ChromiumSettingsWindow.didClose(self)
    }
}

// MARK: Content

private struct ChromiumSettingsRootView: View {
    @ObservedObject var model: ChromiumSettingsModel
    @ObservedObject var navigation: ChromiumSettingsNavigation
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(spacing: 0) {
            ChromiumSettingsTabBar(selection: $navigation.pane)
            // The pane is keyed by its id so its state (drafts, scroll position) never outlives the tab, and the old and new
            // panes cross-fade (instantly under Reduce Motion).
            ZStack {
                content
                    .id(navigation.pane)
                    .transition(reduced ? .identity : .opacity.combined(with: .scale(scale: 0.992)))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .animation(PanelMotion.reveal(reduced), value: navigation.pane)
        }
        .panelSpaceThemedRoot()
        .panelToast(model.toasts)
        .background(shortcuts)
    }

    /// Command-1 ... Command-6, active while the Settings window is key.
    private var shortcuts: some View {
        ZStack {
            ForEach(ChromiumSettingsPane.allCases, id: \.self) { pane in
                Button("") { navigation.pane = pane }
                    .keyboardShortcut(KeyEquivalent(Character(pane.shortcutKey)), modifiers: .command)
            }
        }
        .opacity(0).frame(width: 0, height: 0).allowsHitTesting(false).accessibilityHidden(true)
    }

    @ViewBuilder private var content: some View {
        switch navigation.pane {
        case .account: ChromiumAccountPane(model: model)
        case .general: ChromiumGeneralPane(model: model)
        case .profiles: ChromiumProfilesPane(model: model)
        case .powerups: ChromiumPowerupsPane(model: model)
        case .shortcuts: ChromiumShortcutsPane(model: model)
        case .advanced: ChromiumAdvancedPane(model: model) { navigation.pane = $0 }
        }
    }
}

/// The icon tabs in the transparent title bar: a symbol over a title. The chosen tab sits on a raised neutral plate that
/// springs between tabs (no animation under Reduce Motion); the accent is not used, as in the kit's pill picker.
private struct ChromiumSettingsTabBar: View {
    @Binding var selection: ChromiumSettingsPane
    @Namespace private var plate
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: ChromiumSettingsPane.tabGap) {
                ForEach(ChromiumSettingsPane.allCases, id: \.self) { pane in
                    ChromiumSettingsTab(pane: pane, selected: pane == selection, namespace: plate) {
                        if pane != selection { withAnimation(PanelKitMotion.spring(reduced)) { selection = pane } }
                    }
                }
            }
            .fixedSize()
            .padding(.top, ChromiumSettingsPane.tabBarTop).padding(.bottom, 10)
            .padding(.leading, ChromiumSettingsPane.tabRowLeading(width: proxy.size.width))
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: ChromiumSettingsPane.tabBarHeight)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Settings panes")
    }
}

private struct ChromiumSettingsTab: View {
    let pane: ChromiumSettingsPane
    let selected: Bool
    let namespace: Namespace.ID
    let action: () -> Void
    @StateObject private var hovering = Flag()
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            VStack(spacing: 1) {
                Image(systemName: pane.symbol).font(.system(size: 17, weight: .medium)).frame(height: ChromiumSettingsPane.tabIcon)
                Text(pane.title).font(.system(size: ChromiumSettingsPane.tabLabel, weight: selected ? .semibold : .medium))
                    .lineLimit(1).fixedSize()
            }
            .foregroundStyle(selected || hovering.on ? Color.primary : PanelInk.secondary(scheme))
            .padding(.horizontal, 4)
            .frame(minWidth: ChromiumSettingsPane.tabWidth, minHeight: ChromiumSettingsPane.tabHeight)
            .background { plate }
            .contentShape(RoundedRectangle(cornerRadius: PanelRadius.medium, style: .continuous))
        }
        .buttonStyle(.plain)
        .modifier(PanelFocusRing(radius: PanelRadius.medium, inset: -1))
        .onHover { hovering.on = $0 }
        .help(ChromiumSettingsPane.tooltip(pane))
        .accessibilityLabel(pane.title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var plate: some View {
        let shape = RoundedRectangle(cornerRadius: PanelRadius.medium, style: .continuous)
        ZStack {
            if hovering.on && !selected { shape.fill(PanelInk.hover(scheme)) }
            if selected {
                shape.fill(scheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.85))
                    .shadow(color: .black.opacity(scheme == .dark ? 0.28 : 0.1), radius: 1.5, y: 0.5)
                    .matchedGeometryEffect(id: "plate", in: namespace)
            }
        }
    }
}
