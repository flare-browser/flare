import AppKit
import SwiftUI

// With the toolbar hidden (the default) the address field and the extension buttons live at the
// top of the sidebar. The extension buttons are owned here and used by both the page bar and the sidebar; their popups
// anchor through recorded global frames. No @State; macOS 13.

/// The page's address as the bar shows it: a lock for https, a warning for http, a neutral mark otherwise.
enum ChromiumAddressSecurity {
    case secure, insecure, other
    init(_ url: String?) {
        let scheme = url.flatMap { URL(string:$0)?.scheme?.lowercased() }
        self = scheme == "https" ? .secure : scheme == "http" ? .insecure : .other
    }
    var symbol: String { self == .secure ? "lock.fill" : self == .insecure ? "exclamationmark.triangle.fill" : "magnifyingglass" }
    var label: String { self == .secure ? "Secure connection" : self == .insecure ? "Connection is not secure" : "" }
}

/// What an address field shows for a page: its host, else its title; nil for a new or blank page, which shows the placeholder.
/// Chromium's new tab page has several internal addresses and hosts (`chrome://newtab`, `chrome-untrusted://new-tab-page`);
/// none of them is ever shown to the person.
enum ChromiumAddressDisplay {
    static let placeholder = "Search or enter address"
    private static let blankTitles: Set<String> = ["new tab", "newtab", "new-tab-page", "about:blank"]
    private static let blankHosts: Set<String> = ["newtab", "new-tab-page"]
    static func text(url: String?, title: String, host: String) -> String? {
        let cleanHost = host.trimmingCharacters(in: .whitespacesAndNewlines)
        if isNewPage(url) && (hasAddress(url) || cleanHost.isEmpty) { return nil }
        if blankHosts.contains(cleanHost.lowercased()) { return nil }
        if !cleanHost.isEmpty { return cleanHost }
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || blankTitles.contains(trimmed.lowercased()) ? nil : trimmed
    }
    private static func hasAddress(_ url: String?) -> Bool { url?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false }
    static func isNewPage(_ url: String?) -> Bool {
        guard let url = url?.trimmingCharacters(in: .whitespacesAndNewlines), !url.isEmpty else { return true }
        let lower = url.lowercased()
        return lower == "about:blank" || FlareStartPage.isStartPageAddress(url) || ["chrome://newtab", "chrome://new-tab-page", "chrome-untrusted://new-tab-page", "chrome-search://local-ntp"].contains { lower.hasPrefix($0) }
    }
    /// The whole address without its scheme or a bare trailing slash (Show Full URL); nil for a new page or a non-web address.
    static func fullText(url: String?) -> String? {
        guard !isNewPage(url), var text = url?.trimmingCharacters(in: .whitespacesAndNewlines) else { return nil }
        let lower = text.lowercased()
        for scheme in ["https://", "http://"] where lower.hasPrefix(scheme) { text = String(text.dropFirst(scheme.count)); break }
        if text.hasSuffix("/"), text.dropLast().firstIndex(of: "/") == nil { text.removeLast() }
        return text.isEmpty ? nil : text
    }
    /// What the command bar starts with when the address field is pressed: the page's address, or nothing for a new page.
    static func paletteSeed(url: String?) -> String { isNewPage(url) ? "" : url?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
}

/// How many pinned extension buttons fit in the sidebar row before the rest move into the menu.
enum ChromiumExtensionLayout {
    static let slot: CGFloat = 30
    /// `width` is the room for extension buttons (the Page Tools button is already taken out). A menu button takes one slot
    /// whenever any extension is in the menu.
    static func visiblePinned(pinned: Int, others: Int, width: CGFloat) -> Int {
        guard pinned > 0 else { return 0 }
        let slots = max(0, Int((width / slot).rounded(.down)))
        if pinned + (others > 0 ? 1 : 0) <= slots { return pinned }
        return max(0, min(pinned, slots - 1))
    }
}

/// The sidebar top with the toolbar hidden: the address field, then the extension buttons and Page Tools.
struct ChromiumSidebarAddressBar: View {
    @ObservedObject var model: ChromiumSidebarModel
    var body: some View {
        VStack(spacing: 6) {
            ChromiumSidebarAddressField(model: model)
            GeometryReader { geometry in
                HStack(spacing: 2) {
                    ChromiumExtensionButtons(model: model, room: max(0, geometry.size.width - ChromiumExtensionLayout.slot))
                    Spacer(minLength: 0)
                    ChromiumPageToolsMenu(model: model, width: 30) {
                        Image(systemName: "slider.horizontal.3").font(.system(size: 13)).frame(height: 28)
                    }.modifier(ChromiumBarHover()).help("Page Tools").accessibilityLabel("Page Tools")
                }
            }.frame(height: 28)
        }
        .accessibilityElement(children: .contain).accessibilityLabel("Address and extensions")
    }
}

/// The sidebar address field: a rounded theme-tinted well with the security mark and the host. A click opens the
/// command bar with the address selected; a loading page draws a thin moving line along its bottom edge.
private struct ChromiumSidebarAddressField: View {
    @ObservedObject var model: ChromiumSidebarModel
    @StateObject private var hover = Flag()
    /// Show Full URL / Show Domain Only: a Flare preference shared by every window.
    @AppStorage("flare.sidebar.addressShowsFullURL") private var showsFullURL = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var page: ChromiumSidebarSnapshot.Page? { model.snapshot.pages.first(where: { $0.id == model.snapshot.selected }) }

    var body: some View {
        let security = ChromiumAddressSecurity(page?.url)
        let domain = page.flatMap { ChromiumAddressDisplay.text(url: $0.url, title: $0.title, host: $0.displayHost) }
        let text = showsFullURL && domain != nil ? ChromiumAddressDisplay.fullText(url: page?.url) ?? domain : domain
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        Button { model.openPalette(ChromiumAddressDisplay.paletteSeed(url: page?.url)) } label: {
            HStack(spacing: 7) {
                Image(systemName: text == nil ? "magnifyingglass" : security.symbol)
                    .font(.system(size: 10.5, weight: .semibold))
                    .foregroundStyle(security == .insecure ? Color.orange : Color.secondary)
                    .accessibilityLabel(security.label)
                Text(text ?? ChromiumAddressDisplay.placeholder)
                    .font(.system(size: 13, weight: text == nil ? .regular : .medium))
                    .foregroundStyle(text == nil ? Color.secondary : Color.primary)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10).frame(height: 34)
            .background(shape.fill(Color.primary.opacity(hover.on ? (scheme == .dark ? 0.13 : 0.09) : (scheme == .dark ? 0.08 : 0.055))))
            .overlay(alignment: .bottom) {
                if page?.loading == true { ChromiumLoadingLine(accent: model.spaceAccent).padding(.horizontal, 8).transition(.opacity) }
            }
            .clipShape(shape)
            .contentShape(Rectangle())
        }
        .buttonStyle(FlarePressStyle()).flareFocusRing(radius: 10)
        .contextMenu { ChromiumAddressContextMenu(model: model, showsFullURL: $showsFullURL, empty: domain == nil) }
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .animation(FlareChrome.disclosure(reduced), value: page?.loading == true)
        .help(text ?? ChromiumAddressDisplay.placeholder)
        .accessibilityLabel(text.map { "Address: \($0)" } ?? "Address, empty")
        .accessibilityHint("Opens the command bar to search or enter an address")
    }
}

/// Pinned extensions as buttons, the rest in a menu behind one button. Each popup is anchored to the
/// button that opened it (the menu's button for the rest).
struct ChromiumExtensionButtons: View {
    @ObservedObject var model: ChromiumSidebarModel
    /// Room for the buttons, when the row is narrow (the sidebar): pinned extensions that do not fit join the menu. Nil shows all.
    var room: CGFloat? = nil
    var body: some View {
        let actions = model.snapshot.extensions ?? []
        let pinned = actions.filter(\.pinned)
        let shown = room.map { ChromiumExtensionLayout.visiblePinned(pinned: pinned.count, others: actions.count - pinned.count, width: $0) } ?? pinned.count
        let others = Array(pinned.dropFirst(shown)) + actions.filter { !$0.pinned }
        HStack(spacing:2) {
            ForEach(pinned.prefix(shown)) { item in
                Button { model.pressExtension(item.id) } label: {
                    ChromiumExtensionIcon(item:item).frame(width:28,height:28).modifier(ChromiumBarHover(enabled:item.enabled))
                }
                .buttonStyle(FlarePressStyle()).flareFocusRing(radius:FlareChrome.Radius.control).help(item.title.isEmpty ? item.name : item.title).accessibilityLabel(item.name)
                .disabled(!item.enabled).opacity(item.enabled ? 1 : 0.45)
                .background(ChromiumAnchorReader(model:model,key:item.id))
            }
            if !others.isEmpty {
                Menu {
                    ForEach(others) { item in
                        Button { model.pressExtension(item.id) } label: {
                            Label { Text(item.name) } icon: { ChromiumExtensionIcon(item:item) }
                        }.disabled(!item.enabled)
                    }
                } label: { Image(systemName:"puzzlepiece.extension").font(.system(size:13)).frame(width:28,height:28).modifier(ChromiumBarHover()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
                .help(others.count > 1 ? "More extensions (\(others.count))" : "Extensions").accessibilityLabel("Extensions")
                .background(ChromiumAnchorReader(model:model,key:ChromiumSidebarModel.extensionMenuAnchor))
            }
        }
    }
}

struct ChromiumExtensionIcon: View {
    let item: ChromiumSidebarSnapshot.Extension
    /// Decoded icons by their base64 text: the sidebar redraws often and the same few icons were decoded on every pass.
    @MainActor private static var decoded: [String: NSImage] = [:]
    @MainActor private static func image(_ text: String) -> NSImage? {
        if let hit = decoded[text] { return hit }
        guard let data = Data(base64Encoded: text), let image = NSImage(data: data) else { return nil }
        if decoded.count >= 64 { decoded.removeAll() }
        decoded[text] = image
        return image
    }
    var body: some View {
        if let text = item.icon, let image = Self.image(text) {
            Image(nsImage:image).resizable().interpolation(.high).frame(width:16,height:16)
        } else {
            Image(systemName:"puzzlepiece.extension").font(.system(size:13))
        }
    }
}

/// Records a control's frame in window coordinates (the host view fills the window) for popups to anchor to. A reader
/// that goes away clears the anchor only if it still holds its own frame, so a button moving between the page bar and
/// the sidebar keeps the new place.
struct ChromiumAnchorReader: View {
    let model: ChromiumSidebarModel
    let key: String
    @StateObject private var memo = ChromiumAnchorMemo()
    var body: some View {
        GeometryReader { geometry in
            Color.clear.onAppear { record(geometry.frame(in:.global)) }
                .onChange(of:geometry.frame(in:.global)) { value in record(value) }
                .onDisappear { if let frame = memo.frame, model.anchors[key] == frame { model.anchors[key] = nil }; memo.frame = nil }
        }
    }
    private func record(_ frame: CGRect) { memo.frame = frame; model.anchors[key] = frame }
}

final class ChromiumAnchorMemo: ObservableObject { var frame: CGRect? }

/// What the address pill's right-click menu lists, with the page and the window deciding which entries apply.
struct ChromiumAddressMenuPlan: Equatable {
    var hasAddress: Bool
    var offersCapture: Bool
    var toolbarVisible: Bool
    var showsFullURL: Bool
    var empty: Bool
    init(snapshot: ChromiumSidebarSnapshot, showsFullURL: Bool, empty: Bool) {
        let context = ChromiumPageToolsContext(snapshot: snapshot)
        hasAddress = context.webURL != nil
        offersCapture = context.offersLibrary
        toolbarVisible = snapshot.workspaceLayout?.toolbarVisible ?? true
        self.showsFullURL = showsFullURL; self.empty = empty
    }
    var urlToggleTitle: String { showsFullURL ? "Show Domain Only" : "Show Full URL" }
    var toolbarTitle: String { toolbarVisible ? "Hide Toolbar" : "Show Toolbar" }
}

/// Copy URL, Share, Capture, Manage Extensions, then the display toggles. An empty pill offers Paste and Go instead.
private struct ChromiumAddressContextMenu: View {
    @ObservedObject var model: ChromiumSidebarModel
    @Binding var showsFullURL: Bool
    let empty: Bool
    var body: some View {
        let plan = ChromiumAddressMenuPlan(snapshot: model.snapshot, showsFullURL: showsFullURL, empty: empty)
        if plan.empty { Button("Paste and Go") { model.send(.pasteAndGo) } }
        else {
            Button("Copy URL") { model.send(.copyPageLink, name: "address") }.disabled(!plan.hasAddress)
            Menu("Share") {
                if let url = ChromiumPageToolsContext(snapshot: model.snapshot).webURL { ShareLink("Share Link…", item: url) }
                Button("Copy as Markdown Link") { model.send(.copyPageLink, name: "markdown") }
                Button("Copy as Quote") { model.send(.copyPageLink, name: "quote") }
            }.disabled(!plan.hasAddress)
            if plan.offersCapture {
                Button("Capture…") { model.send(.capture, name: "overlay") }
                Button("Capture Full Page") { model.send(.capture, name: "fullPage") }
            }
        }
        Divider()
        Button("Manage Extensions…") { model.send(.command, command: .extensions) }
        Divider()
        if !plan.empty { Button(plan.urlToggleTitle) { showsFullURL.toggle() } }
        Button(plan.toolbarTitle) { model.send(.toggleToolbar) }
    }
}
