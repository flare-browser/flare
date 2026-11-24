import SwiftUI
import AppKit
import Combine

/// What the bar draws: nothing while the find model is hidden.
private struct ChromiumPanelFindContent: View {
    @ObservedObject var find: FindModel
    var body: some View {
        if find.isVisible { FindBar(find: find, tabStepsMatches: true, keyboardControls: true) } else { Color.clear.frame(width: 0, height: 0) }
    }
}

/// The same find bar and model as Flare's own window (`FindBar`, `FindModel`, `ChromiumFindPage`), hosted in an AppKit view
/// so Peek, Quick Windows and the attached-panel layout can place it over their page. The native side supplies the
/// searches (`send`), owns placement (`changed`) and feeds Chromium's answers back.
@MainActor
final class ChromiumPanelFind {
    let find = FindModel()
    let page = ChromiumFindPage()
    let view: NSHostingView<AnyView>
    private var observer: AnyCancellable?
    private let changed: () -> Void

    init(send: @escaping (ChromiumFindRequest) -> Void, hasPage: @escaping () -> Bool, changed: @escaping () -> Void) {
        self.changed = changed
        view = NSHostingView(rootView: AnyView(EmptyView()))
        view.rootView = AnyView(ChromiumPanelFindContent(find: find))
        view.isHidden = true
        view.autoresizingMask = [.minXMargin, .minYMargin]
        find.host = page
        page.hasPage = hasPage
        page.askPageEnabled = { false }
        page.send = send
        page.late = { [weak self] in self?.find.adopt($0) }
        observer = find.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.relayout() }
        }
    }

    /// The bar's size follows its content ("No matches", the match count); the host decides where it sits.
    private func relayout() {
        view.isHidden = !find.isVisible
        if find.isVisible {
            let size = view.fittingSize
            if size.width > 0, size.height > 0 { view.setFrameSize(size) }
        }
        changed()
    }

    /// Returns false for an action this bar does not know.
    func perform(_ action: String) -> Bool {
        switch action {
        case "show": find.show()
        case "next": find.next()
        case "previous": find.previous()
        case "selection": find.useSelection()
        case "close": find.close()
        default: return false
        }
        return true
    }
}

private func panelFind(_ handle: UnsafeMutableRawPointer?) -> ChromiumPanelFind? {
    guard Thread.isMainThread, let handle else { return nil }
    return Unmanaged<ChromiumPanelFind>.fromOpaque(handle).takeUnretainedValue()
}

@_cdecl("FlarePanelFindCreate")
public func flarePanelFindCreate(_ context: UnsafeMutableRawPointer?,
                               _ send: @convention(c) (UnsafeMutableRawPointer?, UnsafePointer<CChar>, UnsafePointer<CChar>?, Bool, Bool) -> Void,
                               _ hasPage: @convention(c) (UnsafeMutableRawPointer?) -> Bool,
                               _ changed: @convention(c) (UnsafeMutableRawPointer?) -> Void) -> UnsafeMutableRawPointer? {
    guard Thread.isMainThread else { return nil }
    return MainActor.assumeIsolated {
        let bar = ChromiumPanelFind(
            send: { request in
                switch request {
                case .find(let text, let backwards, let restart): text.withCString { send(context, "find", $0, backwards, restart) }
                case .stop: send(context, "stop", nil, false, false)
                case .selection: send(context, "selection", nil, false, false)
                case .focusPage: send(context, "focusPage", nil, false, false)
                case .askPage: break
                }
            },
            hasPage: { hasPage(context) },
            changed: { changed(context) })
        return Unmanaged.passRetained(bar).toOpaque()
    }
}

@_cdecl("FlarePanelFindView")
public func flarePanelFindView(_ handle: UnsafeMutableRawPointer?) -> UnsafeMutableRawPointer? {
    MainActor.assumeIsolated { panelFind(handle).map { Unmanaged.passUnretained($0.view).toOpaque() } }
}

@_cdecl("FlarePanelFindVisible")
public func flarePanelFindVisible(_ handle: UnsafeMutableRawPointer?) -> Bool {
    MainActor.assumeIsolated { panelFind(handle)?.find.isVisible ?? false }
}

@_cdecl("FlarePanelFindAction")
public func flarePanelFindAction(_ handle: UnsafeMutableRawPointer?, _ action: UnsafePointer<CChar>?) -> Bool {
    guard let action else { return false }
    return MainActor.assumeIsolated { panelFind(handle)?.perform(String(cString: action)) ?? false }
}

@_cdecl("FlarePanelFindResult")
public func flarePanelFindResult(_ handle: UnsafeMutableRawPointer?, _ count: Int32, _ ordinal: Int32, _ final: Bool) -> Bool {
    MainActor.assumeIsolated {
        guard let bar = panelFind(handle) else { return false }
        bar.page.result(count: Int(count), ordinal: Int(ordinal), final: final)
        return true
    }
}

@_cdecl("FlarePanelFindSelection")
public func flarePanelFindSelection(_ handle: UnsafeMutableRawPointer?, _ text: UnsafePointer<CChar>?) -> Bool {
    MainActor.assumeIsolated {
        guard let bar = panelFind(handle) else { return false }
        bar.page.selection(text.map { String(cString: $0) } ?? "")
        return true
    }
}

@_cdecl("FlarePanelFindDestroy")
public func flarePanelFindDestroy(_ handle: UnsafeMutableRawPointer?) {
    guard Thread.isMainThread, let handle else { return }
    MainActor.assumeIsolated {
        let bar = Unmanaged<ChromiumPanelFind>.fromOpaque(handle).takeRetainedValue()
        bar.view.removeFromSuperview()
    }
}
