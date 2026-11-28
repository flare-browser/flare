import AppKit
import SwiftUI

// The slim top strip. Its own hosting view covers the window above the sidebar's view (NativeShell.mm) and
// takes clicks only inside the strip. It reads the same snapshot as the sidebar through its own ChromiumSidebarModel and
// sends actions through the same native callback. Rules: TopStripLayout.swift. No @State; macOS 13.

@MainActor
final class ChromiumTopStripModel: ObservableObject {
    let page: ChromiumSidebarModel
    @Published var sidebar: Double? = nil
    @Published var fullScreen = false
    @Published var covered = false
    @Published var revealed = false
    @Published var top: CGFloat = 0
    @Published var nodes: [ChromiumStripPanes.Node] = []
    /// Hosts whose Developer Mode bar the person closed (this run).
    @Published var dismissedHosts: Set<String> = []
    private var hide: Task<Void, Never>?

    init(page: ChromiumSidebarModel) { self.page = page }

    var layout: ChromiumSidebarLayout? { page.snapshot.workspaceLayout }
    /// The saved split holding the selected page, when it is a split of two or more.
    var activeGroup: [UUID]? {
        guard let layout, let selected = layout.workspace.selectedID else { return nil }
        return layout.splitGroups.first { $0.count >= 2 && $0.contains(selected) }
    }
    /// Full-screen toolbar setting: nil (not sent) is the default, the strip stays.
    var autoHide: Bool { layout?.fullScreenStripAutoHides ?? false }
    var mode: ChromiumTopStripMode {
        ChromiumTopStripRule.mode(fullScreen: fullScreen, sidebar: sidebar, toolbarVisible: layout?.toolbarVisible ?? true,
                                  splitActive: activeGroup != nil, covered: covered, autoHide: autoHide)
    }
    /// What the page keeps clear of the strip's chrome; independent of the Create a Space cover.
    var pageInsets: (top: CGFloat, side: CGFloat)? {
        ChromiumTopStripRule.pageInsets(fullScreen: fullScreen, sidebar: sidebar, autoHide: autoHide, top: top)
    }
    /// The panes along the top, or none when no split is showing.
    var panes: [ChromiumStripPane] {
        guard let group = activeGroup else { return [] }
        let live = Set(page.snapshot.pages.map(\.id))
        let tree = ChromiumStripPanes.top(nodes: nodes)
        if !tree.isEmpty && tree.allSatisfy({ live.contains($0.page) }) { return tree }
        return ChromiumStripPanes.fallback(group: group, pages: page.snapshot.pages)
    }
    func frame(size: CGSize) -> CGRect? {
        ChromiumTopStripRule.frame(mode: mode, size: size, sidebar: sidebar ?? 0, top: top)
    }
    /// Where the strip takes clicks now: always in `overBar` and `overPage`, only while revealed in `reveal`.
    func activeFrame(size: CGSize) -> CGRect? {
        mode == .reveal && !revealed ? nil : frame(size: size)
    }

    func pointer(_ point: CGPoint) {
        // A persistent strip spans the window top at all times; the sidebar's peek card floats below it (peekCardTop).
        if mode.persistent { return }
        if ChromiumTopStripRule.wantsReveal(point, shown: revealed, top: top) {
            hide?.cancel(); hide = nil
            if !revealed { revealed = true }
            return
        }
        guard revealed, hide == nil else { return }
        hide = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: ChromiumTopStripRule.hideDelayNanoseconds)
            guard !Task.isCancelled, let self else { return }
            self.hide = nil
            self.revealed = false
        }
    }
    func endReveal() { hide?.cancel(); hide = nil; if revealed { revealed = false } }

    /// A pane's address: that pane is selected and the command bar opens with its address (NativeShell, "stripAddress").
    func openAddress(_ target: ChromiumSidebarSnapshot.Page?) {
        struct Request: Encodable { let operation = "stripAddress"; let id: Int; let name: String }
        let seed = ChromiumAddressDisplay.paletteSeed(url: target?.url)
        guard let bytes = try? JSONEncoder().encode(Request(id: target?.id ?? 0, name: seed)), let text = String(data: bytes, encoding: .utf8) else { return }
        text.withCString { page.action($0, Unmanaged.passUnretained(page.context).toOpaque()) }
    }
}

struct ChromiumTopStripRoot: View {
    @ObservedObject var strip: ChromiumTopStripModel
    @ObservedObject var model: ChromiumSidebarModel
    var body: some View {
        GeometryReader { geometry in
            let shown = strip.mode == .overBar || strip.mode == .overPage || strip.mode.persistent || (strip.mode == .reveal && strip.revealed)
            ZStack(alignment: .topLeading) {
                if shown, let rect = strip.frame(size: geometry.size) {
                    ChromiumTopStripFrame(strip: strip, model: model, size: geometry.size, rect: rect)
                        .transition(ChromiumTopStripMotion.transition(strip.mode))
                }
                if let rect = strip.developerFrame(size: geometry.size) {
                    ChromiumDeveloperModeBar(strip: strip, model: model, size: geometry.size, rect: rect).transition(.opacity)
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
            .animation(ChromiumTopStripMotion.animation, value: shown)
        }
        .chromiumThemeContrast(model.chromeTheme)
        .ignoresSafeArea()
    }
}

/// Reveal slides down with a soft spring; with Reduce Motion it only fades, quickly.
enum ChromiumTopStripMotion {
    static var animation: Animation {
        ChromiumWindowMetrics.reduceMotion ? .easeOut(duration: 0.12) : .spring(response: 0.3, dampingFraction: 0.88)
    }
    static func transition(_ mode: ChromiumTopStripMode) -> AnyTransition {
        ChromiumWindowMetrics.reduceMotion || mode != .reveal ? .opacity : .move(edge: .top).combined(with: .opacity)
    }
}

/// The window with the page cut out (even-odd fill).
private struct ChromiumPageSurround: Shape {
    let page: CGRect
    let radius: CGFloat
    func path(in rect: CGRect) -> Path {
        var path = Path(rect)
        path.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: page))
        return path
    }
}

/// The theme surface (drawn window-sized, as the sidebar's view draws it, so it lines up) cut to the strip, then the bar.
private struct ChromiumTopStripFrame: View {
    @ObservedObject var strip: ChromiumTopStripModel
    @ObservedObject var model: ChromiumSidebarModel
    let size: CGSize
    let rect: CGRect
    /// The strip alone, or (a persistent strip) the Space's chrome around the page: the window minus the page's rect, whose
    /// corners are rounded in a normal window. Chromium's page itself is laid out to that rect (ViewsHost.mm).
    @ViewBuilder private var surround: some View {
        if let page = ChromiumTopStripRule.pageRect(mode: strip.mode, size: size, top: strip.top) {
            ChromiumPageSurround(page: page, radius: ChromiumTopStripRule.pageRadius(mode: strip.mode))
                .fill(style: FillStyle(eoFill: true))
        } else {
            Rectangle().frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
        }
    }
    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                ChromiumWorkspaceBackground(theme: model.chromeTheme).id(model.themeRevision)
                ChromiumThemeScrim(theme: model.chromeTheme)
            }
            .frame(width: size.width, height: size.height)
            .mask(surround.frame(width: size.width, height: size.height, alignment: .topLeading))
            .allowsHitTesting(false).accessibilityHidden(true)
            ChromiumTopStripBar(strip: strip, model: model, width: rect.width)
                .frame(width: rect.width, height: ChromiumTopStripRule.height)
                .offset(x: rect.minX, y: rect.maxY - ChromiumTopStripRule.height)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

private struct ChromiumTopStripBar: View {
    @ObservedObject var strip: ChromiumTopStripModel
    @ObservedObject var model: ChromiumSidebarModel
    let width: CGFloat
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var selected: ChromiumSidebarSnapshot.Page? { model.snapshot.pages.first { $0.id == model.snapshot.selected } }
    var body: some View {
        let toggle = strip.mode.showsToggle
        ZStack(alignment: .topLeading) {
            ChromiumTopStripDragArea()
            if strip.mode != .overPage {
                HStack(spacing: ChromiumTopStripRule.spacing) {
                    ChromiumTopStripNavigation(model: model, showsToggle: toggle, page: selected)
                    Spacer(minLength: 0)
                    ChromiumTopStripTools(model: model)
                }
                .padding(.leading, ChromiumTopStripRule.leadingStart(mode: strip.mode)).padding(.trailing, ChromiumTopStripRule.padding)
                .frame(width: width, height: ChromiumTopStripRule.height)
            }
            ChromiumTopStripAddresses(strip: strip, model: model, width: width)
        }
        .frame(width: width, height: ChromiumTopStripRule.height, alignment: .topLeading)
        .overlay(alignment: .bottom) {
            ZStack {
                Rectangle().fill(Color.primary.opacity(FlareChrome.divider(scheme) * 0.6)).frame(height: 0.5)
                if selected?.loading == true { ChromiumLoadingLine().transition(.opacity) }
            }.animation(FlareChrome.disclosure(reduced), value: selected?.loading == true)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(strip.mode == .overPage ? "Split pane addresses" : strip.panes.isEmpty ? "Page toolbar" : "Page toolbar, one address per split pane")
    }
}

private struct ChromiumTopStripNavigation: View {
    @ObservedObject var model: ChromiumSidebarModel
    let showsToggle: Bool
    let page: ChromiumSidebarSnapshot.Page?
    var body: some View {
        HStack(spacing: ChromiumTopStripRule.spacing) {
            if showsToggle { IconButton(symbol: "sidebar.left", help: "Show Sidebar") { model.send(.toggle) }.flareFocusRing(radius: FlareChrome.Radius.control) }
            Group {
                IconButton(symbol: "arrow.left", help: "Back", enabled: page?.canGoBack != false) { model.send(.command, command: .back) }.flareFocusRing(radius: FlareChrome.Radius.control)
                IconButton(symbol: "arrow.right", help: "Forward", enabled: page?.canGoForward != false) { model.send(.command, command: .forward) }.flareFocusRing(radius: FlareChrome.Radius.control)
                if page?.loading == true {
                    IconButton(symbol: "xmark", help: "Stop") { model.send(.command, command: .stop) }.flareFocusRing(radius: FlareChrome.Radius.control)
                } else {
                    IconButton(symbol: "arrow.clockwise", help: "Reload") { model.send(.command, command: .reload) }.flareFocusRing(radius: FlareChrome.Radius.control)
                }
            }
        }
    }
}

private struct ChromiumTopStripTools: View {
    @ObservedObject var model: ChromiumSidebarModel
    var body: some View {
        HStack(spacing: ChromiumTopStripRule.spacing) {
            ChromiumPageToolsMenu(model: model, width: ChromiumTopStripRule.button) {
                Image(systemName: "slider.horizontal.3").font(.system(size: 13)).frame(height: 28)
            }.modifier(ChromiumBarHover()).help("Page Tools").accessibilityLabel("Page Tools")
            IconButton(symbol: "rectangle.split.2x1", help: "New Split") { model.send(.newSplit) }.flareFocusRing(radius: FlareChrome.Radius.control)
        }
    }
}

/// One centred address, or one per split pane placed over its pane.
private struct ChromiumTopStripAddresses: View {
    @ObservedObject var strip: ChromiumTopStripModel
    @ObservedObject var model: ChromiumSidebarModel
    let width: CGFloat
    var body: some View {
        let panes = strip.panes
        let list = panes.isEmpty ? [ChromiumStripPane(page: model.snapshot.selected, start: 0, width: 1)] : panes
        let clear = ChromiumTopStripRule.clearance(mode: strip.mode)
        let slots = ChromiumStripPanes.slots(list, width: width, leading: clear.leading, trailing: clear.trailing)
        ZStack(alignment: .topLeading) {
            ForEach(slots, id: \.page) { slot in
                ChromiumTopStripAddress(strip: strip, model: model, pageID: slot.page, split: !panes.isEmpty, width: slot.width)
                    .frame(width: slot.width, height: ChromiumWindowMetrics.addressPillHeight)
                    .offset(x: slot.x, y: (ChromiumTopStripRule.height - ChromiumWindowMetrics.addressPillHeight) / 2)
            }
        }
        .frame(width: width, height: ChromiumTopStripRule.height, alignment: .topLeading)
    }
}

/// A trailing-edge fade for a narrow split pane's text: opaque to the leading text, clear at the end.
private struct ChromiumTopStripFade: View {
    let on: Bool
    var body: some View {
        if on {
            HStack(spacing: 0) {
                Rectangle()
                LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: ChromiumTopStripRule.fadeLength)
            }
        } else {
            Rectangle()
        }
    }
}

private struct ChromiumTopStripAddress: View {
    @ObservedObject var strip: ChromiumTopStripModel
    @ObservedObject var model: ChromiumSidebarModel
    let pageID: Int
    let split: Bool
    var width: CGFloat = .infinity
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let fade = ChromiumTopStripRule.fadesTrailing(split: split, width: width)
        let page = model.snapshot.pages.first { $0.id == pageID }
        let focused = pageID == model.snapshot.selected
        let text = page.flatMap { ChromiumAddressDisplay.text(url: $0.url, title: $0.title, host: $0.displayHost) }
        let security = ChromiumAddressSecurity(page?.url)
        let shape = RoundedRectangle(cornerRadius: FlareChrome.Radius.control, style: .continuous)
        let star = ChromiumAddressStar.state(record: page?.record, canSave: page?.canSave ?? false,
                                             isFavorite: page?.record.map { record in model.snapshot.workspaceLayout?.workspace.favorites.contains { $0.id == record } ?? false } ?? false,
                                             isPrivate: model.snapshot.isPrivate, newPage: text == nil, width: width)
        let crumbs = ChromiumAddressCrumbs.parse(url: page?.url)
        ZStack(alignment: .trailing) {
            Button { strip.openAddress(page) } label: {
                HStack(spacing: 6) {
                    Image(systemName: ChromiumTopStripRule.symbol(security, empty: text == nil))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(security == .insecure ? Color.orange : Color.secondary)
                        .accessibilityHidden(true)
                    if let crumbs {
                        breadcrumb(crumbs, muted: split && !focused, fade: fade, budget: ChromiumAddressStar.budget(width: width, star: star != .hidden))
                    } else {
                        label(text: text, muted: text == nil || (split && !focused), fade: fade)
                    }
                }
                .padding(.leading, 10).padding(.trailing, star == .hidden ? 10 : 10 + ChromiumAddressStar.size)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(shape.fill(Color.primary.opacity(fill(focused: focused))))
                .contentShape(Rectangle())
            }
            .buttonStyle(FlarePressStyle()).flareFocusRing(radius: FlareChrome.Radius.control)
            .onHover { hover.on = $0 }
            .animation(FlareMotion.hover(reduced), value: hover.on)
            .help(crumbs?.spoken ?? text ?? ChromiumAddressDisplay.placeholder)
            .accessibilityLabel("Address: \(crumbs?.spoken ?? text ?? "no page")\(split && focused ? ", focused pane" : "")")
            .accessibilityHint(split ? "Selects this pane and opens the command bar" : "Opens the command bar to search or enter an address")
            if star != .hidden, let record = page?.record {
                Button { model.send(star == .remove ? .unfavoritePage : .favoritePage, record: record) } label: {
                    Image(systemName: star.symbol).font(.system(size: 12, weight: .regular))
                        .foregroundStyle(star == .remove ? Color.accentColor : Color.secondary)
                        .frame(width: ChromiumAddressStar.size, height: ChromiumAddressStar.size).contentShape(Rectangle())
                }
                .buttonStyle(FlarePressStyle()).flareFocusRing(radius: FlareChrome.Radius.control)
                .disabled(!star.enabled).padding(.trailing, 4)
                .help(star.label).accessibilityLabel(star.label)
            }
        }
    }
    /// The address as host / path segments, separators muted. A narrow split pane keeps its leading text and fades at the end;
    /// otherwise middle segments collapse to an ellipsis to fit (`ChromiumAddressCrumbs.parts`).
    private func breadcrumb(_ crumbs: ChromiumAddressCrumbs, muted: Bool, fade: Bool, budget: Int) -> some View {
        let ink: Color = muted ? .secondary : .primary
        var text = Text("")
        for part in crumbs.parts(budget: budget, fade: fade) {
            switch part {
            case .host(let host): text = text + Text(host).font(.system(size: 13, weight: .medium)).foregroundColor(ink)
            case .segment(let segment):
                text = text + Text(" / ").font(.system(size: 13)).foregroundColor(Color.secondary.opacity(0.7))
                    + Text(segment).font(.system(size: 13)).foregroundColor(Color.secondary)
            case .ellipsis: text = text + Text(" / …").font(.system(size: 13)).foregroundColor(Color.secondary.opacity(0.7))
            }
        }
        return text.lineLimit(1).truncationMode(fade ? .tail : .middle)
            .fixedSize(horizontal: fade, vertical: false)
            .frame(maxWidth: fade ? .infinity : nil, alignment: .leading)
            .mask(ChromiumTopStripFade(on: fade))
    }
    /// The address text: middle-truncated normally; in a narrow split pane it keeps its leading text and fades at the trailing edge.
    private func label(text: String?, muted: Bool, fade: Bool) -> some View {
        let font: Font = .system(size: 13, weight: text == nil ? .regular : .medium)
        let ink: Color = muted ? .secondary : .primary
        return Text(text ?? ChromiumAddressDisplay.placeholder)
            .font(font).foregroundStyle(ink)
            .lineLimit(1).truncationMode(fade ? .tail : .middle)
            .fixedSize(horizontal: fade, vertical: false)
            .frame(maxWidth: fade ? .infinity : nil, alignment: .leading)
            .mask(ChromiumTopStripFade(on: fade))
    }
    /// The focused pane of a split keeps a faint well so it reads as the one the arrows act on.
    private func fill(focused: Bool) -> Double {
        let dark = scheme == .dark
        if hover.on { return dark ? 0.10 : 0.07 }
        return split && focused ? (dark ? 0.07 : 0.05) : 0
    }
}

/// Empty parts of the strip move the window, as the page bar's do (a no-op in full screen).
private final class ChromiumTopStripDragNSView: NSView {
    override var mouseDownCanMoveWindow: Bool { true }
    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 { window?.performZoom(nil) } else { window?.flareDrag(with: event) }
    }
}
private struct ChromiumTopStripDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { ChromiumTopStripDragNSView() }
    func updateNSView(_ view: NSView, context: Context) {}
}

final class ChromiumTopStripHost: PanelHostingView<ChromiumTopStripRoot> {
    let strip: ChromiumTopStripModel
    private var monitor: Any?
    /// A snapshot that changed nothing the hidden strip draws (another tab's title or loading state, a new tab's row): kept
    /// here instead of published, since publishing re-ran the strip's views on every page event (about a tenth of the main
    /// thread while tabs open). Published before anything else reads the strip.
    private var pending: ChromiumSidebarSnapshot?
    func flush() { if let pending { self.pending = nil; if strip.page.snapshot != pending { strip.page.snapshot = pending } } }
    func receive(_ snapshot: ChromiumSidebarSnapshot) {
        if strip.mode == .hidden, ChromiumTopStripRule.stripView(of: snapshot) == ChromiumTopStripRule.stripView(of: strip.page.snapshot) {
            pending = snapshot; return
        }
        pending = nil
        if strip.page.snapshot != snapshot { strip.page.snapshot = snapshot }
    }
    init(context: AnyObject, action: @escaping FlareSidebarAction) {
        strip = ChromiumTopStripModel(page: ChromiumSidebarModel(context: context, action: action))
        super.init(rootView: ChromiumTopStripRoot(strip: strip, model: strip.page))
        identifier = NSUserInterfaceItemIdentifier("flare-top-strip")
    }
    /// Only the strip takes clicks; everything else falls through to the sidebar's view and the page.
    override func hitTest(_ point: NSPoint) -> NSView? {
        // No flush: the mode and the Developer Mode bar's frame come from the strip view, which a held snapshot shares.
        takesClick(atSuperviewPoint: point) ? super.hitTest(point) : nil
    }
    /// Whether a point (in the superview's coordinates) is on the strip's bar or Developer Mode bar.
    func takesClick(atSuperviewPoint point: NSPoint) -> Bool {
        let local = convert(point, from: superview)
        let y = isFlipped ? local.y : bounds.height - local.y
        let spot = CGPoint(x: local.x, y: y)
        return strip.activeFrame(size: bounds.size)?.contains(spot) == true || strip.developerFrame(size: bounds.size)?.contains(spot) == true
    }
    func apply(sidebar: Double, fullScreen: Bool, covered: Bool) {
        // Called after every snapshot (NativeShell applyPageChrome): a held snapshot is published only when the window's
        // state changes, which can change the mode and so what the strip draws.
        if strip.sidebar != sidebar || strip.fullScreen != fullScreen || strip.covered != covered { flush() }
        if strip.sidebar != sidebar { strip.sidebar = sidebar }
        if strip.page.windowFrame != sidebar { strip.page.windowFrame = sidebar }
        if strip.fullScreen != fullScreen { strip.fullScreen = fullScreen }
        if strip.covered != covered { strip.covered = covered }
        watchPointer(strip.mode.watchesPointer)
    }
    /// The band the strip keeps under the camera housing / sliding menu bar, from the window's place on its screen.
    func refreshTop() {
        guard let window, strip.mode.watchesPointer else { return }
        let top = strip.mode == .collapsed ? 0 : ChromiumTopStripRule.windowBand(window, menuBar: strip.mode == .docked ? 0 : (NSApp.mainMenu?.menuBarHeight ?? 24))
        if strip.top != top { strip.top = top }
    }
    /// The page's insets for the views host, refreshing the band first. nil while the sidebar shows.
    /// No flush: insets come from the mode and layout, which a held snapshot shares with the published one.
    func pageInsets() -> (top: CGFloat, side: CGFloat)? { refreshTop(); return strip.pageInsets }
    /// Where the standard buttons go: distance from the window's top to their centre line, and the first disc's left edge when
    /// the strip carries them (nil: the sidebar's placement, which CEF gave them). nil in full screen.
    func trafficLights(fullScreen: Bool) -> (center: CGFloat, originX: CGFloat?)? {
        guard let center = ChromiumTopStripRule.lightsCenter(mode: strip.mode, fullScreen: fullScreen) else { return nil }
        return (center, strip.mode == .collapsed ? ChromiumTopStripRule.lightsLeading : nil)
    }
    /// Mouse-moved events are watched only while the strip can be revealed, as the sidebar watches for its corner button.
    func watchPointer(_ on: Bool) {
        if !on {
            if let monitor { NSEvent.removeMonitor(monitor); self.monitor = nil }
            strip.endReveal(); return
        }
        guard monitor == nil, let window else { return }
        window.acceptsMouseMovedEvents = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.mouseMoved, .leftMouseDragged]) { [weak self] event in
            MainActor.assumeIsolated {
                guard let self, self.window != nil, event.window === self.window, self.strip.mode.watchesPointer else { return }
                self.refreshTop()
                let local = self.convert(event.locationInWindow, from: nil)
                self.strip.pointer(CGPoint(x: local.x, y: self.isFlipped ? local.y : self.bounds.height - local.y))
            }
            return event
        }
    }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { watchPointer(false) } else if strip.mode.watchesPointer { watchPointer(true) }
    }
    deinit { if let monitor { NSEvent.removeMonitor(monitor) } }
    @available(*, unavailable) required init(rootView: ChromiumTopStripRoot) { fatalError() }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
}

/// The extra field NativeShell adds to the sidebar snapshot for the strip: the engine's split tree for the selected page.
private struct ChromiumTopStripExtras: Decodable { var splitPanes: [ChromiumStripPanes.Node]? }

/// The returned NSView carries one retained reference for the AppKit caller; `context` is the sidebar's action box.
@_cdecl("FlareTopStripCreate")
public func flareTopStripCreate(_ context: UnsafeMutableRawPointer?, _ action: FlareSidebarAction?) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread, let context, let action else { return nil }
    let address = MainActor.assumeIsolated {
        let box = Unmanaged<AnyObject>.fromOpaque(context).takeUnretainedValue()
        return UInt(bitPattern: Unmanaged.passRetained(ChromiumTopStripHost(context: box, action: action)).toOpaque())
    }
    return UnsafeMutableRawPointer(bitPattern: address)
}

/// The same snapshot JSON as FlareSidebarUpdate, optionally with "splitPanes".
@_cdecl("FlareTopStripUpdate")
public func flareTopStripUpdate(_ view: UnsafeMutableRawPointer?, _ bytes: UnsafePointer<UInt8>?, _ count: Int) -> Bool {
    let started = DispatchTime.now().uptimeNanoseconds
    defer { FlarePerfCounters.add(.stripUpdate, DispatchTime.now().uptimeNanoseconds - started) }
    guard Thread.isMainThread, let view, let bytes, count > 0, count <= 4_194_304 else { return false }
    let data = Data(bytes: bytes, count: count)
    guard let snapshot = ChromiumSnapshotDecoding.decode(data) else { return false }
    // Split panes are sent only while the Space has a split.
    let nodes = data.range(of: Data("\"splitPanes\"".utf8)) == nil ? [] : (try? JSONDecoder().decode(ChromiumTopStripExtras.self, from: data))?.splitPanes ?? []
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumTopStripHost>.fromOpaque(view).takeUnretainedValue()
        if host.strip.nodes != nodes { host.strip.nodes = nodes }
        host.receive(snapshot)
        host.watchPointer(host.strip.mode.watchesPointer)
        return true
    }
}

/// The sidebar's drawn width (0 hidden), whether the window is in macOS full screen, and whether the Create a Space panel
/// covers the page.
@_cdecl("FlareTopStripSetWindow")
public func flareTopStripSetWindow(_ view: UnsafeMutableRawPointer?, _ sidebar: Double, _ fullScreen: Bool, _ covered: Bool) -> Bool {
    guard Thread.isMainThread, let view, sidebar.isFinite, sidebar >= 0, sidebar < 1000 else { return false }
    return MainActor.assumeIsolated {
        Unmanaged<ChromiumTopStripHost>.fromOpaque(view).takeUnretainedValue().apply(sidebar: sidebar, fullScreen: fullScreen, covered: covered)
        return true
    }
}

/// The page's insets while the sidebar is hidden (top band, then left/right/bottom), in points. False while the sidebar shows.
@_cdecl("FlareTopStripPageInsets")
public func flareTopStripPageInsets(_ view: UnsafeMutableRawPointer?, _ top: UnsafeMutablePointer<Double>?, _ side: UnsafeMutablePointer<Double>?) -> Bool {
    guard Thread.isMainThread, let view, let top, let side else { return false }
    return MainActor.assumeIsolated {
        guard let insets = Unmanaged<ChromiumTopStripHost>.fromOpaque(view).takeUnretainedValue().pageInsets() else { return false }
        top.pointee = Double(insets.top); side.pointee = Double(insets.side)
        return true
    }
}

/// The Developer Mode bar's height while it shows over the top of the page (the page is laid out below it), else 0.
@_cdecl("FlareTopStripDeveloperBar")
public func flareTopStripDeveloperBar(_ view: UnsafeMutableRawPointer?) -> Double {
    guard Thread.isMainThread, let view else { return 0 }
    return MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumTopStripHost>.fromOpaque(view).takeUnretainedValue()
        // No flush: the bar follows the selected page's address and the layout, which the strip view keeps current.
        return host.strip.developerFrame(size: host.bounds.size) == nil ? 0 : Double(DeveloperModeBarRule.height)
    }
}

/// Where the standard window buttons belong: `center` from the window's top, `originX` of the first (<0: keep the sidebar's
/// placement), `pitch` between them. False in full screen.
@_cdecl("FlareTopStripTrafficLights")
public func flareTopStripTrafficLights(_ view: UnsafeMutableRawPointer?, _ fullScreen: Bool, _ center: UnsafeMutablePointer<Double>?,
                                     _ originX: UnsafeMutablePointer<Double>?, _ pitch: UnsafeMutablePointer<Double>?) -> Bool {
    guard Thread.isMainThread, let view, let center, let originX, let pitch else { return false }
    return MainActor.assumeIsolated {
        guard let spot = Unmanaged<ChromiumTopStripHost>.fromOpaque(view).takeUnretainedValue().trafficLights(fullScreen: fullScreen) else { return false }
        center.pointee = Double(spot.center); originX.pointee = Double(spot.originX ?? -1); pitch.pointee = Double(ChromiumTopStripRule.lightPitch)
        return true
    }
}

/// Runtime checks: {"mode", "revealed", "top", "frame":[x,y,w,h] or null, "slots":[{page,x,width}]}. Free with free().
@_cdecl("FlareTopStripDescribe")
public func flareTopStripDescribe(_ view: UnsafeMutableRawPointer?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let view else { return nil }
    let state: [String: Any] = MainActor.assumeIsolated {
        let host = Unmanaged<ChromiumTopStripHost>.fromOpaque(view).takeUnretainedValue()
        host.flush()
        let strip = host.strip
        let frame = strip.frame(size: host.bounds.size)
        let width = frame?.width ?? 0
        let clear = ChromiumTopStripRule.clearance(mode: strip.mode)
        let slots = ChromiumStripPanes.slots(strip.panes, width: width, leading: clear.leading, trailing: clear.trailing)
        return ["mode": strip.mode.rawValue, "revealed": strip.revealed, "top": Double(strip.top),
                "frame": frame.map { [Double($0.minX), Double($0.minY), Double($0.width), Double($0.height)] } ?? NSNull(),
                "slots": slots.map { ["page": $0.page, "x": Double($0.x), "width": Double($0.width)] }]
    }
    guard let data = try? JSONSerialization.data(withJSONObject: state), let text = String(data: data, encoding: .utf8) else { return nil }
    return strdup(text)
}
