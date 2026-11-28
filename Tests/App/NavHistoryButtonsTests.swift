import Foundation

// The top strip's Back and Forward dim from the page's navigation history (source check for the AppKit/CEF side).
@MainActor
func runNavHistoryButtonsTests() {
    func decode(_ extra: String) -> ChromiumSidebarSnapshot.Page? {
        let json = "{\"pages\":[{\"id\":1,\"title\":\"t\",\"displayHost\":\"h\",\"loading\":false,\"canSave\":true\(extra)}],\"selected\":1,\"isPrivate\":false}"
        return (try? JSONDecoder().decode(ChromiumSidebarSnapshot.self, from: Data(json.utf8)))?.pages.first
    }
    let old = decode("")
    check(old != nil && old?.canGoBack == nil && old?.canGoForward == nil, "an older snapshot without history fields still decodes")
    check(old?.canGoBack != false && old?.canGoForward != false, "missing history keeps both buttons enabled")
    let none = decode(",\"canGoBack\":false,\"canGoForward\":true")
    check(none?.canGoBack == false && none?.canGoForward == true, "history fields decode")
    let view = (try? String(contentsOfFile: "App/TopStrip/TopStripView.swift", encoding: .utf8)) ?? ""
    check(view.contains("enabled: page?.canGoBack != false") && view.contains("enabled: page?.canGoForward != false"), "Back and Forward follow the selected page's history")
    let native = (try? String(contentsOfFile: "App/Host/NativeShell.mm", encoding: .utf8)) ?? ""
    check(native.contains("@\"canGoBack\":@(browser->CanGoBack())") && native.contains("@\"canGoForward\":@(browser->CanGoForward())"), "the native owner reports Chromium's history per page")
    let engine = (try? String(contentsOfFile: "App/Host/Main.mm", encoding: .utf8)) ?? ""
    check(engine.contains("OnLoadingStateChange(CefRefPtr<CefBrowser> browser, bool, bool, bool) override { UpdateNative(browser); }"), "a loading-state change refreshes the snapshot")
}
