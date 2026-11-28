import AppKit
import Foundation
import SwiftUI

// Developer Mode bar : a slim Space-themed bar across the top of the page card while the selected page is served from a
// local development host, with one-click Clear Cache & Reload, Hard Reload, Copy URL, Inspect Element and Console. Pure rules
// here; the strip model (TopStripView.swift) owns where it shows and the dismissed hosts. No @State; macOS 13.

/// Whether an address is a local development host: IPv4 loopback (127.0.0.0/8), IPv6 ::1, localhost, *.localhost, *.local.
enum DeveloperHost {
    /// The lowercase host of an http(s) address, without brackets or a trailing dot; nil for anything else.
    static func host(of address: String?) -> String? {
        guard let address, let url = URL(string: address), let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https",
              var host = url.host?.lowercased() else { return nil }
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        return host.isEmpty ? nil : host
    }

    static func isLocal(host: String) -> Bool {
        var host = host.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        while host.hasSuffix(".") { host.removeLast() }
        if host == "localhost" || host.hasSuffix(".localhost") { return !host.hasPrefix(".") }
        if host.hasSuffix(".local") { return host.count > ".local".count && !host.hasPrefix(".") }
        var v4 = in_addr()
        if inet_pton(AF_INET, host, &v4) == 1 { return UInt32(bigEndian: v4.s_addr) >> 24 == 127 }
        var v6 = in6_addr()
        if inet_pton(AF_INET6, host, &v6) == 1 {
            return withUnsafeBytes(of: &v6) { Array($0) } == [UInt8](repeating: 0, count: 15) + [1]
        }
        return false
    }

    static func isLocal(address: String?) -> Bool { host(of: address).map(isLocal(host:)) ?? false }
}

enum DeveloperBarAction: CaseIterable, Equatable {
    case clearCacheReload, hardReload, copyURL, inspect, console

    var title: String {
        switch self {
        case .clearCacheReload: return "Clear Cache & Reload"
        case .hardReload: return "Hard Reload"
        case .copyURL: return "Copy URL"
        case .inspect: return "Inspect Element"
        case .console: return "Console"
        }
    }
    var symbol: String {
        switch self {
        case .clearCacheReload: return "trash"
        case .hardReload: return "arrow.clockwise"
        case .copyURL: return "link"
        case .inspect: return "cursorarrow.rays"
        case .console: return "terminal"
        }
    }
    /// The native shell's existing operations (NativeShell.mm): `clearSiteData`, `command` and `copyPageLink`.
    var request: DeveloperBarRequest {
        switch self {
        case .clearCacheReload: return .init(operation: "clearSiteData", name: "cache")
        case .hardReload: return .init(operation: "command", command: "IDC_RELOAD_BYPASSING_CACHE")
        case .copyURL: return .init(operation: "copyPageLink", name: "address")
        case .inspect: return .init(operation: "command", command: "IDC_DEV_TOOLS_INSPECT")
        case .console: return .init(operation: "command", command: "IDC_DEV_TOOLS_CONSOLE")
        }
    }
}

struct DeveloperBarRequest: Encodable, Equatable {
    var operation: String
    var command: String? = nil
    var name: String? = nil
}

enum DeveloperModeBarRule {
    static let height: CGFloat = 26

    /// The host to show the bar for, or nil: the setting is off, the page is not a local development host, or its host was dismissed.
    static func host(url: String?, enabled: Bool, dismissed: Set<String>) -> String? {
        guard enabled, let host = DeveloperHost.host(of: url), DeveloperHost.isLocal(host: host), !dismissed.contains(host) else { return nil }
        return host
    }

    /// The bar's area in the host view (top-left origin): across the top of the page, under the page bar when that is drawn.
    static func frame(size: CGSize, sidebar: Double, toolbarVisible: Bool, immersive: Bool, hidden: ChromiumWindowMetrics.HiddenChrome? = nil) -> CGRect? {
        guard sidebar.isFinite, sidebar >= 0 else { return nil }
        let page = ChromiumWindowMetrics.page(size: size, sidebar: CGFloat(sidebar), bar: toolbarVisible, immersive: immersive, hidden: hidden)
        guard page.width > 0, page.height >= height else { return nil }
        return CGRect(x: page.minX, y: page.minY, width: page.width, height: height)
    }
}

extension ChromiumTopStripModel {
    var developerHost: String? {
        guard sidebar != nil, !covered else { return nil }
        let selected = page.snapshot.pages.first { $0.id == page.snapshot.selected }
        return DeveloperModeBarRule.host(url: selected?.url, enabled: layout?.developerModeBar != false, dismissed: dismissedHosts)
    }
    func developerFrame(size: CGSize) -> CGRect? {
        guard developerHost != nil, let sidebar else { return nil }
        return DeveloperModeBarRule.frame(size: size, sidebar: sidebar, toolbarVisible: layout?.toolbarVisible ?? true,
                                          immersive: ChromiumWindowMetrics.isImmersive(fullScreen: fullScreen, sidebar: sidebar), hidden: pageInsets)
    }
    func perform(_ action: DeveloperBarAction) {
        guard let bytes = try? JSONEncoder().encode(action.request), let text = String(data: bytes, encoding: .utf8) else { return }
        text.withCString { page.action($0, Unmanaged.passUnretained(page.context).toOpaque()) }
    }
    /// The page moves back up at once: the shell lays it out again on this notification (NativeShell.mm).
    func dismissDeveloperBar() {
        guard let host = developerHost else { return }
        dismissedHosts.insert(host)
        NotificationCenter.default.post(name: Notification.Name("FlareDeveloperBarChanged"), object: nil)
    }
}

struct ChromiumDeveloperModeBar: View {
    @ObservedObject var strip: ChromiumTopStripModel
    @ObservedObject var model: ChromiumSidebarModel
    let size: CGSize
    let rect: CGRect
    var body: some View {
        ZStack(alignment: .topLeading) {
            ZStack {
                ChromiumWorkspaceBackground(theme: model.chromeTheme).id(model.themeRevision)
                ChromiumThemeScrim(theme: model.chromeTheme)
            }
            .frame(width: size.width, height: size.height)
            .mask(Rectangle().frame(width: rect.width, height: rect.height).offset(x: rect.minX, y: rect.minY)
                .frame(width: size.width, height: size.height, alignment: .topLeading))
            .allowsHitTesting(false).accessibilityHidden(true)
            ChromiumDeveloperModeContent(strip: strip, host: strip.developerHost ?? "")
                .frame(width: rect.width, height: rect.height)
                .offset(x: rect.minX, y: rect.minY)
        }
        .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
}

/// The bar is 26 pt tall (`DeveloperModeBarRule.height`, which the page's inset follows), so its controls are 24 pt: the
/// largest target that fits without changing the layout, and the least any control may be.
private enum ChromiumDeveloperBarMetric { static let target: CGFloat = 24 }

private struct ChromiumDeveloperModeContent: View {
    @ObservedObject var strip: ChromiumTopStripModel
    let host: String
    @StateObject private var copied = Flag()
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "hammer.fill").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.secondary).accessibilityHidden(true)
            Text("Developer Mode").font(.system(size: 11, weight: .semibold)).lineLimit(1)
            Text(host).font(.system(size: 11)).foregroundStyle(Color.secondary).lineLimit(1).truncationMode(.middle).padding(.leading, 4)
            Spacer(minLength: 8)
            ForEach(DeveloperBarAction.allCases, id: \.self) { action in
                ChromiumDeveloperBarButton(action: action, done: action == .copyURL && copied.on) { run(action) }
            }
            ChromiumDeveloperBarDismiss { strip.dismissDeveloperBar() }
        }
        .padding(.horizontal, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.primary.opacity(FlareChrome.divider(scheme) * 0.6)).frame(height: 0.5) }
        .accessibilityElement(children: .contain).accessibilityLabel("Developer Mode bar")
    }
    private func run(_ action: DeveloperBarAction) {
        strip.perform(action)
        guard action == .copyURL else { return }
        copied.on = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            copied.on = false
        }
    }
}

private struct ChromiumDeveloperBarButton: View {
    let action: DeveloperBarAction
    let done: Bool
    let run: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        Button(action: run) {
            HStack(spacing: 4) {
                Image(systemName: done ? "checkmark" : action.symbol).font(.system(size: 10, weight: .semibold))
                Text(done ? "Copied" : action.title).font(.system(size: 11, weight: .medium)).lineLimit(1)
            }
            .padding(.horizontal, 7).frame(height: ChromiumDeveloperBarMetric.target)
            .background(RoundedRectangle(cornerRadius: 5, style: .continuous).fill(Color.primary.opacity(hover.on ? (scheme == .dark ? 0.12 : 0.08) : 0)))
            .contentShape(Rectangle())
        }
        .buttonStyle(FlarePressStyle()).flareFocusRing(radius: 5)
        .onHover { hover.on = $0 }
        .animation(FlareMotion.hover(reduced), value: hover.on)
        .help(done ? "Copied" : action.title).accessibilityLabel(done ? "Copied" : action.title)
        .accessibilityValue(done ? "The page address is on the clipboard" : "")
    }
}

private struct ChromiumDeveloperBarDismiss: View {
    let run: () -> Void
    @StateObject private var hover = Flag()
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        Button(action: run) {
            Image(systemName: "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(Color.secondary)
                .frame(width: ChromiumDeveloperBarMetric.target, height: ChromiumDeveloperBarMetric.target)
                .background(Circle().fill(Color.primary.opacity(hover.on ? (scheme == .dark ? 0.12 : 0.08) : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(FlarePressStyle()).flareFocusRing(radius: 10)
        .onHover { hover.on = $0 }
        .padding(.leading, 4)
        .help("Hide for this site").accessibilityLabel("Hide Developer Mode bar for this site")
    }
}
