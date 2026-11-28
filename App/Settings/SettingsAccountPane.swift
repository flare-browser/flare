import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The Account pane. Flare has no accounts, so this is a local identity card (code-drawn art, no email,
// no sync) beside the display name and a plain statement that data stays on this Mac. No @State; macOS 13.

/// Owns the rendered card and the copy, save and share actions. State lives in an ObservableObject (no @State macro).
@MainActor
final class ChromiumIdentityCardController: ObservableObject {
    struct Status: Equatable { var message: String; var isError: Bool }

    @Published private(set) var status: Status?
    private var cache: (name: String, design: Int, image: CGImage)?
    private var picker: NSSharingServicePicker?
    fileprivate weak var shareAnchor: NSView?

    /// Rendered once per (name, design); reading it from `body` never publishes.
    func card(name: String, design: Int) -> CGImage? {
        let name = IdentityCard.displayName(name), design = IdentityCard.variant(design)
        if let cache, cache.name == name, cache.design == design { return cache.image }
        guard let image = IdentityCard.render(name: name, design: design) else { return nil }
        cache = (name, design, image)
        return image
    }

    func copy(name: String, design: Int) {
        guard let image = card(name: name, design: design), let png = IdentityCard.pngData(image) else {
            return announce("Couldn't copy the card: it could not be rendered.", error: true)
        }
        let board = NSPasteboard.general
        board.clearContents()
        let tiff = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)).tiffRepresentation
        guard board.setData(png, forType: .png), tiff.map({ board.setData($0, forType: .tiff) }) ?? false else {
            return announce("Couldn't copy the card to the clipboard.", error: true)
        }
        announce("Copied the card image.", error: false)
    }

    func save(name: String, design: Int) {
        guard let image = card(name: name, design: design), let png = IdentityCard.pngData(image) else {
            return announce("Couldn't save the card: it could not be rendered.", error: true)
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = Self.fileName(for: name)
        panel.canCreateDirectories = true
        panel.title = "Save Identity Card"
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            do {
                try png.write(to: url, options: .atomic)
                Task { @MainActor in self?.announce("Saved \(url.lastPathComponent).", error: false) }
            } catch {
                Task { @MainActor in self?.announce("Couldn't save \(url.lastPathComponent): \(error.localizedDescription)", error: true) }
            }
        }
    }

    /// Opens the system share picker; the user chooses where the card goes. Nothing is sent by Flare itself.
    func share(name: String, design: Int) {
        guard let anchor = shareAnchor, anchor.window != nil else {
            return announce("Couldn't open sharing: the Share button is not on screen.", error: true)
        }
        guard let image = card(name: name, design: design) else {
            return announce("Couldn't share the card: it could not be rendered.", error: true)
        }
        let item = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        let picker = NSSharingServicePicker(items: [item])
        self.picker = picker
        status = nil
        picker.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    func releaseSharing() { picker = nil }

    /// A safe PNG name from a display name (letters and digits kept, the rest a hyphen, at most 40 characters).
    static func fileName(for name: String) -> String {
        let safe = IdentityCard.displayName(name).map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
        return "Flare Identity Card - \(String(safe.prefix(40))).png"
    }

    func dismissStatus() { status = nil }

    /// Shows the result and clears it on its own (an error waits twice as long); the notice also has a Dismiss button.
    private func announce(_ message: String, error: Bool) {
        let shown = Status(message: message, isError: error)
        status = shown
        let lifetime = PanelToastCenter.duration(for: message) * (error ? 2 : 1)
        DispatchQueue.main.asyncAfter(deadline: .now() + lifetime) { [weak self] in
            MainActor.assumeIsolated { if self?.status == shown { self?.status = nil } }
        }
        NSAccessibility.post(element: NSApplication.shared, notification: .announcementRequested,
                             userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }
}

/// Gives the system share picker a view to anchor to.
private struct ChromiumShareAnchor: NSViewRepresentable {
    let controller: ChromiumIdentityCardController
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        controller.shareAnchor = view
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { controller.shareAnchor = view }
}

/// The member-style card: drawn artwork, six designs, copy, save and share.
struct ChromiumIdentityCardView: View {
    @ObservedObject var model: ChromiumSettingsModel
    @StateObject private var controller = ChromiumIdentityCardController()
    @Environment(\.panelAccent) private var accent
    @Environment(\.colorScheme) private var scheme
    static let cardWidth: CGFloat = 270

    private var design: Int { IdentityCard.variant(model.values.identityCardDesign) }
    private var name: String { model.values.displayName }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            artwork
            designPicker
            actions
            if let status = controller.status {
                PanelNotice(kind: status.isError ? .error : .success, text: status.message) { controller.dismissStatus() }
            }
        }
        .frame(width: Self.cardWidth)
        .background(ChromiumShareAnchor(controller: controller).frame(width: 0, height: 0))
        .onDisappear { controller.releaseSharing() }
    }

    @ViewBuilder private var artwork: some View {
        let ratio = CGFloat(IdentityCard.pixelWidth) / CGFloat(IdentityCard.pixelHeight)
        Group {
            if let image = controller.card(name: name, design: design) {
                Image(nsImage: NSImage(cgImage: image, size: NSSize(width: Self.cardWidth, height: Self.cardWidth / ratio)))
                    .resizable().interpolation(.high).aspectRatio(ratio, contentMode: .fit)
            } else {
                RoundedRectangle(cornerRadius: 18, style: .continuous).fill(PanelInk.wash(scheme)).aspectRatio(ratio, contentMode: .fit)
                    .overlay(Text("The card couldn't be drawn.").foregroundStyle(PanelInk.secondary(scheme)))
            }
        }
        .frame(width: Self.cardWidth)
        .shadow(color: Color.black.opacity(0.2), radius: 10, y: 4)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(IdentityCard.accessibilityDescription(name: name, design: design))
    }

    private var designPicker: some View {
        HStack(spacing: 6) {
            ForEach(0..<IdentityCard.variantCount, id: \.self) { index in designDot(index) }
            Spacer(minLength: 0)
            Button { model.update { $0.identityCardDesign = IdentityCard.next($0.identityCardDesign) } } label: {
                Image(systemName: "arrow.triangle.2.circlepath")
            }
            .buttonStyle(PanelActionStyle(kind: .plain, compact: true))
            .accessibilityLabel("Show the next design")
            .help("Show the next design")
        }
    }

    private func designDot(_ index: Int) -> some View {
        let selected = index == design
        return Button { model.update { $0.identityCardDesign = index } } label: {
            Text("\(index + 1)").font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.8))
                .frame(width: 26, height: 26)
                .background(Circle().fill(selected ? PanelPalette.fill(accent).color : PanelInk.wash(scheme)))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(PanelFocusRing(radius: 13, inset: -1))
        .accessibilityLabel("Design \(index + 1) of \(IdentityCard.variantCount)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    /// Three buttons, icon and one-line label each. A label never wraps ("Copy", not "Cop/y"): every button keeps its natural
    /// width (`fixedSize`), the row is equal-width in the 270 pt card, and if the row ever cannot fit (larger text, a narrower
    /// card) it stacks vertically instead of squeezing a label (`ChromiumAccountLayout.rowFits`).
    private var actions: some View {
        let copy = actionButton("Copy", "doc.on.doc", help: "Copy the card image") { controller.copy(name: name, design: design) }
        let save = actionButton("Save", "square.and.arrow.down", help: "Save the card as a PNG") { controller.save(name: name, design: design) }
        let share = actionButton("Share", "square.and.arrow.up", help: "Share the card") { controller.share(name: name, design: design) }
        return ViewThatFits(in: .horizontal) {
            HStack(spacing: ChromiumAccountLayout.actionSpacing) { copy; save; share }
            VStack(spacing: 6) { copy; save; share }
        }
    }

    private func actionButton(_ title: String, _ symbol: String, help: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: symbol).imageScale(.small)
                Text(title).lineLimit(1).fixedSize()
            }
            .fixedSize()
            .frame(maxWidth: .infinity, minHeight: ChromiumAccountLayout.minTarget)
        }
        .buttonStyle(PanelActionStyle(kind: .secondary))
        .layoutPriority(1)
        .help(help)
        .accessibilityLabel(help)
    }
}

struct ChromiumAccountPane: View {
    @ObservedObject var model: ChromiumSettingsModel
    @StateObject private var draft = ChromiumTextDraft()

    var body: some View {
        ChromiumSettingsScroll(model: model) {
            HStack(alignment: .top, spacing: 24) {
                ChromiumIdentityCardView(model: model)
                VStack(alignment: .leading, spacing: PanelKitMetric.groupGap) {
                    nameCard
                    localCard
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onAppear { draft.text = model.values.displayName }
    }

    private var nameCard: some View {
        PanelGroup(title: "Display name", footer: "Shown on your identity card.") {
            HStack(spacing: 8) {
                PanelTextField(placeholder: "Display name", text: $draft.text, label: "Display name")
                    .onSubmit { if canCommit { commitName() } }
                Button("Save") { commitName() }
                    .buttonStyle(PanelActionStyle(kind: .primary))
                    .fixedSize()
                    .layoutPriority(1)
                    .disabled(!canCommit)
                    .accessibilityLabel("Save display name")
            }
            .padding(.horizontal, PanelKitMetric.rowPadding).padding(.vertical, 10)
        }
    }

    private var canCommit: Bool { ChromiumAccountRules.canCommit(draft: draft.text, current: model.values.displayName) }

    private var localCard: some View {
        PanelGroup(title: "On this Mac", footer: "The card is drawn here from your display name. Copy, save or share it whenever you like; Flare sends nothing itself.") {
            PanelItemRow(title: "Your data stays on this Mac", subtitle: "Flare has no account and no sync. Tabs, Spaces and history are stored locally.", symbol: "lock.shield")
            PanelGroupDivider()
            PanelItemRow(title: "Local identity", subtitle: IdentityCard.displayName(model.values.displayName), symbol: "person.text.rectangle")
        }
    }

    private func commitName() {
        let name = ChromiumAccountRules.committedName(draft.text)
        model.error = nil
        model.update { $0.displayName = name }
        if model.error != nil { return }  // keep what the user typed
        draft.text = model.values.displayName
    }
}

/// Display-name editing rules, pure.
enum ChromiumAccountRules {
    /// The name that will be stored for a draft (trimmed; empty means the default the settings sanitizer uses).
    static func committedName(_ draft: String) -> String {
        IdentityCard.displayName(String(draft.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80)))
    }

    static func canCommit(draft: String, current: String) -> Bool { committedName(draft) != current }
}

/// Sizes behind the Account pane's button rows, pure so a test can hold them: the labels' natural widths and whether the
/// three-button row fits the card.
enum ChromiumAccountLayout {
    static let actionSpacing: CGFloat = 8
    static let minTarget: CGFloat = 24
    static let actionTitles = ["Copy", "Save", "Share"]
    /// Padding on each side of a button's content, the icon, and the gap between icon and label (see `PanelActionStyle`).
    static let sidePadding: CGFloat = 12, iconWidth: CGFloat = 14, iconGap: CGFloat = 5

    /// The width a labelled button needs so its title stays on one line.
    static func naturalWidth(title: String, font: NSFont = NSFont.systemFont(ofSize: 12.5, weight: .medium)) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width) + iconWidth + iconGap + 2 * sidePadding
    }

    static func rowFits(width: CGFloat) -> Bool {
        let total = actionTitles.reduce(CGFloat(0)) { $0 + naturalWidth(title: $1) } + actionSpacing * CGFloat(actionTitles.count - 1)
        return total <= width
    }
}
