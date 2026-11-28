import Foundation

// Windowless: the Site Style JavaScript editor's draft and save path, the automatic Picture in Picture setting and
// the restored paused download wording, asked through the real layout bridge. Nothing here opens Chromium.

func runBoostScriptEditorTests(ask: (String, [String: Any]) -> [String: Any]) {
    // Draft: JavaScript is part of what is dirty and what reset restores.
    var draft = ChromiumBoostDraft(boost: UUID(), name: "B", site: "https://example.com", css: "a{}", js: "console.log(1)", hasScript: true)
    check(!draft.isDirty && draft.js == "console.log(1)", "an opened Site Style carries its JavaScript and is not dirty")
    draft.js = "console.log(2)"
    check(draft.isDirty, "editing the JavaScript makes the draft dirty")
    draft.reset()
    check(!draft.isDirty && draft.js == "console.log(1)", "reset restores the JavaScript")

    // Save path: a new Site Style keeps its JavaScript (off until its own switch), an edit without js keeps it, an edit with js replaces it.
    let created = ask("saveBoost", ["name": "Scripted", "url": "https://example.com", "css": "a{}", "js": "document.title='x'"])
    guard let id = created["id"] as? String else { check(false, "a Site Style with JavaScript can be saved"); return }
    func entry() -> [String: Any]? { (ask("listBoosts", [:])["boosts"] as? [[String: Any]])?.first { $0["id"] as? String == id } }
    check(entry()?["js"] as? String == "document.title='x'" && entry()?["hasScript"] as? Bool == true && entry()?["runsScript"] as? Bool == false,
          "the saved JavaScript is listed and does not run until its switch is on")
    _ = ask("saveBoost", ["id": id, "name": "Scripted", "url": "https://example.com", "css": "b{}"])
    check(entry()?["js"] as? String == "document.title='x'", "saving without JavaScript keeps what the Site Style has")
    _ = ask("saveBoost", ["id": id, "name": "Scripted", "url": "https://example.com", "css": "b{}", "js": "document.title='y'"])
    check(entry()?["js"] as? String == "document.title='y'", "saving with JavaScript replaces it")
    check((ask("saveBoost", ["id": id, "name": "Scripted", "url": "https://example.com", "css": "b{}", "js": "a\u{0}b"])["ok"] as? Bool) != true, "JavaScript with a NUL is refused")

    // Automatic Picture in Picture: on by default, switchable, and read back per site.
    check((ask("powerups", [:])["powerups"] as? [String: Bool])?["autoPiP"] == true, "automatic Picture in Picture starts on, as in the WebKit app")
    func allowed() -> Bool? { (ask("sitePermissions", ["url": "https://video.example.com/watch"])["sitePermissions"] as? [String: Any])?["automaticPiP"] as? Bool }
    check(allowed() == true, "a site follows the app setting")
    _ = ask("setPowerup", ["name": "autoPiP", "select": false])
    check(allowed() == false, "turning the setting off turns it off for sites with no choice of their own")
    _ = ask("setPowerup", ["name": "autoPiP", "select": true])

    // A download paused at quit comes back interrupted and retryable.
    check(ChromiumDownloadLedger.pausedAtQuitDetail == "Interrupted — Retry", "a restored paused download says Interrupted — Retry")
}
