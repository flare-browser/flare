import AppKit
import Foundation

// The slim top strip (full screen with the sidebar hidden, and one address per split pane) and the sidebar
// toggle keys. Pure rules only; the view is TopStripView.swift. No @State; macOS 13.

/// Where the strip is drawn. `reveal`: full screen with the sidebar hidden, shown while the pointer is at the top edge.
/// `overBar`: Flare's page bar while a split is showing, so each pane gets its own address. `overPage`: the same while the
/// toolbar is hidden (no bar to draw over): a themed row of addresses only, across the top of the page card.
/// The Space-coloured strip stays whenever the sidebar is hidden: `docked` in full screen (it stays; the page sits edge to
/// edge below it), `collapsed` in a normal window (the traffic lights sit on it and the page is a rounded card inset from the
/// window's sides and bottom). `reveal` is the full-screen strip that hides until the pointer reaches the top edge.
enum ChromiumTopStripMode: String, Equatable { case hidden, reveal, docked, collapsed, overBar, overPage

    /// The modes that draw the sidebar-toggle button (the sidebar is hidden).
    var showsToggle: Bool { self == .reveal || self == .docked || self == .collapsed }
    /// The modes whose strip is always on screen over a page that sits below it.
    var persistent: Bool { self == .docked || self == .collapsed }
    /// The modes that follow the pointer (reveal at the top edge, or the sidebar peek over a persistent strip).
    var watchesPointer: Bool { self == .reveal || persistent }
}

enum ChromiumTopStripRule {
    /// What a hidden strip draws, and needs to decide whether to show: its mode's inputs, the theme, and the Developer Mode
    /// bar (shown only for a local development host). A new tab, another page's title or loading state, or a different
    /// ordinary site leave it unchanged, so the strip isn't re-run for them (ChromiumTopStripHost.receive).
    struct HiddenView: Equatable {
        var toolbarVisible = true
        var splitActive = false
        var autoHide: Bool?
        var theme: WorkspaceTheme?
        var workspace: UUID?
        var developerModeBar: Bool?
        var developerHost: String?
        var isPrivate = false
        var isBlank: Bool?
        var emptyWindow: Bool?
        var problem: String?
    }
    static func stripView(of snapshot: ChromiumSidebarSnapshot) -> HiddenView {
        let layout = snapshot.workspaceLayout
        let selected = layout?.workspace.selectedID
        let url = snapshot.pages.first { $0.id == snapshot.selected }?.url
        return HiddenView(toolbarVisible: layout?.toolbarVisible ?? true,
                          splitActive: selected.map { id in layout?.splitGroups.contains { $0.count >= 2 && $0.contains(id) } ?? false } ?? false,
                          autoHide: layout?.fullScreenStripAutoHides, theme: layout?.effectiveTheme, workspace: layout?.workspace.id,
                          developerModeBar: layout?.developerModeBar,
                          developerHost: DeveloperModeBarRule.host(url: url, enabled: true, dismissed: []),
                          isPrivate: snapshot.isPrivate, isBlank: snapshot.isBlank, emptyWindow: snapshot.emptyWindow, problem: snapshot.problem)
    }
    static var height: CGFloat { ChromiumWindowMetrics.barHeight }
    /// The pointer within this distance of the window's top edge (or above it, in the menu bar band) reveals the strip.
    static let revealEdge: CGFloat = 3
    /// Once shown the strip stays while the pointer is this close below it.
    static let hideSlack: CGFloat = 8
    static let hideDelayNanoseconds: UInt64 = 250_000_000
    /// 30 pt buttons, 2 pt apart, 8 pt padding at each end.
    static let button: CGFloat = 30
    static let spacing: CGFloat = 2
    static let padding: CGFloat = 8
    static let maxPill: CGFloat = 420
    static let minPill: CGFloat = 56
    static let paneGap: CGFloat = 6
    /// A split pane's address narrower than this keeps its leading text and fades out at the trailing edge instead of clipping.
    static let fadePane: CGFloat = 300
    static let fadeLength: CGFloat = 24
    static func fadesTrailing(split: Bool, width: CGFloat) -> Bool { split && width < fadePane }

    /// `autoHide` is the full-screen toolbar setting: the strip hides until the pointer reaches the top edge; unset (the
    /// default) it stays.
    static func mode(fullScreen: Bool, sidebar: Double?, toolbarVisible: Bool, splitActive: Bool, covered: Bool,
                     autoHide: Bool = false) -> ChromiumTopStripMode {
        guard let sidebar, sidebar.isFinite, !covered else { return .hidden }
        if sidebar == 0 { return fullScreen ? (autoHide ? .reveal : .docked) : .collapsed }
        if splitActive { return toolbarVisible ? .overBar : .overPage }
        return .hidden
    }

    /// Where the strip's chrome ends and Chromium's page begins while the sidebar is hidden, from the window alone (the Create a
    /// Space cover does not move the page): `top` is the band the strip takes, `side` the inset on the left, right and bottom.
    /// nil while the sidebar shows (Flare's own frame lays the page out then). An auto-hiding full-screen strip leaves the page
    /// the whole window.
    static func pageInsets(fullScreen: Bool, sidebar: Double?, autoHide: Bool, top: CGFloat) -> (top: CGFloat, side: CGFloat)? {
        guard let sidebar, sidebar.isFinite, sidebar == 0 else { return nil }
        let band = top.isFinite ? max(0, top) : 0
        if fullScreen { return autoHide ? (0, 0) : (band + height, 0) }
        return (height, ChromiumWindowMetrics.inset)
    }

    /// The page's rect (top-left coordinates) when the strip owns the chrome around it; nil for `reveal` (the page fills the
    /// window under the strip) and the modes over Flare's own frame.
    static func pageRect(mode: ChromiumTopStripMode, size: CGSize, top: CGFloat) -> CGRect? {
        guard mode.persistent else { return nil }
        let insets = pageInsets(fullScreen: mode == .docked, sidebar: 0, autoHide: false, top: top) ?? (0, 0)
        return CGRect(x: insets.side, y: insets.top, width: max(0, size.width - 2 * insets.side), height: max(0, size.height - insets.top - insets.side))
    }
    static func pageRadius(mode: ChromiumTopStripMode) -> CGFloat { mode == .collapsed ? ChromiumWindowMetrics.cornerRadius : 0 }

    /// The standard window buttons while a normal window's strip carries them : 14 pt discs 20 pt apart, the first
    /// `lightsLeading` from the window's left edge, centred on the strip's mid line. Placed natively (NativeShell.mm), since CEF
    /// reads the title bar height once.
    static let lightsLeading: CGFloat = 14
    static let lightSize: CGFloat = 14
    static let lightPitch: CGFloat = 20
    /// The gap from the green button to the sidebar toggle's glyph, and the blank margin inside the 30 pt toggle around it.
    static let lightsGap: CGFloat = 14
    static let glyphInset: CGFloat = 7
    static var lightsEnd: CGFloat { lightsLeading + 2 * lightPitch + lightSize }
    /// The strip's leading clearance for the window's standard buttons while a normal window's strip carries them.
    static var trafficLights: CGFloat { lightsEnd + lightsGap - glyphInset }
    /// The sidebar's top row centre (card inset 5, row padding 8, half the 22 pt row; ViewsHost.mm GetTitlebarHeight).
    static let sidebarRowCenter: CGFloat = 24
    /// Distance from the window's top to the standard buttons' centre line: the strip's mid line when a normal window's strip is
    /// the top row, else the sidebar's. nil in full screen, where AppKit owns the buttons.
    static func lightsCenter(mode: ChromiumTopStripMode, fullScreen: Bool) -> CGFloat? {
        fullScreen ? nil : (mode == .collapsed ? height / 2 : sidebarRowCenter)
    }

    /// How far below the window's top the strip starts in full screen: below the menu bar when that slides over the window
    /// (no notch, menu bar auto-hidden), else 0 (the menu bar lives in the band above the window).
    /// `safeTop` is the screen's top safe-area inset (the camera housing): a window that reaches under it keeps the strip
    /// below it. A window already below the housing (macOS full screen) starts the strip at its own top.
    static func revealTop(windowTop: CGFloat, screenTop: CGFloat, menuBarHeight: CGFloat, safeTop: CGFloat = 0) -> CGFloat {
        guard windowTop.isFinite, screenTop.isFinite, menuBarHeight.isFinite else { return 0 }
        let safe = safeTop.isFinite ? max(0, min(safeTop, 64)) : 0
        // The housing only costs the part of it the window really reaches under: a window macOS full screen already placed
        // below it (its top that far under the screen's) gets nothing extra, so the housing is never counted twice.
        let drop = max(0, screenTop - windowTop)
        return drop > 0.5 ? max(0, safe - drop) : max(safe, max(0, min(menuBarHeight, 40)))
    }

    /// `revealTop` for a real window, from its own frame and screen.
    static func windowBand(_ window: NSWindow, menuBar: CGFloat) -> CGFloat {
        let screen = window.screen
        var safe: CGFloat = 0
        if #available(macOS 12.0, *) { safe = screen?.safeAreaInsets.top ?? 0 }
        return revealTop(windowTop: window.frame.maxY, screenTop: screen?.frame.maxY ?? window.frame.maxY, menuBarHeight: menuBar, safeTop: safe)
    }

    /// The top of the sidebar's peek card (top-left coordinates): below the strip while one is on screen, so the card floats
    /// level with the page area under it with the same margin as at its sides; `peekPadding` from the top otherwise.
    /// `band` is the strip's top offset (`windowBand`, full screen only); `developerBar` adds the Developer Mode bar under it.
    static func peekCardTop(sidebarHidden: Bool, fullScreen: Bool, autoHide: Bool, band: CGFloat, developerBar: Bool = false) -> CGFloat {
        let margin = ChromiumWindowMetrics.peekPadding
        guard sidebarHidden, !(fullScreen && autoHide) else { return margin }
        return (fullScreen ? (band.isFinite ? max(0, band) : 0) : 0) + height + (developerBar ? DeveloperModeBarRule.height : 0) + margin
    }

    /// Whether the pointer (window top-left coordinates) wants the revealed strip. The left edge belongs to the sidebar peek.
    static func wantsReveal(_ point: CGPoint, shown: Bool, top: CGFloat) -> Bool {
        guard point.x.isFinite, point.y.isFinite, point.x > ChromiumWindowMetrics.peekEdge else { return false }
        return shown ? point.y <= top + height + hideSlack : point.y <= revealEdge
    }

    /// The strip's area in the host view (top-left origin). In `reveal` it includes the band under the menu bar, which
    /// takes the theme instead of showing the page through it.
    static func frame(mode: ChromiumTopStripMode, size: CGSize, sidebar: Double, top: CGFloat) -> CGRect? {
        switch mode {
        case .hidden: return nil
        case .reveal, .docked: return CGRect(x: 0, y: 0, width: size.width, height: top + height)
        case .collapsed: return CGRect(x: 0, y: 0, width: size.width, height: height)
        case .overBar, .overPage:
            let card = ChromiumWindowMetrics.card(size: size, sidebar: CGFloat(sidebar))
            return CGRect(x: card.minX, y: card.minY, width: card.width, height: height)
        }
    }

    static func leadingWidth(showsToggle: Bool, start: CGFloat? = nil) -> CGFloat {
        let count: CGFloat = showsToggle ? 4 : 3
        return (start ?? padding) + count * button + (count - 1) * spacing + 6
    }
    /// Where the leading buttons start: after the traffic lights in a normal window.
    static func leadingStart(mode: ChromiumTopStripMode) -> CGFloat { mode == .collapsed ? trafficLights : padding }
    static let trailingWidth: CGFloat = padding + 2 * button + spacing + 6

    /// Space the addresses keep clear at each end: the button clusters, or just the padding when the strip is addresses only.
    static func clearance(mode: ChromiumTopStripMode) -> (leading: CGFloat, trailing: CGFloat) {
        mode == .overPage ? (padding, padding) : (leadingWidth(showsToggle: mode.showsToggle, start: leadingStart(mode: mode)), trailingWidth)
    }

    /// The address mark: a link for a secure page (the full-screen strip), a warning for http, a search mark otherwise.
    static func symbol(_ security: ChromiumAddressSecurity, empty: Bool) -> String {
        if empty { return "magnifyingglass" }
        switch security { case .secure: return "link"; case .insecure: return "exclamationmark.triangle.fill"; case .other: return "magnifyingglass" }
    }
}

/// A pane along the top edge: its page (Chromium browser id) and its share of the page width.
struct ChromiumStripPane: Equatable {
    var page: Int
    var start: Double
    var width: Double
}

/// Where a pane's address sits in the strip (strip-local x).
struct ChromiumStripSlot: Equatable {
    var page: Int
    var x: CGFloat
    var width: CGFloat
}

enum ChromiumStripPanes {
    /// One node of the engine's split tree as NativeShell reports it (node 0 is the root; axis 0 lays children side by side).
    struct Node: Decodable, Equatable {
        var browser: Int
        var axis: Int
        var children: [Int]
        var weights: [Double]
    }

    /// The panes touching the top edge, left to right. A stack contributes only its first child. Malformed trees (bad
    /// indices, cycles, too deep) give no panes, and the caller falls back to the saved split group.
    static func top(nodes: [Node]) -> [ChromiumStripPane] {
        guard !nodes.isEmpty, nodes.count <= 64 else { return [] }
        var result: [ChromiumStripPane] = []
        var valid = true
        func walk(_ index: Int, _ start: Double, _ width: Double, _ depth: Int, _ seen: Set<Int>) {
            guard valid, nodes.indices.contains(index), depth < 8, !seen.contains(index) else { valid = false; return }
            let node = nodes[index]
            if node.children.isEmpty {
                guard node.browser > 0 else { valid = false; return }
                result.append(ChromiumStripPane(page: node.browser, start: start, width: width)); return
            }
            let seen = seen.union([index])
            if node.axis != 0 { walk(node.children[0], start, width, depth + 1, seen); return }
            let raw = node.weights.count == node.children.count ? node.weights : Array(repeating: 1, count: node.children.count)
            let weights = raw.allSatisfy({ $0.isFinite && $0 > 0 }) ? raw : Array(repeating: 1, count: node.children.count)
            let total = weights.reduce(0, +)
            var offset = start
            for (child, weight) in zip(node.children, weights) {
                let share = width * weight / total
                walk(child, offset, share, depth + 1, seen)
                offset += share
            }
        }
        walk(0, 0, 1, 0, [])
        return valid && result.count >= 2 ? result : []
    }

    /// Without the engine's tree: the selected split's live pages side by side, in pane order, equal widths.
    static func fallback(group: [UUID], pages: [ChromiumSidebarSnapshot.Page]) -> [ChromiumStripPane] {
        let ids = group.compactMap { record in pages.first { $0.record == record }?.id }
        guard ids.count >= 2 else { return [] }
        let share = 1.0 / Double(ids.count)
        return ids.enumerated().map { ChromiumStripPane(page: $0.element, start: Double($0.offset) * share, width: share) }
    }

    /// Each pane's address, centred over its pane where it can be, never under the button clusters, never overlapping. A
    /// pane too narrow for a readable address gets none (it is still reachable from the sidebar).
    static func slots(_ panes: [ChromiumStripPane], width: CGFloat, leading: CGFloat, trailing: CGFloat) -> [ChromiumStripSlot] {
        guard width.isFinite, width > 0 else { return [] }
        let rule = ChromiumTopStripRule.self
        var result: [ChromiumStripSlot] = []
        for pane in panes {
            let left = CGFloat(pane.start) * width, right = CGFloat(pane.start + pane.width) * width
            let lo = max(leading, left + rule.paneGap), hi = min(width - trailing, right - rule.paneGap)
            guard hi - lo >= rule.minPill else { continue }
            let center = min(max((left + right) / 2, lo), hi)
            let half = min(rule.maxPill / 2, center - lo, hi - center)
            if 2 * half >= rule.minPill {
                result.append(ChromiumStripSlot(page: pane.page, x: center - half, width: 2 * half))
            } else {
                let w = min(rule.maxPill, hi - lo)
                result.append(ChromiumStripSlot(page: pane.page, x: lo + (hi - lo - w) / 2, width: w))
            }
        }
        return result
    }
}

/// ⌘S (the Toggle Sidebar menu item's binding, which the person may change) and ⌃S toggle the sidebar before the page sees
/// the key. ⌃S is a fixed second key, left alone when another menu item claims it.
enum ChromiumSidebarShortcut {
    static let relevant: NSEvent.ModifierFlags = [.command, .control, .option, .shift]

    /// A menu item's key equivalent as (lowercase key, modifiers); an uppercase letter implies Shift, as AppKit reads it.
    static func normalize(key: String, modifiers: NSEvent.ModifierFlags) -> (key: String, modifiers: NSEvent.ModifierFlags) {
        var flags = modifiers.intersection(relevant)
        if key.count == 1, key != key.lowercased() { flags.insert(.shift) }
        return (key.lowercased(), flags)
    }

    static func toggles(key: String, modifiers: NSEvent.ModifierFlags, isRepeat: Bool,
                        bindingKey: String, bindingModifiers: NSEvent.ModifierFlags, alternateClaimed: Bool) -> Bool {
        guard !isRepeat, key.count == 1 else { return false }
        let pressed = normalize(key: key, modifiers: modifiers)
        guard pressed.modifiers.contains(.command) || pressed.modifiers.contains(.control) else { return false }
        if !bindingKey.isEmpty {
            let binding = normalize(key: bindingKey, modifiers: bindingModifiers)
            if pressed.key == binding.key && pressed.modifiers == binding.modifiers { return true }
        }
        return !alternateClaimed && pressed.key == "s" && pressed.modifiers == [.control]
    }
}

/// NativeShell's key monitor asks this for every ⌘ or ⌃ key-down in a Flare window. `key` is the event's
/// charactersIgnoringModifiers; `bindingKey`/`bindingModifiers` are Toggle Sidebar's current key equivalent.
@_cdecl("FlareSidebarShortcutToggles")
public func flareSidebarShortcutToggles(_ key: UnsafePointer<CChar>?, _ modifiers: UInt, _ isRepeat: Bool,
                                      _ bindingKey: UnsafePointer<CChar>?, _ bindingModifiers: UInt, _ alternateClaimed: Bool) -> Bool {
    guard let key else { return false }
    return ChromiumSidebarShortcut.toggles(key: String(cString: key), modifiers: NSEvent.ModifierFlags(rawValue: modifiers), isRepeat: isRepeat,
                                           bindingKey: bindingKey.map { String(cString: $0) } ?? "",
                                           bindingModifiers: NSEvent.ModifierFlags(rawValue: bindingModifiers), alternateClaimed: alternateClaimed)
}
