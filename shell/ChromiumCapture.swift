import AppKit
import Combine
import SwiftUI
import UniformTypeIdentifiers

// Page capture and device emulation for the Chromium shell. The browser draws the pictures (DevTools
// `Page.captureScreenshot`) and applies the device (`Emulation.*`); everything decided about them lives in
// Sources/Core (`DevToolsCapture`, `CaptureGeometry`, `DeviceEmulation`, `PortraitComposer`). This file only turns
// finished pictures into the same destinations the WebKit app offers: the clipboard, a file, the Media Library and a card.

/// Where a capture goes. A capture taken from the overlay uses all of clipboard, media and card, like the WebKit app.
struct ChromiumCaptureDestinations: OptionSet {
    let rawValue: Int
    static let clipboard = ChromiumCaptureDestinations(rawValue: 1)
    static let media = ChromiumCaptureDestinations(rawValue: 2)
    static let card = ChromiumCaptureDestinations(rawValue: 4)
    static let file = ChromiumCaptureDestinations(rawValue: 8)

    init(rawValue: Int) { self.rawValue = rawValue }
    init(names: String) {
        var result: ChromiumCaptureDestinations = []
        for name in names.split(separator: ",") {
            switch name {
            case "clipboard": result.insert(.clipboard)
            case "media": result.insert(.media)
            case "card": result.insert(.card)
            case "file": result.insert(.file)
            default: break
            }
        }
        self = result
    }
}

@MainActor
enum ChromiumCapture {
    /// The clipboard captures are copied to. Runtime checks replace it with a private pasteboard so the user's own
    /// clipboard is never touched.
    static var pasteboard = NSPasteboard.general

    struct Delivery {
        var ok = true
        var error: String?
        var width = 0.0
        var height = 0.0
        var media = false
        var copied = false
        var file = false
        var card = false
        var json: String {
            var value: [String: Any] = ["ok": ok, "width": width, "height": height, "media": media, "copied": copied, "file": file, "card": card]
            if let error { value["error"] = error }
            return DeviceEmulation.serialized(value)
        }
    }

    /// Delivers a finished `Page.captureScreenshot` result. Every destination is attempted and reported on its own: a
    /// full disk does not stop the picture reaching the clipboard.
    static func deliver(result: Data, title: String, sourceURL: String?, destinations: ChromiumCaptureDestinations, path: String?,
                        directory: URL, parent: NSWindow?) -> Delivery {
        var delivery = Delivery()
        guard let png = DevToolsCapture.png(fromResult: result), let size = DevToolsCapture.pixelSize(ofPNG: png) else {
            delivery.ok = false; delivery.error = CaptureFailure.noImage.localizedDescription
            return delivery
        }
        delivery.width = size.width; delivery.height = size.height
        var problems: [String] = []
        if destinations.contains(.clipboard) {
            pasteboard.clearContents()
            delivery.copied = pasteboard.setData(png, forType: .png)
            if !delivery.copied { problems.append("Could not copy to the clipboard.") }
        }
        var mediaID: UUID?
        if destinations.contains(.media) {
            let media = ChromiumMediaLibrary.model(directory: directory)
            if let item = media.add(png, title: "Capture — \(title)", sourceURL: sourceURL) { mediaID = item.id; delivery.media = true }
            else { problems.append(media.error ?? "The capture could not be added to the Media Library.") }
        }
        if destinations.contains(.file) {
            if let path, path.hasPrefix("/"), (try? png.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil { delivery.file = true }
            else { problems.append("The capture could not be saved as a file.") }
        }
        if destinations.contains(.card) {
            ChromiumCaptureCard.show(png: png, media: mediaID, title: title, directory: directory, parent: parent)
            delivery.card = true
        }
        delivery.ok = problems.isEmpty
        delivery.error = problems.first
        return delivery
    }

    static func clipboardInfo() -> String {
        let data = pasteboard.data(forType: .png)
        let size = data.flatMap(DevToolsCapture.pixelSize(ofPNG:))
        return DeviceEmulation.serialized(["png": data != nil, "width": size?.width ?? 0, "height": size?.height ?? 0, "bytes": data?.count ?? 0])
    }

    static func fileName(_ title: String) -> String {
        let cleaned = title.unicodeScalars.map { "/:\\".unicodeScalars.contains($0) ? "-" : String($0) }.joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return "Capture — " + (cleaned.isEmpty ? "Page" : String(cleaned.prefix(80)))
    }

    static func closePanels() { ChromiumCaptureCard.close(); ChromiumPortraitPanel.close() }
}

// MARK: - Card

/// The capture just taken, floating at the page's bottom right: copy it again, save it as a file, or
/// take it out of the Media Library. It leaves by itself after a while unless the pointer is on it.
@MainActor
enum ChromiumCaptureCard {
    private static var panel: NSPanel?
    private static var model: Model?
    static let lifetime: UInt64 = 12_000_000_000

    @MainActor
    final class Model: ObservableObject {
        let png: Data
        let image: NSImage
        var media: UUID?
        let title: String
        let directory: URL
        @Published var hovering = false
        /// "Frame with Space background": Copy and Save export the capture in a window frame over the Space's gradient. Off by default.
        @Published var framed = false
        /// The last action's result ("Copied", "Saved", "Couldn't save"), shown in the card's title row for a moment.
        @Published private(set) var status: String?
        var timer: Task<Void, Never>?
        private var statusClear: Task<Void, Never>?
        /// Says what an action did: in the title row, and to VoiceOver.
        func inform(_ text: String) {
            status = text
            NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested, userInfo: [.announcement: text])
            statusClear?.cancel()
            statusClear = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(PanelToastCenter.duration(for: text) * 1_000_000_000))
                if !Task.isCancelled { self?.status = nil }
            }
        }
        init(png: Data, image: NSImage, media: UUID?, title: String, directory: URL) {
            self.png = png; self.image = image; self.media = media; self.title = title; self.directory = directory
        }
    }

    /// The card never activates Flare, but it can take key focus when it is clicked, or when VoiceOver is on (it then holds
    /// focus), so Tab, Return, Escape and the Copy and Save key equivalents reach it.
    private final class CardPanel: NSPanel {
        override var canBecomeKey: Bool { true }
    }
    private static var keyWatch: [NSObjectProtocol] = []

    /// Whether the card takes focus when it appears and stays until closed: VoiceOver is running. (Full keyboard access alone
    /// does not move focus off the page; the card still pauses its timer while it holds focus.)
    static var staysForAssistiveUse: Bool { NSWorkspace.shared.isVoiceOverEnabled }
    /// Whether the card takes key focus as it appears: VoiceOver, or Full Keyboard Access, where there is no pointer to click it
    /// and Tab, Return (Copy), Escape (close) and the shortcuts could otherwise never reach it.
    static var takesKeyFocus: Bool { staysForAssistiveUse || NSApplication.shared.isFullKeyboardAccessEnabled }

    static var isShown: Bool { panel != nil }

    static func show(png: Data, media: UUID?, title: String, directory: URL, parent: NSWindow?) {
        close()
        guard let image = NSImage(data: png) else { return }
        let card = Model(png: png, image: image, media: media, title: title, directory: directory)
        let host = NSHostingView(rootView: CardView(model: card, theme: PanelSpaceTheme.active(), dismiss: { close() }))
        // The panel is the card's own size, so nothing transparent around it catches clicks meant for the page.
        let fitting = host.fittingSize
        let size = NSSize(width: CardView.width, height: fitting.height > 0 ? fitting.height : 240)
        let created = CardPanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        created.isReleasedWhenClosed = false
        created.isOpaque = false
        created.backgroundColor = .clear
        created.hasShadow = true
        created.hidesOnDeactivate = false
        created.contentView = host
        if let parent {
            let frame = parent.frame
            created.setFrameOrigin(NSPoint(x: frame.maxX - size.width - 14, y: frame.minY + 14))
            parent.addChildWindow(created, ordered: .above)
        }
        created.orderFront(nil)
        // The card appears on its own: nothing in it holds keyboard focus (no ring on the close button) until Tab.
        created.makeFirstResponder(nil)
        panel = created
        model = card
        // Holding keyboard focus pauses the lifetime, as the pointer does; losing it starts the wait again.
        keyWatch = [
            NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: created, queue: .main) { _ in
                MainActor.assumeIsolated { card.timer?.cancel() }
            },
            NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: created, queue: .main) { _ in
                MainActor.assumeIsolated { if !card.hovering { schedule(card) } }
            },
        ]
        if takesKeyFocus { created.makeKey() }
        schedule(card)
        fputs("Flare: capture card shown\n", stderr)
    }

    static func close() {
        model?.timer?.cancel()
        keyWatch.forEach(NotificationCenter.default.removeObserver)
        keyWatch = []
        if let panel { panel.parent?.removeChildWindow(panel); panel.orderOut(nil); panel.contentView = nil }
        panel = nil; model = nil
    }

    fileprivate static func schedule(_ card: Model) {
        card.timer?.cancel()
        // With VoiceOver the card waits to be closed: it cannot be read in 12 seconds.
        // Holding key focus also keeps it: a keyboard user is mid-way through Tab, Return or Escape.
        guard !staysForAssistiveUse, panel?.isKeyWindow != true else { return }
        card.timer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: lifetime)
            guard !Task.isCancelled, !card.hovering, panel?.isKeyWindow != true, model === card else { return }
            close()
        }
    }

    /// Takes the picture out of the Media Library (its file stays on disk, as with any Media item).
    static func removeMedia() {
        guard let model, let id = model.media else { return }
        ChromiumMediaLibrary.model(directory: model.directory).remove(id)
        model.media = nil
        close()
    }

    /// The card on the Space's theme (or the neutral kit material), in the scheme that reads on it.
    private struct CardView: View {
        @ObservedObject var model: Model
        let theme: WorkspaceTheme?
        let dismiss: () -> Void
        static let width: CGFloat = 262
        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 14, style: .continuous)
            content
                .padding(10).frame(width: Self.width)
                .background(PanelSurface(theme: theme))
                .clipShape(shape)
                .overlay(shape.strokeBorder(Color.primary.opacity(0.1), lineWidth: 0.5))
                .environment(\.panelAccent, PanelPalette.accent(for: theme))
                .tint(PanelPalette.fill(PanelPalette.accent(for: theme)).color)
                .workspaceThemeAppearance(theme)
                .chromiumThemeContrast(theme)
                .onHover { inside in model.hovering = inside; if !inside { ChromiumCaptureCard.schedule(model) } else { model.timer?.cancel() } }
        }
        private var content: some View {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(PanelColor.success)
                    Text(model.status ?? "Captured").font(PanelKitType.rowTitle)
                    Spacer(minLength: 8)
                    Button(action: dismiss) { Image(systemName: "xmark").font(.system(size: 10, weight: .bold)) }
                        .buttonStyle(PanelIconButtonStyle()).keyboardShortcut(.cancelAction)
                        .help("Close (Esc)").accessibilityLabel("Close capture")
                }
                Image(nsImage: model.image).resizable().aspectRatio(contentMode: .fit)
                    .frame(maxWidth: 240, maxHeight: 150)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5))
                    .accessibilityLabel("Captured image of \(model.title)")
                HStack(spacing: 4) {
                    Button { copy() } label: { Label("Copy", systemImage: "doc.on.doc") }.buttonStyle(PanelIconButtonStyle(strong: true))
                        .keyboardShortcut("c", modifiers: .command).help("Copy (⌘C or Return)").accessibilityLabel("Copy capture")
                        // Return confirms the card's primary action, Copy, without moving focus to it first.
                        .background(Button("Copy capture", action: copy).keyboardShortcut(.defaultAction).opacity(0).frame(width: 0, height: 0).accessibilityHidden(true))
                    Button { save() } label: { Label("Save…", systemImage: "square.and.arrow.down") }.buttonStyle(PanelIconButtonStyle(strong: true))
                        .keyboardShortcut("s", modifiers: .command).help("Save as a file (⌘S)").accessibilityLabel("Save capture as a file")
                    Button { ChromiumCaptureCard.removeMedia() } label: { Label("Remove", systemImage: "trash") }
                        .buttonStyle(PanelIconButtonStyle(destructive: true, strong: true))
                        .disabled(model.media == nil).help("Remove from the Media Library").accessibilityLabel("Remove from the Media Library")
                }
                .labelStyle(.iconOnly).panelContainerButtonStyle(PanelIconButtonStyle(strong: true))
                // A kit switch row: the whole row is the control, so the target is at least 24 pt tall, in the kit's type.
                Toggle(isOn: $model.framed) { Text("Frame with Space background").font(PanelKitType.help) }
                    .toggleStyle(PanelKitSwitchStyle(compact: true, fillsRow: true))
                    .help("Copy and Save the capture in a window frame over this Space's background")
                    .accessibilityLabel("Frame with Space background")
            }
        }
        /// What Copy and Save export: the capture, framed when the option is on (and framing is possible).
        private var exported: Data { model.framed ? (CaptureFrame.render(png: model.png, theme: theme) ?? model.png) : model.png }
        private func copy() {
            ChromiumCapture.pasteboard.clearContents()
            model.inform(ChromiumCapture.pasteboard.setData(exported, forType: .png) ? "Copied" : "Couldn’t copy")
        }
        private func save() {
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = ChromiumCapture.fileName(model.title) + ".png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try exported.write(to: url, options: .atomic); model.inform("Saved") }
            catch { model.inform("Couldn’t save") }
        }
    }
}

// MARK: - Portrait

/// File ▸ Capture in Portrait Mode…: the visible page drawn on a colour the user picks, then copied, saved or added to
/// the Media Library. One panel at a time; it captures when it opens and drops the picture when it closes.
@MainActor
enum ChromiumPortraitPanel {
    private static var panel: NSWindow?
    private static var model: Model?
    private static var delegate: Closer?
    private static var themeWatch: AnyCancellable?
    /// Asks native code for a picture; it answers with `deliver` and the same token.
    typealias Request = (UInt64) -> Void

    /// Pixels wide the page is drawn before it is framed (as in the WebKit app).
    nonisolated static let snapshotWidth = 1200.0

    @MainActor
    final class Model: ObservableObject {
        enum Phase: Equatable { case capturing, ready, failed(String) }
        @Published private(set) var phase = Phase.capturing
        @Published private(set) var preview: NSImage?
        @Published var style = PortraitStyle.white { didSet { if oldValue != style { redraw() } } }
        let directory: URL
        let title: String
        let sourceURL: String?
        /// "Copied", "Saved" and the refusals, at the bottom of the panel.
        let toasts = PanelToastCenter()
        var token: UInt64 = 0
        var request: Request
        private var snapshot: NSImage?
        init(directory: URL, title: String, sourceURL: String?, request: @escaping Request) {
            self.directory = directory; self.title = title; self.sourceURL = sourceURL; self.request = request
        }
        func capture() { phase = .capturing; token += 1; request(token) }
        func accept(_ image: NSImage?, error: String?, token delivered: UInt64) {
            guard delivered == token else { return }
            guard let image else { snapshot = nil; preview = nil; phase = .failed(error ?? CaptureFailure.noImage.localizedDescription); return }
            snapshot = image
            redraw()
        }
        func png() -> Data? { snapshot.flatMap { PortraitComposer.render($0, style: style) } }
        func discard() { token += 1; snapshot = nil; preview = nil }
        private func redraw() {
            guard let snapshot else { return }
            guard let rep = PortraitComposer.bitmap(snapshot, style: style) else { phase = .failed("Flare could not frame the capture."); return }
            let image = NSImage(size: rep.size)
            image.addRepresentation(rep)
            preview = image
            phase = .ready
        }
    }

    static var isShown: Bool { panel != nil }
    static var phaseName: String {
        guard let model else { return "none" }
        switch model.phase { case .capturing: return "capturing"; case .ready: return "ready"; case .failed: return "failed" }
    }

    static func show(directory: URL, title: String, sourceURL: String?, parent: NSWindow?, request: @escaping Request) {
        close()
        let created = Model(directory: directory, title: title, sourceURL: sourceURL, request: request)
        // Kit chrome: the title is kept for the Window menu but drawn once, by PanelTitleBar under the traffic lights.
        let window = PanelChrome.make(.utility, theme: PanelSpaceTheme.active(), resizable: false)
        window.title = "Capture in Portrait Mode"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        // A first click on the inactive window reaches its control; the window takes the content's fixed size.
        let host = PanelHostingView(rootView: PortraitView(model: created))
        window.contentView = host
        window.setContentSize(host.fittingSize)
        themeWatch = PanelChrome.followSpaceTheme(window)
        ChromiumKeyLoop.configure(window)
        let closer = Closer()
        window.delegate = closer
        delegate = closer
        if let parent { window.setFrameOrigin(NSPoint(x: parent.frame.midX - window.frame.width / 2, y: parent.frame.midY - window.frame.height / 2)) } else { window.center() }
        window.makeKeyAndOrderFront(nil)
        panel = window
        model = created
        created.capture()
    }

    static func deliver(token: UInt64, result: Data?, error: String?) {
        guard let model else { return }
        let png = result.flatMap(DevToolsCapture.png(fromResult:))
        model.accept(png.flatMap(NSImage.init(data:)), error: error, token: token)
    }

    /// Runtime checks: the framed picture the panel would copy.
    static func framedState() -> String {
        guard let model, let png = model.png(), let size = DevToolsCapture.pixelSize(ofPNG: png) else {
            return DeviceEmulation.serialized(["ready": false, "phase": phaseName])
        }
        return DeviceEmulation.serialized(["ready": true, "phase": phaseName, "width": size.width, "height": size.height])
    }

    static func setHueForTest(_ hue: Double?) { model?.style = hue.map { PortraitStyle(hue: $0) } ?? .white }

    static func copyFramed() -> Bool { model.map(copy) ?? false }

    @discardableResult
    private static func copy(_ model: Model) -> Bool {
        guard let png = model.png() else { model.toasts.show("Couldn’t copy the picture", kind: .error); return false }
        ChromiumCapture.pasteboard.clearContents()
        let copied = ChromiumCapture.pasteboard.setData(png, forType: .png)
        if copied { model.toasts.show("Copied") } else { model.toasts.show("Couldn’t copy the picture", kind: .error) }
        return copied
    }

    static func close() {
        model?.discard()
        if let panel { panel.delegate = nil; panel.close() }
        panel = nil; model = nil; delegate = nil; themeWatch = nil
    }

    private final class Closer: NSObject, NSWindowDelegate {
        func windowWillClose(_ notification: Notification) {
            MainActor.assumeIsolated {
                ChromiumPortraitPanel.model?.discard()
                ChromiumPortraitPanel.panel = nil; ChromiumPortraitPanel.model = nil; ChromiumPortraitPanel.delegate = nil; ChromiumPortraitPanel.themeWatch = nil
            }
        }
    }

    private struct PortraitView: View {
        @ObservedObject var model: Model
        static let width: CGFloat = 340
        var body: some View {
            VStack(spacing: 0) {
                PanelTitleBar(title: "Capture in Portrait Mode", subtitle: "The visible page on a colour you choose.")
                VStack(spacing: 14) {
                    PortraitPreview(model: model)
                    PortraitBackgroundRow(model: model)
                    actions
                }
                .padding(.horizontal, PanelKitMetric.gutter).padding(.bottom, PanelKitMetric.gutter)
            }
            .frame(width: Self.width).fixedSize(horizontal: false, vertical: true)
            .panelSpaceThemedRoot()
            .panelToast(model.toasts)
        }
        private var actions: some View {
            HStack(spacing: 8) {
                Button("Copy") { _ = ChromiumPortraitPanel.copyFramed() }.buttonStyle(PanelActionStyle(kind: .primary))
                Button("Save…") { save() }.buttonStyle(PanelActionStyle(kind: .secondary))
                Button("Add to Media") { addToLibrary() }.buttonStyle(PanelActionStyle(kind: .secondary))
                    .help("Add to the Media Library")
                Spacer(minLength: 4)
                Button { model.capture() } label: { Image(systemName: "arrow.clockwise") }
                    .buttonStyle(PanelActionStyle(kind: .plain)).help("Capture again").accessibilityLabel("Capture again")
            }.disabled(model.phase != .ready)
        }
        private func save() {
            guard let png = model.png() else { return }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.png]
            panel.nameFieldStringValue = String(ChromiumCapture.fileName(model.title).prefix(100)) + " Portrait.png"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            do { try png.write(to: url, options: .atomic); model.toasts.show("Saved") }
            catch { model.toasts.show("Couldn’t save the picture", kind: .error) }
        }
        private func addToLibrary() {
            guard let png = model.png(),
                  ChromiumMediaLibrary.model(directory: model.directory).add(png, title: model.title, sourceURL: model.sourceURL) != nil else {
                return model.toasts.show("Couldn’t add the picture to Media", kind: .error)
            }
            model.toasts.show("Added to Media")
        }
    }
}

/// The framed picture, or what is happening instead, on a soft card.
private struct PortraitPreview: View {
    @ObservedObject var model: ChromiumPortraitPanel.Model
    var body: some View {
        ZStack {
            switch model.phase {
            case .capturing: PanelLoading(text: "Capturing…")
            case .failed(let message):
                VStack(spacing: 10) {
                    PanelHelpText(message).multilineTextAlignment(.center)
                    Button("Try Again") { model.capture() }.buttonStyle(PanelActionStyle(kind: .secondary, compact: true))
                }.padding(14)
            case .ready:
                if let image = model.preview { Image(nsImage: image).resizable().scaledToFit().padding(6).accessibilityLabel("Portrait capture preview") }
            }
        }
        .frame(maxWidth: .infinity).frame(height: 240)
        .panelSoftCard()
    }
}

/// White, or a hue from the slider. The chosen swatch has a ring in the Space accent, not the system accent.
private struct PortraitBackgroundRow: View {
    @ObservedObject var model: ChromiumPortraitPanel.Model
    @Environment(\.colorScheme) private var scheme
    @Environment(\.panelAccent) private var accent
    var body: some View {
        let white = model.style.hue == nil
        HStack(spacing: 12) {
            Button { model.style = .white } label: {
                // The picture's own white background, so a literal white swatch.
                Circle().fill(Color.white)
                    .overlay(Circle().strokeBorder(Color.black.opacity(0.18), lineWidth: 0.5))
                    .frame(width: 20, height: 20)
                    .padding(3)
                    .overlay(Circle().strokeBorder(white ? PanelInk.accentText(accent, scheme) : Color.clear, lineWidth: 2))
            }
            .buttonStyle(.plain).help("White background").accessibilityLabel("White background")
            .accessibilityAddTraits(white ? .isSelected : [])
            Slider(value: Binding(get: { model.style.hue ?? 0 }, set: { model.style = PortraitStyle(hue: $0) }), in: 0...1)
                .accessibilityLabel("Background colour")
        }
    }
}

// MARK: - C boundary (no connection needed)

private func reply(_ value: [String: Any]) -> UnsafeMutablePointer<CChar>? { strdup(DeviceEmulation.serialized(value)) }

/// Plans one screenshot. `request` is JSON: `kind` ("visible", "fullPage", "region" with `region` [x, y, width, height] in
/// view points, or "portrait" with `width`), `zoom` (points per CSS pixel), `deviceScale` and `layout` (the
/// `Page.getLayoutMetrics` result). The reply carries `params` (a JSON string for `Page.captureScreenshot`) and the
/// expected picture size, or `{"ok":false,"error":...}`. The caller frees it with FlareLayoutFreeString.
@_cdecl("FlareLayoutCapturePlan")
public func flareLayoutCapturePlan(_ request: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    func failure(_ error: CaptureFailure) -> UnsafeMutablePointer<CChar>? { reply(["ok": false, "error": error.localizedDescription]) }
    guard let request, let input = try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8)) as? [String: Any],
          let kindName = input["kind"] as? String, let layout = input["layout"], JSONSerialization.isValidJSONObject(layout),
          let layoutData = try? JSONSerialization.data(withJSONObject: layout),
          let metrics = CapturePageMetrics(layout: layoutData, pointsPerCSSPixel: (input["zoom"] as? NSNumber)?.doubleValue ?? 0,
                                           deviceScale: (input["deviceScale"] as? NSNumber)?.doubleValue ?? 0) else { return failure(.badMetrics) }
    let result: Result<DevToolsScreenshotPlan, CaptureFailure>
    switch kindName {
    case "visible": result = DevToolsCapture.plan(.visible, metrics: metrics)
    case "fullPage": result = DevToolsCapture.plan(.fullPage, metrics: metrics)
    case "region":
        guard let numbers = (input["region"] as? [NSNumber])?.map(\.doubleValue), numbers.count == 4, numbers.allSatisfy(\.isFinite) else { return failure(.emptyRegion) }
        result = DevToolsCapture.plan(.region(CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])), metrics: metrics)
    case "portrait": result = DevToolsCapture.portraitPlan(metrics: metrics, width: (input["width"] as? NSNumber)?.doubleValue ?? ChromiumPortraitPanel.snapshotWidth)
    default: return failure(.badMetrics)
    }
    switch result {
    case .success(let plan):
        let answer: [String: Any] = ["ok": true, "params": DeviceEmulation.serialized(plan.params),
                                     "width": plan.expectedPixels.width, "height": plan.expectedPixels.height]
        return reply(answer)
    case .failure(let error): return failure(error)
    }
}

/// The Emulation parameters for a device preset (its raw value). `{"ok":false}` for "off" or an unknown name.
@_cdecl("FlareLayoutDevicePlan")
public func flareLayoutDevicePlan(_ name: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard let name, let profile = DeviceEmulation.profile(named: String(cString: name)) else { return reply(["ok": false]) }
    return reply(["ok": true, "name": profile.name, "title": profile.title, "metrics": DeviceEmulation.serialized(profile.metricsParams),
                  "userAgent": DeviceEmulation.serialized(profile.userAgentParams), "hasUserAgent": profile.userAgent != nil, "mobile": profile.mobile,
                  "width": profile.width, "height": profile.height, "deviceScaleFactor": profile.deviceScaleFactor])
}

/// Runtime checks: send captures to a private pasteboard with this name (nil restores the system clipboard), and read it.
@_cdecl("FlareLayoutCaptureTestPasteboard")
public func flareLayoutCaptureTestPasteboard(_ name: UnsafePointer<CChar>?) {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated {
        if let name { ChromiumCapture.pasteboard = NSPasteboard(name: NSPasteboard.Name(String(cString: name))) }
        else { ChromiumCapture.pasteboard = .general }
    }
}

@_cdecl("FlareLayoutCaptureTestState")
public func flareLayoutCaptureTestState(_ what: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    guard Thread.isMainThread, let what else { return nil }
    return MainActor.assumeIsolated {
        switch String(cString: what) {
        case "clipboard": return strdup(ChromiumCapture.clipboardInfo())
        case "portrait": return strdup(ChromiumPortraitPanel.framedState())
        case "card": return strdup(DeviceEmulation.serialized(["shown": ChromiumCaptureCard.isShown]))
        default: return strdup("{}")
        }
    }
}

@_cdecl("FlareLayoutCaptureTestPortrait")
public func flareLayoutCaptureTestPortrait(_ action: UnsafePointer<CChar>?, _ value: Double) -> Bool {
    guard Thread.isMainThread, let action else { return false }
    return MainActor.assumeIsolated {
        switch String(cString: action) {
        case "hue": ChromiumPortraitPanel.setHueForTest(value); return true
        case "white": ChromiumPortraitPanel.setHueForTest(nil); return true
        case "copy": return ChromiumPortraitPanel.copyFramed()
        default: return false
        }
    }
}

public typealias FlarePortraitCaptureCallback = @convention(c) (UInt64) -> Void

/// Answers a portrait request: the `Page.captureScreenshot` result bytes, or an error message.
@_cdecl("FlareLayoutPortraitDeliver")
public func flareLayoutPortraitDeliver(_ token: UInt64, _ bytes: UnsafePointer<UInt8>?, _ count: Int, _ error: UnsafePointer<CChar>?) {
    guard Thread.isMainThread else { return }
    let data = bytes.flatMap { count > 0 ? Data(bytes: $0, count: count) : nil }
    let message = error.map { String(cString: $0) }
    MainActor.assumeIsolated { ChromiumPortraitPanel.deliver(token: token, result: data, error: message) }
}

@_cdecl("FlareLayoutCloseCapturePanels")
public func flareLayoutCloseCapturePanels() {
    guard Thread.isMainThread else { return }
    MainActor.assumeIsolated { ChromiumCapture.closePanels() }
}
