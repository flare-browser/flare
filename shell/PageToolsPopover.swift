import AppKit
import SwiftUI

// Page Tools popover: replaces the long flat menu behind the slider button. Four square actions, the
// extension grid, the site's permission rows, a connection chip and a "..." overflow that keeps every other old action. It opens in
// `ChromiumAnchoredPanel` (a child panel drawn in the Space's theme), not SwiftUI's `.popover`.
// What each part lists is decided by the pure types at the top (tested without a window). No @State; macOS 13.

/// One request the popover can send, as the sidebar model's `send` takes it.
struct ChromiumPageToolsRequest: Equatable {
    var operation: ChromiumSidebarAction.Operation
    var command: ChromiumSidebarAction.Command? = nil
    var name: String? = nil
    static func op(_ operation: ChromiumSidebarAction.Operation, name: String? = nil) -> Self { .init(operation: operation, name: name) }
    static func command(_ command: ChromiumSidebarAction.Command) -> Self { .init(operation: .command, command: command) }
}

/// What the page and the window allow, read from the sidebar snapshot.
struct ChromiumPageToolsContext: Equatable {
    var url: String? = nil
    var isPrivate = false
    var hasLayout = true
    var canReopen = false
    var canTranslatePage = false
    var canTranslateSelection = false

    init(url: String? = nil, isPrivate: Bool = false, hasLayout: Bool = true, canReopen: Bool = false,
         canTranslatePage: Bool = ChromiumPageToolsContext.platformTranslatePage, canTranslateSelection: Bool = ChromiumPageToolsContext.platformTranslateSelection) {
        self.url = url; self.isPrivate = isPrivate; self.hasLayout = hasLayout; self.canReopen = canReopen
        self.canTranslatePage = canTranslatePage; self.canTranslateSelection = canTranslateSelection
    }
    init(snapshot: ChromiumSidebarSnapshot) {
        let page = snapshot.pages.first { $0.id == snapshot.selected }
        self.init(url: page?.url, isPrivate: snapshot.isPrivate, hasLayout: snapshot.workspaceLayout != nil, canReopen: snapshot.workspaceLayout?.canReopen ?? false)
    }
    static var platformTranslatePage: Bool { if #available(macOS 15.0, *) { return true } else { return false } }
    static var platformTranslateSelection: Bool { if #available(macOS 14.4, *) { return true } else { return false } }

    /// Saved-layout features (Site Styles, Archive, import and export, capture) are for ordinary windows with a layout.
    var offersLibrary: Bool { !isPrivate && hasLayout }
    /// Site Styles restyle a website, so they need one: an empty window or a blank or internal page has nothing to style.
    var stylesSite: Bool { offersLibrary && webURL != nil }
    /// The page's web address, for sharing and per-site settings.
    var webURL: URL? {
        guard let text = url?.trimmingCharacters(in: .whitespacesAndNewlines), let value = URL(string: text),
              let scheme = value.scheme?.lowercased(), scheme == "http" || scheme == "https", value.host != nil else { return nil }
        return value
    }
}

struct ChromiumPageToolsEntry: Identifiable, Equatable {
    var title: String
    var symbol: String
    var request: ChromiumPageToolsRequest
    var enabled = true
    var id: String { "\(request.operation.rawValue)/\(request.command?.rawValue ?? "")/\(request.name ?? "")" }
}

/// A row of the overflow menu: an entry, or a titled submenu of entries.
indirect enum ChromiumPageToolsNode: Identifiable, Equatable {
    case item(ChromiumPageToolsEntry)
    case submenu(title: String, symbol: String, [ChromiumPageToolsNode])
    var id: String {
        switch self {
        case .item(let entry): return entry.id
        case .submenu(let title, _, _): return "submenu/\(title)"
        }
    }
    var requests: [ChromiumPageToolsRequest] {
        switch self {
        case .item(let entry): return [entry.request]
        case .submenu(_, _, let nodes): return nodes.flatMap(\.requests)
        }
    }
}

enum ChromiumPageToolsLayout {
    static let columns = 4
    static let width: CGFloat = 288

    private static func item(_ title: String, _ symbol: String, _ request: ChromiumPageToolsRequest, enabled: Bool = true) -> ChromiumPageToolsNode {
        .item(ChromiumPageToolsEntry(title: title, symbol: symbol, request: request, enabled: enabled))
    }

    /// The captures of the Capture tile's menu, in order.
    static func captureEntries(_ context: ChromiumPageToolsContext) -> [ChromiumPageToolsEntry] {
        guard context.offersLibrary else { return [] }
        return [("Capture…", "overlay"), ("Capture Visible Page", "visible"), ("Capture Full Page", "fullPage"), ("Capture in Portrait Mode…", "portrait")].map {
            ChromiumPageToolsEntry(title: $0.0, symbol: "camera", request: .op(.capture, name: $0.1))
        }
    }

    /// Emulate Device: Off, then each device.
    static var emulationEntries: [ChromiumPageToolsEntry] {
        [ChromiumPageToolsEntry(title: "Off", symbol: "iphone.slash", request: .op(.emulateDevice, name: "off"))]
            + DeviceEmulation.profiles.map { ChromiumPageToolsEntry(title: $0.title, symbol: "iphone", request: .op(.emulateDevice, name: $0.name)) }
    }

    /// The "..." menu: every action the old flat menu had that the popover's own controls do not show, in groups
    /// (a divider separates each group). Submenus keep the top level short.
    static func overflow(_ context: ChromiumPageToolsContext) -> [[ChromiumPageToolsNode]] {
        var groups: [[ChromiumPageToolsNode]] = []
        var pages: [ChromiumPageToolsNode] = [
            item("Downloads", "arrow.down.circle", .op(.showDownloads)),
            item("History", "clock", .command(.history))
        ]
        if context.offersLibrary {
            pages.append(item("Reopen Closed Tab", "arrow.uturn.backward", .command(.reopenClosed), enabled: context.canReopen))
            pages.append(item("Archive…", "archivebox", .op(.showArchive)))
        }
        groups.append(pages)
        if context.offersLibrary {
            groups.append([
                item("Edit Site Style…", "wand.and.stars", .op(.showBoostEditor), enabled: context.stylesSite),
                item("Site Style Library…", "square.stack", .op(.showBoosts))
            ])
        }
        var page: [ChromiumPageToolsNode] = [
            .submenu(title: "Copy", symbol: "doc.on.doc", [
                item("Copy Address", "link", .op(.copyPageLink, name: "address")),
                item("Copy as Markdown Link", "text.quote", .op(.copyPageLink, name: "markdown")),
                item("Copy as Quote", "quote.opening", .op(.copyPageLink, name: "quote")),
                item("Paste and Go", "doc.on.clipboard", .op(.pasteAndGo))
            ])
        ]
        var translate: [ChromiumPageToolsNode] = []
        if context.canTranslatePage { translate.append(item("Translate Page…", "character.bubble", .op(.translatePage))) }
        if context.canTranslateSelection { translate.append(item("Translate Selection", "character.cursor.ibeam", .op(.translateSelection))) }
        if !translate.isEmpty { page.append(.submenu(title: "Translate", symbol: "character.bubble", translate)) }
        page.append(.submenu(title: "Clear Site Data", symbol: "trash", [
            item("Clear Cookies and Reload", "trash", .op(.clearSiteData, name: "cookies")),
            item("Clear Cache and Reload", "trash", .op(.clearSiteData, name: "cache"))
        ]))
        page.append(.submenu(title: "Emulate Device", symbol: "iphone", emulationEntries.map { .item($0) }))
        page.append(item("Print…", "printer", .command(.printPage)))
        groups.append(page)
        var extensions: [ChromiumPageToolsNode] = [.submenu(title: "Extensions", symbol: "puzzlepiece.extension", [
            item("Manage Extensions…", "puzzlepiece.extension", .command(.extensions)),
            item("Chrome Web Store…", "bag", .command(.webStore)),
            item("Install This Store Extension…", "square.and.arrow.down", .op(.installStoreItem))
        ])]
        if context.offersLibrary {
            extensions.append(.submenu(title: "Import and Export", symbol: "square.and.arrow.down.on.square", [
                item("Import from Another Browser…", "square.and.arrow.down", .op(.importData)),
                item("Export Bookmarks…", "square.and.arrow.up", .op(.exportBookmarks))
            ]))
        }
        groups.append(extensions)
        groups.append([
            item("Developer Tools", "hammer", .command(.developer)),
            item("New Private Window", "eyeglasses", .command(.privateWindow))
        ])
        return groups
    }

    /// Requests the popover's top controls send themselves (so the overflow need not repeat them).
    static func directRequests(_ context: ChromiumPageToolsContext) -> [ChromiumPageToolsRequest] {
        var requests: [ChromiumPageToolsRequest] = [.command(.find), .command(.webStore), .op(.showSiteSettings), .command(.developer)]
        if context.offersLibrary { requests.append(.op(.showBoostEditor)) }
        requests += captureEntries(context).map(\.request)
        return requests
    }
}

/// Per-site answers the rows show, from the snapshot's `sitePermissions` (the layout owner's store for the selected page).
struct ChromiumPageToolsPermissions: Equatable {
    var camera: String?
    var microphone: String?
    var notifications: String?
    var geolocation: String? = nil
    init(camera: String?, microphone: String?, notifications: String?, geolocation: String? = nil) {
        self.camera = camera; self.microphone = microphone; self.notifications = notifications; self.geolocation = geolocation
    }
    /// Nil when the snapshot carries no answers (a page that is not on the web, or a window without the layout owner).
    init?(snapshot: ChromiumSidebarSnapshot) {
        guard let site = snapshot.sitePermissions else { return nil }
        self.init(camera: site.camera, microphone: site.microphone, notifications: site.notifications, geolocation: site.geolocation)
    }
}

struct ChromiumPageToolsRow: Identifiable, Equatable {
    var id: String
    var title: String
    var state: String
    var symbol: String
    var request: ChromiumPageToolsRequest
}

enum ChromiumPageToolsRows {
    /// "ask", "allow", "block" as a person reads them; anything unknown asks the person to open Site Settings.
    static func stateLabel(_ raw: String?) -> String {
        switch raw {
        case "allow"?: return "Allowed"
        case "block"?, "deny"?: return "Blocked"
        case "ask"?: return "Ask"
        default: return "Manage"
        }
    }

    /// Permission rows for a web page (Location is always refused by Flare's Chromium preview), then Developer Tools.
    static func rows(_ context: ChromiumPageToolsContext, permissions: ChromiumPageToolsPermissions? = nil, developerToolsOpen: Bool = false) -> [ChromiumPageToolsRow] {
        var rows: [ChromiumPageToolsRow] = []
        if context.webURL != nil {
            let settings = ChromiumPageToolsRequest.op(.showSiteSettings)
            rows.append(.init(id: "location", title: "Location", state: stateLabel(permissions?.geolocation ?? "block"), symbol: "location.slash.fill", request: settings))
            rows.append(.init(id: "camera", title: "Camera", state: stateLabel(permissions?.camera), symbol: "camera.fill", request: settings))
            rows.append(.init(id: "microphone", title: "Microphone", state: stateLabel(permissions?.microphone), symbol: "mic.fill", request: settings))
            rows.append(.init(id: "notifications", title: "Notifications", state: stateLabel(permissions?.notifications), symbol: "bell.fill", request: settings))
        }
        rows.append(.init(id: "developer", title: "Developer Tools", state: developerToolsOpen ? "Open" : "Inspect", symbol: "hammer.fill", request: .command(.developer)))
        return rows
    }

    /// Extensions as the grid lists them: pinned ones first, each group in the snapshot's order.
    static func extensionOrder(_ items: [ChromiumSidebarSnapshot.Extension]) -> [ChromiumSidebarSnapshot.Extension] {
        items.filter(\.pinned) + items.filter { !$0.pinned }
    }
}

/// The footer chip: a lock for https, a warning for http, nothing for pages that are not on the web.
struct ChromiumPageToolsChip: Equatable {
    var title: String
    var symbol: String
    var warns: Bool
    var detail: String
    static func chip(url: String?) -> ChromiumPageToolsChip? {
        switch ChromiumAddressSecurity(url) {
        case .secure: return .init(title: "Secure", symbol: "lock.fill", warns: false, detail: "The connection to this site is encrypted. Open Site Settings.")
        case .insecure: return .init(title: "Not secure", symbol: "exclamationmark.triangle.fill", warns: true, detail: "The connection to this site is not encrypted. Open Site Settings.")
        case .other: return nil
        }
    }
}

// MARK: Anchored panel (shared by Page Tools and the "+" create menu)

/// Where an anchored panel goes, in screen coordinates (bottom-left origin). `edge` is where the arrow sits: `.top` hangs the
/// panel below the anchor, `.bottom` stands it above, `.leading` puts it to the right of the anchor with the arrow on its left
/// edge (a card beside a row). `size` includes the arrow. Kept inside `visible` with a margin; the
/// arrow follows the anchor's centre but stays clear of the rounded corners.
enum ChromiumAnchoredPlacement {
    static let arrowHeight: CGFloat = 8
    static let arrowHalfWidth: CGFloat = 9
    static let radius: CGFloat = 12
    static let gap: CGFloat = 2
    static let margin: CGFloat = 8
    /// `arrowX` is the arrow's offset along its edge: from the left for `.top` and `.bottom`, from the top for `.leading`.
    struct Result: Equatable { var frame: CGRect; var arrowX: CGFloat }
    static func place(anchor: CGRect, size: CGSize, edge: Edge, visible: CGRect) -> Result {
        let width = size.width, height = size.height
        if edge == .leading {
            let x = min(max(anchor.maxX + gap, visible.minX + margin), max(visible.minX + margin, visible.maxX - margin - width))
            let y = min(max(anchor.midY - height / 2, visible.minY + margin), max(visible.minY + margin, visible.maxY - margin - height))
            let low = radius + arrowHalfWidth, high = max(low, height - radius - arrowHalfWidth)
            return Result(frame: CGRect(x: x, y: y, width: width, height: height), arrowX: min(max(y + height - anchor.midY, low), high))
        }
        let minX = visible.minX + margin, maxX = max(minX, visible.maxX - margin - width)
        let x = min(max(anchor.midX - width / 2, minX), maxX)
        var y = edge == .bottom ? anchor.maxY + gap : anchor.minY - gap - height
        y = min(max(y, visible.minY + margin), max(visible.minY + margin, visible.maxY - margin - height))
        let low = radius + arrowHalfWidth, high = max(low, width - radius - arrowHalfWidth)
        return Result(frame: CGRect(x: x, y: y, width: width, height: height), arrowX: min(max(anchor.midX - x, low), high))
    }
}

/// The panel's outline: a rounded rectangle with a small arrow on `edge` at `arrowX` (top-left coordinates).
struct ChromiumBubbleShape: Shape {
    var edge: Edge
    var arrowX: CGFloat
    func path(in rect: CGRect) -> Path {
        typealias P = ChromiumAnchoredPlacement
        let a = P.arrowHeight, half = P.arrowHalfWidth
        let body = edge == .top ? CGRect(x: rect.minX, y: rect.minY + a, width: rect.width, height: rect.height - a)
                                : CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: rect.height - a)
        var path = RoundedRectangle(cornerRadius: P.radius, style: .continuous).path(in: body)
        let x = rect.minX + arrowX
        var arrow = Path()
        if edge == .leading {
            let side = CGRect(x: rect.minX + a, y: rect.minY, width: rect.width - a, height: rect.height)
            path = RoundedRectangle(cornerRadius: P.radius, style: .continuous).path(in: side)
            let y = rect.minY + arrowX
            arrow.move(to: CGPoint(x: side.minX + 0.5, y: y - half)); arrow.addLine(to: CGPoint(x: rect.minX, y: y)); arrow.addLine(to: CGPoint(x: side.minX + 0.5, y: y + half))
        } else if edge == .top {
            arrow.move(to: CGPoint(x: x - half, y: body.minY + 0.5)); arrow.addLine(to: CGPoint(x: x, y: rect.minY)); arrow.addLine(to: CGPoint(x: x + half, y: body.minY + 0.5))
        } else {
            arrow.move(to: CGPoint(x: x - half, y: body.maxY - 0.5)); arrow.addLine(to: CGPoint(x: x, y: rect.maxY)); arrow.addLine(to: CGPoint(x: x + half, y: body.maxY - 0.5))
        }
        arrow.closeSubpath()
        path.addPath(arrow)
        return path
    }
}

/// The panel's surface: the Space's own theme (as the sidebar draws it) in the scheme the sidebar resolved for it, or Flare's
/// opaque command-bar fill when there is no theme. One shape carries surface, arrow and hairline, so they always match.
struct ChromiumPanelSurface<Content: View>: View {
    let theme: WorkspaceTheme?
    let scheme: ColorScheme
    let edge: Edge
    let arrowX: CGFloat
    let content: Content
    var body: some View {
        let shape = ChromiumBubbleShape(edge: edge, arrowX: arrowX)
        content
            .padding(edge == .top ? .top : edge == .leading ? .leading : .bottom, ChromiumAnchoredPlacement.arrowHeight)
            .background(ZStack {
                if let theme { ChromiumWorkspaceBackground(theme: theme); ChromiumThemeScrim(theme: theme) }
                else { Color(white: scheme == .dark ? ChromiumWindowMetrics.commandBarDark : ChromiumWindowMetrics.commandBarLight) }
            })
            .clipShape(shape)
            .overlay(shape.stroke(Color.primary.opacity(scheme == .dark ? 0.18 : 0.12), lineWidth: 0.5).allowsHitTesting(false))
            .environment(\.colorScheme, scheme)
    }
}

/// Records the NSView the panel hangs from (the button's background), so the panel can find its window and screen rect.
struct ChromiumPanelAnchor: NSViewRepresentable {
    let panel: ChromiumAnchoredPanel
    final class AnchorView: NSView {
        weak var owner: ChromiumAnchoredPanel?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); if window == nil { owner?.close() } }
    }
    func makeNSView(context: Context) -> AnchorView { let view = AnchorView(); view.owner = panel; panel.anchor = view; return view }
    func updateNSView(_ view: AnchorView, context: Context) { view.owner = panel; panel.anchor = view }
    static func dismantleNSView(_ view: AnchorView, coordinator: ()) { view.owner?.close() }
}

/// A small borderless child panel under (or above) a sidebar button, in place of SwiftUI's `.popover`. It takes the first
/// click (no click is spent making it key), draws the Space's theme with a matching arrow, and closes on a click elsewhere,
/// Escape, the app going to the background, or its window closing. Flare's own window does not lose its frame meanwhile.
@MainActor
final class ChromiumAnchoredPanel: ObservableObject {
    @Published private(set) var isOpen = false
    weak var anchor: NSView?
    private var panel: NSPanel?
    /// Escape goes here first: true means it was used (a card collapsing its designer) and the panel stays open.
    var escape: (() -> Bool)?
    private var monitors: [Any] = []
    private var observers: [NSObjectProtocol] = []

    /// Opens the panel, or closes it when it is open. `content` gets the closure that closes it.
    func toggle<Content: View>(edge: Edge, theme: WorkspaceTheme?, scheme: ColorScheme, @ViewBuilder content: @escaping (@escaping () -> Void) -> Content) {
        if isOpen { close(); return }
        guard let anchor, let parent = anchor.window else { return }
        let rect = parent.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        let visible = (parent.screen ?? NSScreen.main)?.visibleFrame ?? parent.frame
        let build: (CGFloat) -> AnyView = { [weak self] arrowX in
            AnyView(ChromiumPanelSurface(theme: theme, scheme: scheme, edge: edge, arrowX: arrowX, content: content { self?.close() }).fixedSize())
        }
        let host = ChromiumFirstMouseHostingView(rootView: build(ChromiumAnchoredPlacement.radius + ChromiumAnchoredPlacement.arrowHalfWidth))
        let size = host.fittingSize
        let place = ChromiumAnchoredPlacement.place(anchor: rect, size: size, edge: edge, visible: visible)
        host.rootView = build(place.arrowX)
        let window = ChromiumThemePickerPanel(contentRect: place.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
        window.contentView = host
        window.setFrame(place.frame, display: false)
        parent.addChildWindow(window, ordered: .above)
        panel = window
        isOpen = true
        let byPointer = Self.opensFromPointer(NSApp.currentEvent?.type)
        window.makeKeyAndOrderFront(nil)
        // A click opens the panel with no button focused (SwiftUI would focus the first one and draw its keyboard ring); a
        // keyboard-opened panel keeps the first button focused. SwiftUI assigns focus after layout, so the clear repeats once.
        if byPointer {
            window.makeFirstResponder(nil)
            DispatchQueue.main.async { [weak window] in window?.makeFirstResponder(nil) }
        }
        watch(parent: parent, window: window)
    }

    /// True when the event that opened the panel was a mouse or trackpad press, not the keyboard (nil: none known, so keyboard).
    static func opensFromPointer(_ type: NSEvent.EventType?) -> Bool {
        switch type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp: return true
        default: return false
        }
    }

    func close() {
        guard let window = panel else { return }
        panel = nil
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        monitors = []; observers = []
        escape = nil
        let parent = window.parent
        parent?.removeChildWindow(window)
        window.orderOut(nil)
        window.contentView = nil
        if isOpen { isOpen = false }
        if let parent, parent.isVisible, NSApp.isActive, NSApp.keyWindow == nil || NSApp.keyWindow === window { parent.makeKey() }
    }

    private func watch(parent: NSWindow, window: NSWindow) {
        // A click outside closes the panel and still does what it does. Menus opened from the panel (their own windows,
        // at menu level) and the button that toggles the panel are left alone.
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown], handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? event }
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown], handler: { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }) { monitors.append(monitor) }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        })
        for name in [NSWindow.willCloseNotification, NSWindow.willMiniaturizeNotification, NSWindow.willEnterFullScreenNotification] {
            observers.append(center.addObserver(forName: name, object: parent, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.close() } })
        }
    }

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard let window = panel else { return event }
        if event.type == .keyDown {
            guard event.keyCode == 53, window.isKeyWindow else { return event }
            if escape?() != true { close() }
            return nil
        }
        if let target = event.window, target === window || target.level.rawValue >= NSWindow.Level.popUpMenu.rawValue { return event }
        if let anchor, event.window === anchor.window, anchor.bounds.contains(anchor.convert(event.locationInWindow, from: nil)) { return event }
        close()
        return event
    }
}

// MARK: Button and panel

/// The slider button. A click opens Page Tools under it (above it when `edge` is `.bottom`); the label is the caller's.
struct ChromiumPageToolsMenu<MenuLabel: View>: View {
    @ObservedObject var model: ChromiumSidebarModel
    var edge: Edge = .top
    /// The button's width. The label takes the click over all of it: a plain button's click area is its label's drawn pixels, and a
    /// hover plate or frame added outside only draws, so a click on the plate away from the glyph used to do nothing.
    var width: CGFloat? = nil
    @ViewBuilder var label: () -> MenuLabel
    @StateObject private var panel = ChromiumAnchoredPanel()
    /// The scheme the sidebar resolved for the Space's theme; the panel draws in the same one.
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button {
            panel.toggle(edge: edge, theme: model.chromeTheme, scheme: scheme) { close in ChromiumPageToolsPopover(model: model, close: close) }
        } label: { label().frame(width: width).contentShape(Rectangle()) }
            .buttonStyle(.plain)
            .background(ChromiumAnchorReader(model: model, key: ChromiumPageToolsPopover.anchorKey))
            .background(ChromiumPanelAnchor(panel: panel))
            .accessibilityAddTraits(panel.isOpen ? .isSelected : [])
    }
}

struct ChromiumPageToolsPopover: View {
    static let anchorKey = "\u{0}pageTools"
    @ObservedObject var model: ChromiumSidebarModel
    let close: () -> Void

    private var context: ChromiumPageToolsContext { ChromiumPageToolsContext(snapshot: model.snapshot) }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ChromiumPageToolsActions(context: context, run: run)
            ChromiumPageToolsExtensions(model: model, run: run, press: press)
            ChromiumPageToolsSettings(rows: ChromiumPageToolsRows.rows(context, permissions: ChromiumPageToolsPermissions(snapshot: model.snapshot),
                                                                       developerToolsOpen: model.snapshot.developerToolsOpen == true), run: run)
            ChromiumPageToolsFooter(context: context, run: run)
        }
        .padding(12)
        .frame(width: ChromiumPageToolsLayout.width)
        .accessibilityElement(children: .contain).accessibilityLabel("Page Tools")
    }

    private func run(_ request: ChromiumPageToolsRequest) {
        close()
        model.send(request.operation, command: request.command, name: request.name)
    }

    /// Runs an extension's action. One that has no button in the sidebar is anchored to the Page Tools button.
    private func press(_ id: String) {
        close()
        if model.pressExtension(id) { return }
        guard let frame = model.anchors[Self.anchorKey] else { return }
        model.anchors[id] = frame
        model.pressExtension(id)
        model.anchors[id] = nil
    }
}

// MARK: Parts

/// A square tile's surface. It is the control's label, so the whole tile takes the click (a surface added outside a plain
/// button or a menu only draws; the click area stays the glyph).
struct ChromiumToolTile<Label: View>: View {
    var height: CGFloat
    var enabled = true
    let label: Label
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        label
            .frame(maxWidth: .infinity).frame(height: height)
            .background(shape.fill(Color.primary.opacity(hover.on && enabled ? (scheme == .dark ? 0.2 : 0.14) : (scheme == .dark ? 0.12 : 0.08))))
            .contentShape(shape)
            .opacity(enabled ? 1 : 0.4)
            .onHover { hover.on = $0 }
            .animation(FlareMotion.hover(reduced), value: hover.on)
    }
}

private struct ChromiumPageToolsActions: View {
    let context: ChromiumPageToolsContext
    let run: (ChromiumPageToolsRequest) -> Void
    private func glyph(_ symbol: String) -> some View { Image(systemName: symbol).font(.system(size: 17, weight: .regular)).foregroundStyle(Color.primary.opacity(0.9)) }
    private func tile(_ symbol: String, enabled: Bool = true) -> some View { ChromiumToolTile(height: 48, enabled: enabled, label: glyph(symbol)) }
    var body: some View {
        let captures = ChromiumPageToolsLayout.captureEntries(context)
        HStack(spacing: 8) {
            if let url = context.webURL {
                ShareLink(item: url) { tile("square.and.arrow.up") }
                    .buttonStyle(.plain).flareFocusRing(radius: 10).help("Share this page").accessibilityLabel("Share")
            } else {
                tile("square.and.arrow.up", enabled: false).help("Share (open a web page first)").accessibilityLabel("Share, unavailable")
            }
            Button { run(.op(.showBoostEditor)) } label: { tile("wand.and.stars", enabled: context.stylesSite) }
                .buttonStyle(.plain).disabled(!context.stylesSite).flareFocusRing(radius: 10)
                .help(context.stylesSite ? "Style this site" : "Site Style (open a web page first)")
                .accessibilityLabel(context.stylesSite ? "Site Style" : "Site Style, unavailable")
            Menu {
                ForEach(captures) { entry in Button(entry.title) { run(entry.request) } }
            } label: { tile("camera", enabled: !captures.isEmpty) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).disabled(captures.isEmpty)
                .flareFocusRing(radius: 10).help("Capture").accessibilityLabel("Capture")
            Button { run(.command(.find)) } label: { tile("text.magnifyingglass") }
                .buttonStyle(.plain).flareFocusRing(radius: 10).help("Find in page").accessibilityLabel("Find in Page")
        }
    }
}

private struct ChromiumPageToolsHeading: View {
    let title: String
    var body: some View { Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.85)).accessibilityAddTraits(.isHeader) }
}

private struct ChromiumPageToolsExtensions: View {
    @ObservedObject var model: ChromiumSidebarModel
    let run: (ChromiumPageToolsRequest) -> Void
    let press: (String) -> Void
    var body: some View {
        // The same snapshot list the sidebar's extension buttons show (Chromium's toolbar model for the selected page).
        let ordered = ChromiumPageToolsRows.extensionOrder(model.snapshot.extensions ?? [])
        VStack(alignment: .leading, spacing: 8) {
            ChromiumPageToolsHeading(title: "Extensions")
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: ChromiumPageToolsLayout.columns), spacing: 8) {
                ForEach(ordered) { item in
                    Button { press(item.id) } label: { ChromiumToolTile(height: 42, enabled: item.enabled, label: ChromiumExtensionIcon(item: item).scaleEffect(1.15)) }
                        .buttonStyle(.plain).disabled(!item.enabled).flareFocusRing(radius: 10)
                        .help(item.title.isEmpty ? item.name : item.title).accessibilityLabel(item.title.isEmpty ? item.name : item.title)
                }
                Button { run(.command(.webStore)) } label: { ChromiumToolTile(height: 42, label: Image(systemName: "plus").font(.system(size: 15, weight: .medium))) }
                    .buttonStyle(.plain).flareFocusRing(radius: 10)
                    .help("Add extensions from the Chrome Web Store").accessibilityLabel("Add extensions")
            }
        }
    }
}

private struct ChromiumPageToolsSettings: View {
    let rows: [ChromiumPageToolsRow]
    let run: (ChromiumPageToolsRequest) -> Void
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ChromiumPageToolsHeading(title: "Settings")
            ForEach(rows) { row in ChromiumPageToolsSettingRow(row: row) { run(row.request) } }
        }
    }
}

private struct ChromiumPageToolsSettingRow: View {
    let row: ChromiumPageToolsRow
    let action: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: row.symbol).font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(scheme == .dark ? Color.black.opacity(0.8) : Color.white)
                    .frame(width: 30, height: 30)
                    .background(Circle().fill(Color.primary.opacity(0.8)))
                VStack(alignment: .leading, spacing: 0) {
                    Text(row.title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Text(row.state).font(.system(size: 12)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 4).frame(height: 38)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.08 : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain).flareFocusRing(radius: 8)
        .onHover { hover.on = $0 }
        .accessibilityLabel("\(row.title), \(row.state)")
        .accessibilityHint(row.request.operation == .showSiteSettings ? "Opens Site Settings" : "Opens Developer Tools")
    }
}

private struct ChromiumPageToolsFooter: View {
    let context: ChromiumPageToolsContext
    let run: (ChromiumPageToolsRequest) -> Void
    var body: some View {
        VStack(spacing: 8) {
            Rectangle().fill(Color.primary.opacity(0.14)).frame(height: 0.5).accessibilityHidden(true)
            HStack {
                if let chip = ChromiumPageToolsChip.chip(url: context.url) {
                    Button { run(.op(.showSiteSettings)) } label: {
                        Label(chip.title, systemImage: chip.symbol).font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(chip.warns ? PanelColor.warning : Color.primary.opacity(0.9))
                            .padding(.horizontal, 10).frame(height: 32)
                            .modifier(ChromiumFooterWash(shape: .rounded))
                    }
                    .buttonStyle(.plain).flareFocusRing(radius: 9).help(chip.detail).accessibilityLabel("Connection: \(chip.title)")
                    .accessibilityHint("Opens Site Settings")
                }
                Spacer(minLength: 0)
                ChromiumPageToolsOverflow(context: context, run: run)
            }
        }
    }
}

/// The footer controls' wash, drawn inside their labels so the whole wash is the click target.
private struct ChromiumFooterWash: ViewModifier {
    enum Shape { case rounded, circle }
    let shape: Shape
    @StateObject private var hover = Flag()
    func body(content: Content) -> some View {
        content
            .background(Group {
                if shape == .circle { Circle().fill(Color.primary.opacity(hover.on ? 0.14 : 0.08)) }
                else { RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.18 : 0.12)) }
            })
            .contentShape(Rectangle()).onHover { hover.on = $0 }
    }
}

/// The "..." button and its compact menu.
private struct ChromiumPageToolsOverflow: View {
    let context: ChromiumPageToolsContext
    let run: (ChromiumPageToolsRequest) -> Void
    var body: some View {
        let groups = ChromiumPageToolsLayout.overflow(context)
        Menu {
            ForEach(Array(groups.enumerated()), id: \.offset) { index, group in
                if index > 0 { Divider() }
                ForEach(group) { node in ChromiumPageToolsNodeView(node: node, run: run) }
            }
        } label: {
            Image(systemName: "ellipsis").font(.system(size: 14, weight: .semibold)).frame(width: 32, height: 32)
                .modifier(ChromiumFooterWash(shape: .circle))
        }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .flareFocusRing(radius: 16).help("More page tools").accessibilityLabel("More page tools")
    }
}

private struct ChromiumPageToolsNodeView: View {
    let node: ChromiumPageToolsNode
    let run: (ChromiumPageToolsRequest) -> Void
    var body: some View {
        switch node {
        case .item(let entry):
            Button { run(entry.request) } label: { Label(entry.title, systemImage: entry.symbol) }.disabled(!entry.enabled)
        case .submenu(let title, let symbol, let nodes):
            Menu {
                ForEach(nodes) { child in ChromiumPageToolsNodeView(node: child, run: run) }
            } label: { Label(title, systemImage: symbol) }
        }
    }
}
