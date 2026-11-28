import AppKit
import Combine
import SwiftUI

/// Chromium presentation of a Space's theme: the compact picker, with the full designer one tap away in the same panel.
/// The parent supplies the inherited default and commits through `save`. The picker saves at commit points (the end of a
/// drag, a tap); the designer keeps edits in its draft until Save. Nothing here opens pages or tints web content.
@MainActor
enum ChromiumWorkspaceThemePanel {
    private static var panels: [UUID: ChromiumWorkspaceThemeWindow] = [:]

    /// One panel per Space. `save` returns false to keep the panel open with its error. Escape, a click outside the picker
    /// or closing `parent` dismisses it; whatever was committed stays saved.
    /// `preview`, when given, is told the theme being edited as it changes (a drag's values about 30 times a second, the
    /// last one always), so the window can draw it before anything is saved; `.clear` when the panel closes.
    @discardableResult
    static func show(workspace: Workspace, parent: NSWindow, inheritedTheme: WorkspaceTheme? = nil, monochromeActive: Bool = false,
                     save: @escaping (WorkspaceTheme?) -> Bool, preview: ((ChromiumThemePreviewChange) -> Void)? = nil) -> ChromiumWorkspaceThemeWindow {
        if let open = panels[workspace.id] { ChromiumPanelFocus.present(open.window); return open }
        let panel = ChromiumWorkspaceThemeWindow(workspace: workspace, parent: parent, inheritedTheme: inheritedTheme,
                                                 monochromeActive: monochromeActive, save: save, preview: preview)
        panels[workspace.id] = panel
        panel.place(over: parent)
        ChromiumPanelFocus.present(panel.window)
        return panel
    }

    static func didClose(_ panel: ChromiumWorkspaceThemeWindow) {
        if panels[panel.workspaceID] === panel { panels.removeValue(forKey: panel.workspaceID) }
    }

    static func closeAll() {
        for panel in Array(panels.values) { panel.window.close() }
    }
}

/// What the theme panel tells its window while it is open: draw this theme for the Space (nil: the app default), or go
/// back to what the Space has saved.
enum ChromiumThemePreviewChange: Equatable {
    case show(WorkspaceTheme?)
    case clear
}

/// Spaces live updates: at most one per `interval`, and a value that arrives too soon is delivered when the interval ends
/// (so the end of a drag always lands). `flush` delivers at once; after `stop` nothing is delivered.
@MainActor
final class ChromiumThemeLivePreview {
    let interval: TimeInterval
    private let deliver: (WorkspaceTheme?) -> Void
    /// Runs `body` after `delay` seconds; tests replace it to run deferred deliveries by hand.
    var schedule: (TimeInterval, @escaping @MainActor () -> Void) -> Void = { delay, body in
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { MainActor.assumeIsolated { body() } }
    }
    var now: () -> Date = Date.init
    private var last = Date.distantPast
    private var pending: WorkspaceTheme?? = nil
    private var scheduled = false
    private var stopped = false

    init(interval: TimeInterval = 1.0 / 30, deliver: @escaping (WorkspaceTheme?) -> Void) { self.interval = interval; self.deliver = deliver }

    func offer(_ theme: WorkspaceTheme?) {
        guard !stopped else { return }
        let time = now()
        let elapsed = time.timeIntervalSince(last)
        if elapsed >= interval, !scheduled { last = time; pending = nil; deliver(theme); return }
        pending = .some(theme)
        guard !scheduled else { return }
        scheduled = true
        schedule(max(0, interval - elapsed)) { [weak self] in self?.firePending() }
    }

    func flush(_ theme: WorkspaceTheme?) {
        guard !stopped else { return }
        pending = nil
        last = now()
        deliver(theme)
    }

    func stop() { stopped = true; pending = nil }

    private func firePending() {
        scheduled = false
        guard !stopped, let value = pending else { return }
        pending = nil
        last = now()
        deliver(value)
    }
}

/// A small floating panel that can take keys without activating the app, so it stays beside the page it is tinting.
final class ChromiumThemePickerPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class ChromiumWorkspaceThemeWindow: NSObject, NSWindowDelegate {
    let workspaceID: UUID
    let window: NSWindow
    let draft: WorkspaceThemeDraft
    private let workspace: Workspace
    private let inheritedTheme: WorkspaceTheme?
    private let monochromeActive: Bool
    private let save: (WorkspaceTheme?) -> Bool
    private var picker: ThemePickerDraft?
    /// What the Space holds after the last accepted save (nil: the app default); the picker restarts from it.
    private var lastCommitted: WorkspaceTheme?
    private var showsPicker = true
    /// "Use app default" as it was when the designer opened, restored when the designer is cancelled.
    private var inheritBeforeDesigner: Bool?
    private var observer: NSObjectProtocol?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private(set) var isClosed = false
    private let preview: ((ChromiumThemePreviewChange) -> Void)?
    private var live: ChromiumThemeLivePreview?
    private var designerWatch: AnyCancellable?
    private var designerChrome: AnyCancellable?

    init(workspace: Workspace, parent: NSWindow, inheritedTheme: WorkspaceTheme?, monochromeActive: Bool,
         save: @escaping (WorkspaceTheme?) -> Bool, preview: ((ChromiumThemePreviewChange) -> Void)? = nil) {
        workspaceID = workspace.id
        self.workspace = workspace
        self.inheritedTheme = inheritedTheme
        draft = WorkspaceThemeDraft(workspace: workspace, inheritedTheme: inheritedTheme)
        self.monochromeActive = monochromeActive
        self.save = save
        self.preview = preview
        lastCommitted = workspace.theme
        let panel = ChromiumThemePickerPanel(contentRect: NSRect(x: 0, y: 0, width: ThemeColorPicker.width, height: 520),
                                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isReleasedWhenClosed = false
        window = panel
        super.init()
        window.title = "Workspace Theme"
        window.delegate = self
        if let preview { live = ChromiumThemeLivePreview { theme in preview(.show(theme)) } }
        // The designer's edits (sliders, colours, presets, App Default) are drawn live too; its Save is still the only commit.
        if preview != nil {
            designerWatch = Publishers.CombineLatest(draft.$theme, draft.$inherit).dropFirst().sink { [weak self] theme, inherit in
                MainActor.assumeIsolated {
                    guard let self, !self.showsPicker else { return }
                    self.live?.offer(inherit ? self.inheritedTheme : theme.sanitized())
                }
            }
        }
        showPicker()
        // The picker closes on Escape or a click outside it; the designer, a form, closes only from its own buttons and
        // Escape returns to the picker.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown]) { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) ?? event }
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) { [weak self] _ in
            MainActor.assumeIsolated { if self?.showsPicker == true { self?.window.close() } }
        }
        // The view holds this controller weakly, so deferred SwiftUI teardown cannot retain it or the parent's owner.
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: parent, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.window.close() }
        }
    }

    // MARK: Content

    private func showPicker() {
        let next = ThemePickerDraft(theme: lastCommitted, inherited: inheritedTheme, monochromeActive: monochromeActive,
                                    save: { [weak self] theme in self?.savePicked(theme) ?? false })
        next.failureReason = { [weak self] in self?.draft.error }
        next.onChange = { [weak self] theme in self?.live?.offer(theme) }
        picker = next
        showsPicker = true
        designerChrome = nil
        window.appearance = nil
        let host = ChromiumFirstMouseHostingView(rootView: ThemeColorPicker(draft: next, advanced: { [weak self] in self?.showDesigner() }))
        install(host, height: max(host.fittingSize.height, 300))
    }

    private func showDesigner() {
        guard !isClosed else { return }
        if let picker, picker.theme != draft.theme {
            draft.edit { $0 = picker.theme }
            draft.select(picker.theme.points[0].id)
        }
        inheritBeforeDesigner = draft.inherit
        if lastCommitted != nil { draft.inherit = false }
        showsPicker = false
        let host = ChromiumFirstMouseHostingView(rootView: ChromiumThemeEditor(workspace: workspace, draft: draft, monochromeActive: monochromeActive,
                                                                 save: { [weak self] in self?.commit($0) ?? false },
                                                                 close: { [weak self] in self?.returnToPicker() }))
        // The designer's window follows the active Space's theme (scheme for AppKit controls); the picker draws its own ink.
        PanelChrome.apply(theme: PanelSpaceTheme.active(), to: window)
        designerChrome = PanelChrome.followSpaceTheme(window)
        // Content height, up to the screen's: the controls scroll under a fixed header and footer when it does not fit.
        let limit = (NSScreen.main?.visibleFrame.height ?? 800) - 120
        install(host, width: PanelWindowKind.dialog.size.width, height: min(max(host.fittingSize.height, 420), limit))
    }

    private func returnToPicker() {
        guard !isClosed else { return }
        draft.error = nil
        if let before = inheritBeforeDesigner { draft.inherit = before; inheritBeforeDesigner = nil }
        // Leaving the designer without saving: the window goes back to what the Space has stored.
        live?.flush(lastCommitted)
        showPicker()
    }

    /// Swaps the hosted view and resizes, keeping the panel's top-left corner where it was.
    private func install(_ host: NSView, width: CGFloat = ThemeColorPicker.width, height: CGFloat) {
        let top = window.frame.maxY, left = window.frame.minX
        window.contentView = host
        window.setContentSize(NSSize(width: width, height: height))
        var origin = NSPoint(x: left, y: top - window.frame.height)
        if let screen = window.screen ?? NSScreen.main {
            let visible = screen.visibleFrame
            origin.x = min(max(origin.x, visible.minX), max(visible.minX, visible.maxX - window.frame.width))
            origin.y = min(max(origin.y, visible.minY), max(visible.minY, visible.maxY - window.frame.height))
        }
        window.setFrameOrigin(origin)
        ChromiumKeyLoop.configure(window)
    }

    func place(over parent: NSWindow) {
        let frame = window.frame
        window.setFrameOrigin(NSPoint(x: parent.frame.midX - frame.width / 2, y: parent.frame.midY - frame.height / 2))
    }

    // MARK: Events

    private func handle(_ event: NSEvent) -> NSEvent? {
        guard !isClosed else { return event }
        if event.type == .keyDown {
            guard event.keyCode == 53, window.isKeyWindow else { return event }
            if showsPicker { window.close() } else { returnToPicker() }
            return nil
        }
        if showsPicker, event.window !== window { window.close() }
        return event
    }

    // MARK: Saving

    /// The designer's Save, for callers without a pointer: true when the theme was stored and the panel closed.
    @discardableResult
    func saveDraft() -> Bool {
        guard draft.commit(monochromeActive: monochromeActive, save: commit) else { return false }
        window.close()
        return true
    }

    /// A late action from a closed panel never reaches the parent.
    private func commit(_ theme: WorkspaceTheme?) -> Bool {
        guard !isClosed, save(theme) else { return false }
        lastCommitted = theme
        // The stored theme is what the window draws now (the refreshed layout carries the same one).
        live?.flush(theme)
        return true
    }

    /// The picker's commit: the parent's own refusal reason (set on the designer draft) is shown in the picker.
    private func savePicked(_ theme: WorkspaceTheme?) -> Bool {
        draft.error = nil
        return commit(theme)
    }

    func windowWillClose(_ notification: Notification) {
        guard !isClosed else { return }
        isClosed = true
        // Whatever was only previewed goes away: the window draws the Space's stored theme again.
        live?.stop()
        live = nil
        designerWatch = nil
        designerChrome = nil
        preview?(.clear)
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        picker = nil
        window.contentView = nil
        window.delegate = nil
        ChromiumWorkspaceThemePanel.didClose(self)
    }
}

/// The sidebar backdrop for a Space, drawn by the same renderer as the WebKit window and the designer. A nil theme
/// (Monochrome, a private window, or no window to take a theme from) draws `ChromiumNeutralSurface`, not the near-black
/// window background. Content drawn over it follows the theme's appearance.
struct ChromiumWorkspaceBackground: View {
    let theme: WorkspaceTheme?
    var body: some View {
        if let theme { WorkspaceThemeSurface(theme: theme).workspaceThemeAppearance(theme) }
        else { ChromiumNeutralSurface() }
    }
}

/// The calm neutral surface drawn where there is no Space theme: an opaque soft grey with a faint top-to-bottom fall,
/// lifted off near-black in dark and off pure white in light. It is what the app default looks like without colour
/// (Monochrome), in the light or dark appearance the app is in.
struct ChromiumNeutralSurface: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let colors = Self.colors(dark: scheme == .dark)
        LinearGradient(colors: [colors.top.color, colors.bottom.color], startPoint: .top, endPoint: .bottom)
            .accessibilityHidden(true)
    }

    static func colors(dark: Bool) -> (top: PanelRGB, bottom: PanelRGB) {
        dark ? (PanelRGB(hex: 0x2C2C30), PanelRGB(hex: 0x252528)) : (PanelRGB(hex: 0xF6F6F8), PanelRGB(hex: 0xEDEDF0))
    }
}

extension View {
    func chromiumWorkspaceBackground(_ theme: WorkspaceTheme?) -> some View {
        background(ChromiumWorkspaceBackground(theme: theme)).workspaceThemeAppearance(theme)
    }
}

/// Copy and sizes of the designer that tests can read without a window.
enum ChromiumThemeEditorLayout {
    static let cornerRadius: CGFloat = 16
    static let percentWidth: CGFloat = 44
    static let sliderTitleWidth: CGFloat = 76

    static func percent(_ value: Double) -> String { "\(Int(((value.isFinite ? value : 0) * 100).rounded()))%" }
    /// A preset drawn as a swatch: the draft's appearance, and the gradient where the preset is glass (a material needs a desktop).
    static func swatch(_ preset: ThemePreset, appearance: Appearance) -> WorkspaceTheme {
        var theme = preset.theme
        theme.finish = theme.finish == .glass ? .gradient : theme.finish
        theme.appearance = appearance
        return theme
    }
    static func appearanceOptions() -> [(title: String, value: Appearance)] { Appearance.allCases.map { (title: $0.displayName, value: $0) } }
    static func finishOptions() -> [(title: String, value: SidebarFinish)] { SidebarFinish.allCases.map { (title: $0.title, value: $0) } }
    static func patternOptions() -> [(title: String, value: ThemePattern)] { ThemePattern.allCases.map { (title: $0.title, value: $0) } }
}

/// The theme designer in the panel kit: the same draft, canvas and commit path as the shared `WorkspaceThemeEditor`
/// (appearance, colour points, presets, style, pattern, intensity, texture, app default, Save and Cancel), drawn over the
/// active Space's theme (`panelSpaceThemedRoot`) with kit groups, pickers, sliders and buttons. The canvas keeps drawing the
/// draft itself, so the live preview is unchanged. The window is the borderless picker panel, so there is no title bar.
struct ChromiumThemeEditor: View {
    let workspace: Workspace
    let monochromeActive: Bool
    let save: (WorkspaceTheme?) -> Bool
    let close: () -> Void
    @ObservedObject var draft: WorkspaceThemeDraft

    init(workspace: Workspace, draft: WorkspaceThemeDraft, monochromeActive: Bool, save: @escaping (WorkspaceTheme?) -> Bool, close: @escaping () -> Void) {
        self.workspace = workspace; self.draft = draft; self.monochromeActive = monochromeActive; self.save = save; self.close = close
    }

    private func binding<T>(_ key: WritableKeyPath<WorkspaceTheme, T>) -> Binding<T> {
        Binding(get: { draft.theme[keyPath: key] }, set: { value in draft.edit { $0[keyPath: key] = value } })
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            ScrollView { column }.scrollIndicators(.automatic)
            ChromiumThemeEditorRule()
            footer.padding(.horizontal, PanelKitMetric.gutter).padding(.vertical, 12)
        }
        .panelSpaceThemedRoot()
        .frame(width: PanelWindowKind.dialog.size.width)
        .clipShape(RoundedRectangle(cornerRadius: ChromiumThemeEditorLayout.cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: ChromiumThemeEditorLayout.cornerRadius, style: .continuous)
            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5).allowsHitTesting(false))
        .panelAnimation(draft.error)
        .panelAnimation(draft.savedWhileMonochrome)
    }

    private var header: some View {
        HStack(alignment: .center, spacing: 12) {
            PanelTile(symbol: "paintpalette", size: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text("Theme for \(workspace.name)").font(PanelKitType.title).lineLimit(1).truncationMode(.middle)
                    .accessibilityAddTraits(.isHeader)
                ChromiumThemeEditorCaption(text: "Colors, style and texture for this Space.")
            }
            Spacer(minLength: 12)
            PanelPillPicker(label: "Appearance", options: ChromiumThemeEditorLayout.appearanceOptions(), selection: binding(\.appearance))
                .help("Light or dark base for this workspace")
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 18).padding(.bottom, 14)
    }

    private var column: some View {
        VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
            ThemeDesignCanvas(draft: draft, caption: "\(workspace.plainBadge)  \(workspace.name)")
            colorsGroup
            styleGroup
            defaultGroup
            if monochromeActive && !draft.savedWhileMonochrome {
                PanelNotice(kind: .info, text: "Flare is monochrome, so a saved theme stays hidden until you turn on custom themes in Settings.")
            }
            if let error = draft.error { PanelNotice(kind: .error, text: error) }
        }
        .padding(.horizontal, PanelKitMetric.gutter).padding(.top, 2).padding(.bottom, PanelKitMetric.gutter)
    }

    private var colorsGroup: some View {
        PanelGroup(title: "Colors") {
            ChromiumThemePointRow(draft: draft).padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 12)
            PanelGroupDivider(tiled: false)
            ChromiumThemePresetRow(draft: draft).padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 12)
        }
    }

    private var styleGroup: some View {
        PanelGroup(title: "Style", footer: draft.theme.finish == .solid ? "Solid uses the first point's color." : nil) {
            PanelItemRow(title: "Style") {
                PanelPillPicker(label: "Style", options: ChromiumThemeEditorLayout.finishOptions(), selection: binding(\.finish))
            }
            PanelGroupDivider(tiled: false)
            PanelItemRow(title: "Pattern") {
                PanelPillPicker(label: "Pattern", options: ChromiumThemeEditorLayout.patternOptions(), selection: binding(\.pattern))
            }
            PanelGroupDivider(tiled: false)
            sliderRow("Intensity", value: binding(\.intensity), range: WorkspaceTheme.intensityRange)
            PanelGroupDivider(tiled: false)
            sliderRow("Texture", value: binding(\.textureStrength), range: 0...1).disabled(draft.theme.pattern == .none)
        }
    }

    private var defaultGroup: some View {
        PanelGroup {
            PanelItemRow(title: "Use app default", subtitle: "No custom theme for this Space.") {
                Toggle("Use app default", isOn: Binding(get: { draft.inherit }, set: { draft.useAppDefault($0) }))
                    .labelsHidden().toggleStyle(PanelKitSwitchStyle()).accessibilityLabel("Use app default, no custom theme")
            }
        }
    }

    private func sliderRow(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack(spacing: 12) {
            Text(title).font(PanelKitType.rowTitle).frame(width: ChromiumThemeEditorLayout.sliderTitleWidth, alignment: .leading)
            PanelKitSlider(label: title, value: value, range: range, step: 0.01, valueText: ChromiumThemeEditorLayout.percent)
            ChromiumThemeEditorCaption(text: ChromiumThemeEditorLayout.percent(value.wrappedValue), monospaced: true)
                .frame(width: ChromiumThemeEditorLayout.percentWidth, alignment: .trailing)
        }
        .padding(.horizontal, PanelKitMetric.rowPadding).frame(minHeight: PanelKitMetric.row)
    }

    @ViewBuilder private var footer: some View {
        if draft.savedWhileMonochrome {
            HStack {
                PanelHelpText("Theme saved. Flare is monochrome, so it will not show until you turn on custom themes in Settings.")
                Spacer(minLength: 12)
                Button("Done", action: close).buttonStyle(PanelActionStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        } else {
            HStack(spacing: 8) {
                PanelHelpText("Applies only to this workspace.")
                Spacer(minLength: 12)
                Button("Cancel", action: close).buttonStyle(PanelActionStyle(kind: .secondary)).keyboardShortcut(.cancelAction)
                Button("Save") { if draft.commit(monochromeActive: monochromeActive, save: save) { close() } }
                    .buttonStyle(PanelActionStyle(kind: .primary)).keyboardShortcut(.defaultAction)
            }
        }
    }
}

private struct ChromiumThemeEditorCaption: View {
    let text: String
    var monospaced = false
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Text(text).font(monospaced ? PanelKitType.rowDetail.monospacedDigit() : PanelKitType.rowDetail)
            .foregroundStyle(PanelInk.secondary(scheme)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
    }
}

private struct ChromiumThemeEditorRule: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View { Rectangle().fill(PanelInk.separator(scheme)).frame(height: 0.5).accessibilityHidden(true) }
}

/// One dot per colour point, the colour well for the selected one, and add and remove.
private struct ChromiumThemePointRow: View {
    @ObservedObject var draft: WorkspaceThemeDraft
    @Environment(\.colorScheme) private var scheme

    private var selectedColor: Binding<Color> {
        Binding(get: { WorkspaceTheme.color(draft.selectedPoint.hex) }, set: { draft.recolorSelected(WorkspaceTheme.hex($0)) })
    }

    var body: some View {
        HStack(spacing: 8) {
            ForEach(Array(draft.theme.points.enumerated()), id: \.element.id) { index, point in
                ChromiumThemePointDot(color: WorkspaceTheme.color(point.hex), selected: point.id == draft.selectedID, number: index + 1) { draft.select(point.id) }
            }
            Spacer()
            ColorPicker("Selected color", selection: selectedColor, supportsOpacity: false).labelsHidden().accessibilityLabel("Selected point color")
            symbolButton("minus", help: "Remove selected point", enabled: draft.theme.canRemovePoint) { draft.removeSelected() }
            symbolButton("plus", help: "Add a color point", enabled: draft.theme.canAddPoint) { draft.addPoint() }
        }
    }

    private func symbolButton(_ symbol: String, help: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol).font(.system(size: 12, weight: .semibold)).frame(width: 14) }
            .buttonStyle(PanelActionStyle(kind: .secondary, compact: true)).disabled(!enabled)
            .accessibilityLabel(help).help(help)
    }
}

/// One colour point in the designer: a 28 pt target around the swatch, a ring when selected and a wash on hover.
private struct ChromiumThemePointDot: View {
    let color: Color
    let selected: Bool
    let number: Int
    let select: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        Button(action: select) {
            Circle().fill(color).frame(width: 20, height: 20)
                .overlay(Circle().stroke(PanelInk.cardStroke(scheme), lineWidth: 1))
                .padding(3).overlay(Circle().stroke(Color.primary.opacity(selected ? 0.9 : 0), lineWidth: 2))
                .frame(width: PanelKitMetric.control, height: PanelKitMetric.control)
                .background(Circle().fill(PanelInk.hover(scheme).opacity(hover.on && !selected ? 1 : 0)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain).modifier(PanelFocusRing(radius: PanelKitMetric.control / 2))
        .onHover { hover.on = $0 }
        .animation(PanelMotion.hover(reduced), value: hover.on)
        .accessibilityLabel("Select color point \(number)")
        .accessibilityAddTraits(selected ? .isSelected : []).help("Point \(number)")
    }
}

/// The preset swatches: each draws its own theme surface in the draft's appearance.
private struct ChromiumThemePresetRow: View {
    @ObservedObject var draft: WorkspaceThemeDraft
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 8) {
            ForEach(WorkspaceTheme.presets) { preset in
                let shape = RoundedRectangle(cornerRadius: PanelKitMetric.controlRadius, style: .continuous)
                Button { draft.apply(preset) } label: {
                    WorkspaceThemeSurface(theme: ChromiumThemeEditorLayout.swatch(preset, appearance: draft.theme.appearance)).frame(height: 32)
                        .clipShape(shape).overlay(shape.strokeBorder(PanelInk.cardStroke(scheme), lineWidth: 1))
                        .workspaceThemeAppearance(draft.theme)
                }
                .buttonStyle(.plain).help(preset.name).accessibilityLabel("\(preset.name) style")
            }
        }
    }
}

// MARK: Contrast that follows the colour the theme really draws

/// The look follows the Space's theme, not the system appearance: text and icons take the scheme that reads on the colour
/// the theme actually draws. The surface is sampled the way `WorkspaceThemeSurface` paints it (the base the appearance gives,
/// then each colour point's radial glow at `intensity * 1.25`, or one flat wash for the solid finish) and then widened by what
/// the renderer may add on top: the glass material's range, film grain and a texture pattern's ink. A scheme is judged by its
/// worst sampled pixel, for text (label at 85%, WCAG 4.5) and for icons (60%, WCAG 3). A theme neither scheme can carry on its
/// own gets a `scrim`: the least black or white wash that brings the chosen scheme to both ratios.
enum ChromiumThemeContrast {
    typealias RGB = (r: Double, g: Double, b: Double)
    static let textRatio = 4.5
    static let iconRatio = 3.0
    /// `Color.primary` in dark appearance is white at 85%; icons and hints use about 60%.
    static let textAlpha = 0.85
    static let iconAlpha = 0.60
    static let maxScrim = 0.6
    /// Relative luminance where black and white text read equally well: (L + 0.05)^2 = 1.05 * 0.05.
    static let crossover = 0.179

    struct Rating: Equatable {
        var text: Double
        var icon: Double
        /// 1 or more means both ratios hold.
        var margin: Double { min(text / ChromiumThemeContrast.textRatio, icon / ChromiumThemeContrast.iconRatio) }
        var isReadable: Bool { margin >= 1 }
    }

    static func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
    static func luminance(_ rgb: RGB) -> Double { 0.2126 * linear(rgb.r) + 0.7152 * linear(rgb.g) + 0.0722 * linear(rgb.b) }
    static func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }

    /// The grey the theme's base layer is, for each case the renderer can produce: a flat window colour, or the sidebar
    /// material over an unknown desktop (a range).
    static func baseLevels(_ theme: WorkspaceTheme, scheme: ColorScheme) -> [Double] {
        let dark = (theme.forcedColorScheme ?? scheme) == .dark
        if theme.finish == .glass { let mid = dark ? 0.17 : 0.90; return [max(0, mid - 0.08), min(1, mid + 0.08)] }
        switch theme.appearance {
        case .system: return [dark ? 0.12 : 0.925]
        case .light: return [0.965]
        case .dark: return [0.115]
        }
    }

    /// Glow profile of `ThemeFieldLayer`: full at the point, 45% halfway to the radius (0.8 of the longer side), none at it.
    static func glow(_ t: Double) -> Double { t <= 0.5 ? 1 - 1.1 * t : t < 1 ? 0.9 * (1 - t) : 0 }

    private static let gridSpots: [(x: Double, y: Double)] = {
        var points: [(x: Double, y: Double)] = []
        for column in 0..<5 { for row in 0..<5 { points.append((Double(column) / 4, Double(row) / 4)) } }
        return points
    }()

    /// Sampled colours of the surface when the content is drawn in `scheme`, before any scrim. Never empty.
    static func surfaces(_ theme: WorkspaceTheme, scheme: ColorScheme) -> [RGB] {
        let theme = theme.sanitized()
        let anchors = theme.points.compactMap { point in WorkspaceTheme.rgb(point.hex).map { (rgb: $0, x: point.x, y: point.y) } }
        let alpha = min(0.95, max(0, theme.intensity) * 1.25)
        var spots = anchors.map { (x: $0.x, y: $0.y) }
        spots.append(contentsOf: gridSpots)
        let surfaceDark = (theme.forcedColorScheme ?? scheme) == .dark
        let grain = ChromiumGrain.enabled(theme) ? 0.04 : 0
        let ink = theme.pattern != .none && theme.textureStrength > 0 ? 0.06 + 0.34 * theme.textureStrength : 0
        var result: [RGB] = []
        for base in baseLevels(theme, scheme: scheme) {
            for spot in spots {
                var c: RGB = (base, base, base)
                func mix(_ color: RGB, _ amount: Double) {
                    c = (c.r + (color.r - c.r) * amount, c.g + (color.g - c.g) * amount, c.b + (color.b - c.b) * amount)
                }
                if theme.finish == .solid { if let lead = anchors.first { mix(lead.rgb, alpha) } }
                else {
                    for anchor in anchors { mix(anchor.rgb, alpha * glow(hypot(spot.x - anchor.x, spot.y - anchor.y) / 0.8)) }
                }
                result.append(c)
                if grain > 0 {
                    result.append((c.r * (1 - grain) + grain, c.g * (1 - grain) + grain, c.b * (1 - grain) + grain))
                    result.append((c.r * (1 - grain), c.g * (1 - grain), c.b * (1 - grain)))
                }
                if ink > 0 {
                    let level = surfaceDark ? 1.0 : 0.0
                    result.append((c.r + (level - c.r) * ink, c.g + (level - c.g) * ink, c.b + (level - c.b) * ink))
                }
            }
        }
        return result
    }

    /// The sampled surface (under the theme's scrim) that is hardest for ink in `scheme` to read on: the darkest for a light
    /// scheme's dark ink, the lightest for a dark scheme's light ink. Accent text must clear its ratio here, not on a flat panel grey.
    static func inkSurface(_ theme: WorkspaceTheme, scheme: ColorScheme) -> RGB {
        let wash = scheme == .dark ? 0.0 : 1.0
        let amount = scrim(theme, scheme: scheme)
        let tinted = surfaces(theme, scheme: scheme).map { s in
            (r: s.r + (wash - s.r) * amount, g: s.g + (wash - s.g) * amount, b: s.b + (wash - s.b) * amount)
        }
        let pick = scheme == .dark ? tinted.max { luminance($0) < luminance($1) } : tinted.min { luminance($0) < luminance($1) }
        return pick ?? (wash, wash, wash)
    }

    /// Worst-case ratios of the scheme's label colour over `surfaces`, each under `scrim` of the opposite colour.
    static func rating(of surfaces: [RGB], scheme: ColorScheme, scrim: Double = 0) -> Rating {
        let ink = scheme == .dark ? 1.0 : 0.0
        let wash = 1 - ink
        var text = Double.infinity, icon = Double.infinity
        for s in surfaces {
            let b = (r: s.r + (wash - s.r) * scrim, g: s.g + (wash - s.g) * scrim, b: s.b + (wash - s.b) * scrim)
            let background = luminance(b)
            func contrast(_ alpha: Double) -> Double {
                ratio(background, luminance((ink * alpha + b.r * (1 - alpha), ink * alpha + b.g * (1 - alpha), ink * alpha + b.b * (1 - alpha))))
            }
            text = min(text, contrast(textAlpha)); icon = min(icon, contrast(iconAlpha))
        }
        return Rating(text: text.isFinite ? text : 21, icon: icon.isFinite ? icon : 21)
    }

    static func rating(_ theme: WorkspaceTheme, scheme: ColorScheme, scrim: Double = 0) -> Rating {
        rating(of: surfaces(theme, scheme: scheme), scheme: scheme, scrim: scrim)
    }

    /// The scheme the content should use. A theme's chosen appearance (or else the window's) wins while it reads; when it
    /// does not and the other scheme reads better, the other one is used.
    static func scheme(for theme: WorkspaceTheme?, inherited: ColorScheme) -> ColorScheme {
        guard let theme else { return inherited }
        let preferred = theme.forcedColorScheme ?? inherited
        let other: ColorScheme = preferred == .dark ? .light : .dark
        let first = rating(theme, scheme: preferred).margin
        return first >= 1 || first >= rating(theme, scheme: other).margin ? preferred : other
    }

    /// Opacity of the black (dark scheme) or white (light scheme) wash that makes `scheme` readable on this theme; 0 when it
    /// already is. Capped at `maxScrim`, which reads on any surface.
    static func scrim(_ theme: WorkspaceTheme?, scheme: ColorScheme) -> Double {
        guard let theme else { return 0 }
        let samples = surfaces(theme, scheme: scheme)
        if rating(of: samples, scheme: scheme).isReadable { return 0 }
        if !rating(of: samples, scheme: scheme, scrim: maxScrim).isReadable { return maxScrim }
        var low = 0.0, high = maxScrim
        for _ in 0..<10 {
            let mid = (low + high) / 2
            if rating(of: samples, scheme: scheme, scrim: mid).isReadable { high = mid } else { low = mid }
        }
        return high
    }
}

private struct ChromiumThemeContrastModifier: ViewModifier {
    let theme: WorkspaceTheme?
    @Environment(\.colorScheme) private var inherited
    func body(content: Content) -> some View {
        content.environment(\.colorScheme, ChromiumThemeContrast.scheme(for: theme, inherited: inherited))
    }
}

extension View {
    /// Draws this view in the scheme that reads on the theme's surface (`ChromiumThemeContrast`).
    func chromiumThemeContrast(_ theme: WorkspaceTheme?) -> some View { modifier(ChromiumThemeContrastModifier(theme: theme)) }
}

/// The wash that keeps a mid-tone theme readable, drawn over the theme surface in the scheme already chosen for the content.
struct ChromiumThemeScrim: View {
    let theme: WorkspaceTheme?
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let amount = ChromiumThemeContrast.scrim(theme, scheme: scheme)
        if amount > 0 { (scheme == .dark ? Color.black : Color.white).opacity(amount).allowsHitTesting(false).accessibilityHidden(true) }
    }
}
