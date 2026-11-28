import Foundation

/// The page a New Private Window starts on. Chromium's own new tab page (`chrome://new-tab-page/`) is refused in an
/// off-the-record profile (ERR_INVALID_URL), so the native shell asks for this Flare-owned `data:` page there instead. Dark
/// and light follow the system through `prefers-color-scheme`; nothing in it loads from the network.
enum FlareIncognitoStartPage {
    static let title = "Incognito"
    static let explanation = "Flare won’t save your history, cookies or site data from this window once you close it."
    static let hint = "Press ⌘L to search or type an address."

    static let html = """
    <!doctype html><html lang="en"><head><meta charset="utf-8"><title>\(title)</title>
    <meta name="viewport" content="width=device-width,initial-scale=1">
    <style>
    :root{color-scheme:light dark;--bg:#f5f5f7;--ink:#1d1d1f;--sub:#4b4b50;--card:#ffffff;--line:rgba(0,0,0,.12)}
    @media (prefers-color-scheme:dark){:root{--bg:#1c1c1f;--ink:#f5f5f7;--sub:#c4c4ca;--card:#2a2a2e;--line:rgba(255,255,255,.16)}}
    html,body{height:100%;margin:0}
    body{display:flex;align-items:center;justify-content:center;background:var(--bg);color:var(--ink);font:15px -apple-system,system-ui,sans-serif}
    main{max-width:420px;padding:28px 32px;border:1px solid var(--line);border-radius:14px;background:var(--card)}
    h1{margin:0 0 8px;font-size:22px;font-weight:600}
    p{margin:0 0 10px;line-height:1.45;color:var(--sub)}
    p.hint{margin:14px 0 0;color:var(--ink);font-weight:500}
    </style></head><body><main><h1>\(title)</h1><p>\(explanation)</p><p class="hint">\(hint)</p></main></body></html>
    """

    /// The address to load (base64, so no character of the page needs escaping).
    static var url: String { "data:text/html;charset=utf-8;base64," + Data(html.utf8).base64EncodedString() }

    /// What a window of this kind loads for a new tab page: Chromium's for a normal profile, this page for a private one.
    static func newTabAddress(isPrivate: Bool) -> String { isPrivate ? url : "chrome://new-tab-page/" }
}

/// For the native shell, which picks the creation URL of a window by its request context (free with FlareLayoutFreeString).
@_cdecl("FlareLayoutNewTabAddress")
public func flareLayoutNewTabAddress(_ isPrivate: Bool) -> UnsafeMutablePointer<CChar>? { strdup(FlareIncognitoStartPage.newTabAddress(isPrivate: isPrivate)) }
