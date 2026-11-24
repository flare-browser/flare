import SwiftUI
import AppKit

/// Everything the designer edits lives here until Save. Closing or cancelling discards it; nothing is applied live.
final class WorkspaceThemeDraft: ObservableObject {
    @Published var theme: WorkspaceTheme
    /// True while the draft is just the app default; any edit turns it off.
    @Published var inherit: Bool
    @Published var selectedID: UUID
    @Published var error: String?
    /// Set after a successful save that the monochrome interface will not show yet.
    @Published var savedWhileMonochrome = false
    /// What "Use app default" shows; saving while inheriting stores nil, never this theme.
    let inheritedTheme: WorkspaceTheme
    private var grab: (id: UUID, start: CGPoint, offset: CGSize)?

    init(workspace: Workspace, inheritedTheme: WorkspaceTheme? = nil) {
        let inherited = inheritedTheme ?? WorkspaceTheme(primary: "#555555", secondary: "#999999")
        let starter = workspace.theme ?? inherited
        self.inheritedTheme = inherited
        theme = starter
        inherit = workspace.theme == nil
        selectedID = starter.points[0].id
    }

    func useAppDefault(_ value: Bool) {
        savedWhileMonochrome = false
        inherit = value
        if value { theme = inheritedTheme; selectedID = theme.points[0].id }
    }

    /// Save's single path for every host. Returns true when the window should close; a failed save keeps the draft and
    /// shows why, and a theme hidden by monochrome stays open with a notice.
    func commit(monochromeActive: Bool, save: (WorkspaceTheme?) -> Bool) -> Bool {
        let saved = inherit ? nil : theme
        error = nil
        guard save(saved) else { if error == nil { error = "This workspace could not be updated." }; return false }
        if saved != nil && monochromeActive { error = nil; savedWhileMonochrome = true; return false }
        return true
    }

    var selectedPoint: ThemeColorPoint { theme.point(selectedID) ?? theme.points[0] }

    func edit(_ change: (inout WorkspaceTheme) -> Void) {
        savedWhileMonochrome = false
        error = nil
        change(&theme)
        inherit = false
        if theme.point(selectedID) == nil { selectedID = theme.points[0].id }
    }
    func select(_ id: UUID) { if theme.point(id) != nil { selectedID = id } }
    func addPoint() { edit { if let id = $0.addPoint() { selectedID = id } } }
    func removeSelected() {
        guard let index = theme.points.firstIndex(where: { $0.id == selectedID }) else { return }
        let id = selectedID
        edit { $0.removePoint(id) }
        if theme.point(selectedID) == nil { selectedID = theme.points[min(index, theme.points.count - 1)].id }
    }
    func recolorSelected(_ hex: String) { let id = selectedID; edit { $0.setPointColor(id, hex: hex) } }
    func nudge(_ id: UUID, dx: Double, dy: Double) { select(id); edit { $0.nudgePoint(id, dx: dx, dy: dy) } }
    func apply(_ preset: ThemePreset) { edit { $0.apply(preset) }; selectedID = theme.points[0].id }

    /// Pointer drag on a node. The first event records where inside the node it was grabbed so the node does not jump.
    func drag(_ id: UUID, start: CGPoint, location: CGPoint, nodeCenter: CGPoint, size: CGSize) {
        if grab?.id != id || grab?.start != start { grab = (id, start, CGSize(width: start.x - nodeCenter.x, height: start.y - nodeCenter.y)) }
        select(id)
        let offset = grab?.offset ?? .zero
        edit { $0.movePoint(id, x: ThemeCanvasGeometry.unit(location.x - offset.width, extent: size.width),
                            y: ThemeCanvasGeometry.unit(location.y - offset.height, extent: size.height)) }
    }
    func endDrag() { grab = nil }
}

private let themeCanvasSpace = "flare-theme-canvas"

/// The large design surface: the shared theme renderer with draggable color nodes over it.
struct ThemeDesignCanvas: View {
    @ObservedObject var draft: WorkspaceThemeDraft
    let caption: String

    var body: some View {
        let theme = draft.theme
        ZStack {
            GeometryReader { geometry in
                let size = geometry.size
                ZStack {
                    WorkspaceThemeSurface(theme: theme)
                    if theme.pattern == .none { ThemeGuideDots() }
                    Text(caption).font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.primary.opacity(0.7))
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading).padding(14).allowsHitTesting(false)
                    ForEach(Array(theme.points.enumerated()), id: \.element.id) { index, point in
                        node(point, index: index, count: theme.points.count, size: size)
                    }
                }.coordinateSpace(name: themeCanvasSpace)
            }
            if draft.inherit {
                Text("App default · edit anything to customize").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary)
                    .padding(.horizontal, 10).padding(.vertical, 5).background(Capsule().fill(Color.primary.opacity(0.08)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top).padding(10).allowsHitTesting(false)
            }
        }
        .workspaceThemeAppearance(theme)
        .frame(height: 280)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Color.primary.opacity(0.14), lineWidth: 1))
        .focusable()
        .onMoveCommand { direction in
            let step = 0.03
            switch direction {
            case .left: draft.nudge(draft.selectedID, dx: -step, dy: 0)
            case .right: draft.nudge(draft.selectedID, dx: step, dy: 0)
            case .up: draft.nudge(draft.selectedID, dx: 0, dy: -step)
            case .down: draft.nudge(draft.selectedID, dx: 0, dy: step)
            @unknown default: break
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Theme canvas")
        .onDisappear { draft.endDrag() }
    }

    private func node(_ point: ThemeColorPoint, index: Int, count: Int, size: CGSize) -> some View {
        let selected = point.id == draft.selectedID
        let inset = 22.0
        let center = CGPoint(x: min(max(point.x * size.width, inset), max(inset, size.width - inset)),
                             y: min(max(point.y * size.height, inset), max(inset, size.height - inset)))
        let id = point.id
        return ZStack {
            Circle().stroke(Color.primary.opacity(0.9), lineWidth: 2).frame(width: 40, height: 40).opacity(selected ? 1 : 0)
            Circle().fill(WorkspaceTheme.color(point.hex)).frame(width: 26, height: 26)
                .overlay(Circle().stroke(Color.white, lineWidth: 3)).shadow(color: .black.opacity(0.28), radius: 3, y: 1)
        }
        .frame(width: 44, height: 44).contentShape(Circle()).position(center)
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(themeCanvasSpace))
            .onChanged { draft.drag(id, start: $0.startLocation, location: $0.location, nodeCenter: center, size: size) }
            .onEnded { _ in draft.endDrag() })
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Color point \(index + 1) of \(count)")
        .accessibilityValue("\(point.hex), \(Int((point.x * 100).rounded())) percent across, \(Int((point.y * 100).rounded())) percent down")
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityAction(named: "Select") { draft.select(id) }
        .accessibilityAction(named: "Move left") { draft.nudge(id, dx: -0.05, dy: 0) }
        .accessibilityAction(named: "Move right") { draft.nudge(id, dx: 0.05, dy: 0) }
        .accessibilityAction(named: "Move up") { draft.nudge(id, dx: 0, dy: -0.05) }
        .accessibilityAction(named: "Move down") { draft.nudge(id, dx: 0, dy: 0.05) }
    }
}

/// Static guide dots so the canvas reads as a drawing surface. Shown only when the theme has no texture of its own.
private struct ThemeGuideDots: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let ink = (scheme == .dark ? Color.white : Color.black).opacity(0.16)
        Canvas { context, size in
            guard size.width > 1, size.height > 1 else { return }
            let spacing = max(18, (size.width * size.height / 3000).squareRoot())
            var path = Path()
            var y = spacing / 2
            while y < size.height {
                var x = spacing / 2
                while x < size.width { path.addEllipse(in: CGRect(x: x - 1, y: y - 1, width: 2, height: 2)); x += spacing }
                y += spacing
            }
            context.fill(path, with: .color(ink))
        }.allowsHitTesting(false).accessibilityHidden(true)
    }
}

struct WorkspaceThemeEditor: View {
    let workspace: Workspace
    /// True while the app is monochrome: a saved theme is kept but stays hidden until custom themes are turned on.
    let monochromeActive: Bool
    let save: (WorkspaceTheme?) -> Bool
    let close: () -> Void
    @StateObject private var draft: WorkspaceThemeDraft

    init(workspace: Workspace, monochromeActive: Bool = true, inheritedTheme: WorkspaceTheme? = nil, save: @escaping (WorkspaceTheme?) -> Bool, close: @escaping () -> Void) {
        self.init(workspace: workspace, draft: WorkspaceThemeDraft(workspace: workspace, inheritedTheme: inheritedTheme), monochromeActive: monochromeActive, save: save, close: close)
    }
    /// For hosts that own the draft, so it outlives nothing but their window.
    init(workspace: Workspace, draft: WorkspaceThemeDraft, monochromeActive: Bool = true, save: @escaping (WorkspaceTheme?) -> Bool, close: @escaping () -> Void) {
        self.workspace = workspace; self.monochromeActive = monochromeActive; self.save = save; self.close = close
        _draft = StateObject(wrappedValue: draft)
    }

    private func binding<T>(_ key: WritableKeyPath<WorkspaceTheme, T>) -> Binding<T> {
        Binding(get: { draft.theme[keyPath: key] }, set: { value in draft.edit { $0[keyPath: key] = value } })
    }
    private var selectedColor: Binding<Color> {
        Binding(get: { WorkspaceTheme.color(draft.selectedPoint.hex) }, set: { draft.recolorSelected(WorkspaceTheme.hex($0)) })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Theme for \(workspace.name)").font(.title2.bold()).lineLimit(1)
                Spacer()
                // Equal fixed-width segments: the system segmented control resized with the selected label, so the next target moved.
                HStack(spacing: 2) {
                    ForEach(Appearance.allCases, id: \.self) { option in
                        let chosen = draft.theme.appearance == option
                        Button { binding(\.appearance).wrappedValue = option } label: {
                            Text(option.displayName).font(.system(size: 12, weight: chosen ? .semibold : .regular))
                                .frame(width: 62, height: 22)
                                .background(RoundedRectangle(cornerRadius: 5).fill(chosen ? Color.primary.opacity(0.18) : Color.clear))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(option.displayName)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                .padding(2).background(RoundedRectangle(cornerRadius: 7).fill(Color.primary.opacity(0.08)))
                .frame(width: 62 * 3 + 2 * 2 + 4).fixedSize()
                .help("Light or dark base for this workspace").accessibilityElement(children: .contain).accessibilityLabel("Appearance")
            }
            ThemeDesignCanvas(draft: draft, caption: "\(workspace.plainBadge)  \(workspace.name)")
            pointRow
            swatchRow
            HStack(spacing: 14) {
                Picker("Style", selection: binding(\.finish)) { ForEach(SidebarFinish.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Pattern", selection: binding(\.pattern)) { ForEach(ThemePattern.allCases, id: \.self) { Text($0.title).tag($0) } }
            }
            if draft.theme.finish == .solid { Text("Solid uses the first point's color.").font(.caption).foregroundStyle(.secondary) }
            slider("Intensity", value: binding(\.intensity), range: WorkspaceTheme.intensityRange)
            slider("Texture", value: binding(\.textureStrength), range: 0...1).disabled(draft.theme.pattern == .none)
            Toggle("Use app default (no custom theme)", isOn: Binding(get: { draft.inherit }, set: { draft.useAppDefault($0) }))
            if monochromeActive && !draft.savedWhileMonochrome {
                Text("Flare is monochrome, so a saved theme stays hidden until you turn on custom themes in Settings.").font(.caption).foregroundStyle(.secondary)
            }
            if let error = draft.error { Text(error).foregroundStyle(.primary).font(.caption) }
            footer
        }.padding(24).frame(width: 540)
    }

    private var pointRow: some View {
        HStack(spacing: 8) {
            ForEach(Array(draft.theme.points.enumerated()), id: \.element.id) { index, point in
                Button { draft.select(point.id) } label: {
                    Circle().fill(WorkspaceTheme.color(point.hex)).frame(width: 20, height: 20)
                        .overlay(Circle().stroke(Color.primary.opacity(0.25), lineWidth: 1))
                        .padding(3).overlay(Circle().stroke(Color.primary.opacity(point.id == draft.selectedID ? 0.9 : 0), lineWidth: 2))
                }.buttonStyle(.plain).accessibilityLabel("Select color point \(index + 1)").help("Point \(index + 1)")
            }
            Spacer()
            ColorPicker("Selected color", selection: selectedColor, supportsOpacity: false).labelsHidden().accessibilityLabel("Selected point color")
            IconButton(symbol: "minus", help: "Remove selected point", enabled: draft.theme.canRemovePoint) { draft.removeSelected() }
            IconButton(symbol: "plus", help: "Add a color point", enabled: draft.theme.canAddPoint) { draft.addPoint() }
        }
    }

    private var swatchRow: some View {
        HStack(spacing: 8) {
            ForEach(WorkspaceTheme.presets) { preset in
                Button { draft.apply(preset) } label: {
                    WorkspaceThemeSurface(theme: swatchTheme(preset)).frame(height: 30)
                        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.18), lineWidth: 1))
                        .workspaceThemeAppearance(draft.theme)
                }.buttonStyle(.plain).help(preset.name).accessibilityLabel("\(preset.name) style")
            }
        }
    }
    private func swatchTheme(_ preset: ThemePreset) -> WorkspaceTheme {
        var theme = preset.theme
        theme.finish = theme.finish == .glass ? .gradient : theme.finish
        theme.appearance = draft.theme.appearance
        return theme
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        HStack {
            Text(title).frame(width: 70, alignment: .leading)
            Slider(value: value, in: range)
            Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 44, alignment: .trailing)
        }
    }

    @ViewBuilder private var footer: some View {
        if draft.savedWhileMonochrome {
            HStack {
                Text("Theme saved. Flare is monochrome, so it will not show until you turn on custom themes in Settings.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Done", action: close).keyboardShortcut(.defaultAction)
            }
        } else {
            HStack {
                Text("Applies only to this workspace.").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Cancel", action: close).keyboardShortcut(.cancelAction)
                Button("Save") { if draft.commit(monochromeActive: monochromeActive, save: save) { close() } }.keyboardShortcut(.defaultAction)
            }
        }
    }
}
