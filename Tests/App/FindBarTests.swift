import Foundation
import AppKit
import SwiftUI

// Windowless. Nothing here opens Chromium, the network or the user's clipboard, and everything persisted lives under `root`.

@MainActor
func runFindBarTests(root: URL) {
    runFindSeamTests()
    runFindBridgeTests()
}

// The shared FindModel over the Chromium page. A recorder stands in for the native shell: it keeps what the
// bar asked for and answers as `CefFindHandler::OnFindResult` would.
@MainActor
private func runFindSeamTests() {
    let page = ChromiumFindPage()
    let find = FindModel()
    var sent: [ChromiumFindRequest] = []
    var hasPage = true, askOn = false
    page.send = { sent.append($0) }
    page.hasPage = { hasPage }
    page.askPageEnabled = { askOn }
    page.late = { find.adopt($0) }
    page.patience = .milliseconds(150)
    find.host = page
    func settle(_ condition: @autoclosure @escaping () -> Bool) -> Bool { spin(timeout: 3, until: condition) }
    func answer(_ count: Int, _ ordinal: Int, final: Bool = true) { page.result(count: count, ordinal: ordinal, final: final) }

    find.show()
    check(find.isVisible && sent.isEmpty && find.status == .idle, "opening the bar with no text searches nothing")
    find.setQuery("flare")
    check(settle(sent == [.find(text: "flare", backwards: false, restart: true)]), "typing starts a new search from the page's selection")
    answer(2, 0, final: false)
    check(find.status == .idle && find.position.label == nil, "a count that is still growing is not shown")
    answer(3, 1)
    check(settle(find.status == .found) && find.position.label == "1 of 3", "the engine's count and highlighted match become the label")

    sent = []
    find.next()
    check(settle(sent == [.find(text: "flare", backwards: false, restart: false)]), "next asks for the same search's next match")
    answer(3, 2)
    check(settle(find.position.label == "2 of 3"), "the label follows the engine's position")
    sent = []
    find.previous()
    check(settle(sent == [.find(text: "flare", backwards: true, restart: false)]), "previous searches backwards")
    answer(3, 1)
    _ = settle(find.position.label == "1 of 3")
    find.previous(); _ = settle(sent.count == 2); answer(3, 3)
    check(settle(find.position.label == "3 of 3"), "previous from the first match wraps to the last, as the engine reports it")
    find.next(); _ = settle(sent.count == 3); answer(3, 1)
    check(settle(find.position.label == "1 of 3"), "next from the last match wraps to the first")

    // Two quick moves: the first wait ends when the second starts, and the answer that arrives after the bar stopped
    // waiting still moves the label.
    sent = []
    find.next(); find.next()
    check(settle(sent.count == 2), "two quick moves are both sent")
    answer(3, 2); answer(3, 3)
    check(settle(find.position.label == "3 of 3"), "an answer that arrives after the wait ended still sets the position")

    sent = []
    find.setQuery("zebra")
    _ = settle(sent.count == 1)
    answer(0, 0)
    check(settle(find.status == .notFound) && find.position.label == nil, "no matches reads as not found, with no label")

    // A slow answer cannot overwrite a newer search.
    sent = []
    find.setQuery("a"); find.setQuery("ab")
    check(settle(sent.count == 2), "each change of text is a new search")
    answer(7, 1)
    check(settle(find.status == .found) && find.query == "ab" && find.position.label == "1 of 7", "only the newest search's answer is shown")

    sent = []
    find.setQuery("quiet")
    check(settle(sent.count == 1) && settle(find.status == .notFound), "a search the page never answers ends as not found")

    // ⌘F again on the same text is sent as a restart; the shell answers it with the match Chromium already has (see findRequest).
    find.setQuery("flare"); _ = settle(sent.last == .find(text: "flare", backwards: false, restart: true)); answer(3, 2)
    _ = settle(find.position.label == "2 of 3")
    sent = []
    find.show()
    check(settle(sent == [.find(text: "flare", backwards: false, restart: true)]), "opening the bar again repeats the search as a restart")
    answer(3, 2)
    check(settle(find.position.label == "2 of 3"), "and stays on the match the engine kept")

    sent = []
    find.tabChanged()
    check(sent == [.stop] && find.status == .idle && find.position.label == nil && find.isVisible && find.query == "flare",
          "another page ends the search on the old one and keeps the bar and its text")
    answer(9, 9)
    check(find.status == .idle && find.position.label == nil, "an answer after the search ended is ignored")

    sent = []
    find.close()
    check(!find.isVisible && sent == [.stop, .focusPage], "closing ends the search, clears its highlight and returns the keyboard to the page")
    find.close()
    check(sent.count == 2, "closing a closed bar does nothing")

    // ⌘E: the page's selection becomes the search.
    sent = []
    find.useSelection()
    check(settle(sent == [.selection]), "Use Selection for Find asks the page for its selection")
    page.selection("  chosen words \n")
    check(settle(find.isVisible && find.query == "chosen words") && settle(sent.last == .find(text: "chosen words", backwards: false, restart: true)),
          "the trimmed selection opens the bar and is searched")
    answer(1, 1); _ = settle(find.status == .found)
    sent = []
    find.useSelection(); _ = settle(sent == [.selection])
    page.selection("   ")
    check(settle(sent.count == 1) && find.query == "chosen words", "an empty selection changes nothing")
    find.useSelection(); _ = settle(sent.count == 2)
    page.selection(String(repeating: "x", count: 900))
    check(settle(find.query.count == 500), "a long selection is cut to 500 characters, as in the WebKit app")

    // Ask on Page carries the text as a draft and closes the bar.
    check(!find.canAskPage, "Ask on Page is not offered while the Powerup is off")
    askOn = true
    find.setQuery("why"); _ = settle(sent.last == .find(text: "why", backwards: false, restart: true))
    sent = []
    find.askPage()
    check(!find.isVisible && sent.last == .askPage(draft: "why") && sent.contains(.stop), "Ask on Page closes the bar and carries its text as the draft")

    // No page to search.
    hasPage = false
    sent = []
    find.show(); find.setQuery("nothing")
    check(sent.isEmpty && find.status == .idle, "with no page selected nothing is searched")
    find.close()

    check(ChromiumFindPage.outcome(count: -1, ordinal: -1) == FindOutcome(found: false, position: FindPosition(count: 0, index: 0)), "a negative count is no match")
    check(ChromiumFindPage.outcome(count: 4, ordinal: 9).position?.label == "4 of 4" && ChromiumFindPage.outcome(count: 4, ordinal: 0).position?.label == nil,
          "a position beyond the count is clamped, and matches with none highlighted show no label")
    check(ChromiumFindPage.outcome(count: 2400, ordinal: 3).position?.label == "3 of 1000+", "a very large count uses the WebKit app's 1000+ label")
}

// The entry points the native shell calls, through the real sidebar host. Its action callback is a C function,
// so what the view asked for is kept in a global.
private nonisolated(unsafe) var findActions: [[String: Any]] = []

@MainActor
private func runFindBridgeTests() {
    findActions = []
    let box = NSObject()
    guard let host = flareSidebarCreate(Unmanaged.passUnretained(box).toOpaque(), { request, _ in
        guard let request, let object = try? JSONSerialization.jsonObject(with: Data(String(cString: request).utf8)) as? [String: Any] else { return }
        if object["operation"] as? String == "find" { findActions.append(object) }
    }) else { check(false, "the sidebar host is created for the find checks"); return }
    defer { Unmanaged<NSView>.fromOpaque(host).release() }
    func state() -> [String: Any] {
        guard let text = flareSidebarFindState(host) else { return [:] }
        defer { free(text) }
        return (try? JSONSerialization.jsonObject(with: Data(String(cString: text).utf8)) as? [String: Any]) ?? [:]
    }
    func find(_ action: String, _ text: String? = nil) -> Bool {
        if let text { return text.withCString { raw in action.withCString { flareSidebarFind(host, $0, raw) } } }
        return action.withCString { flareSidebarFind(host, $0, nil) }
    }
    func update(selected: Int, pages: [Int]) -> Bool {
        let snapshot: [String: Any] = ["pages": pages.map { ["id": $0, "title": "Page \($0)", "displayHost": "example.com", "loading": false, "canSave": true] },
                                       "selected": selected, "isPrivate": false]
        let data = try! JSONSerialization.data(withJSONObject: snapshot)
        return data.withUnsafeBytes { flareSidebarUpdate(host, $0.bindMemory(to: UInt8.self).baseAddress, data.count) }
    }
    check(!find("show") && state()["visible"] as? Bool == false, "an attached side panel has no find bar: Chrome's own keeps the command")
    check(flareSidebarSetWindowFrame(host, 240) && update(selected: 7, pages: [7, 8]), "Flare's own window with two pages is set up")
    check(find("show") && state()["visible"] as? Bool == true, "⌘F opens Flare's find bar in Flare's own window")
    check(!find("unknown"), "an unknown find action is refused")
    check(find("query", "needle") && spin(timeout: 3, until: { findActions.count == 1 }), "typing reaches the shell as a find request")
    let request = findActions.first ?? [:]
    check(request["kind"] as? String == "find" && request["name"] as? String == "needle" && request["backwards"] as? Bool == false && request["restart"] as? Bool == true,
          "the request names the text, the direction and that it is a new search")
    check(flareSidebarFindResult(host, 12, 3, true) && spin(timeout: 3, until: { state()["label"] as? String == "3 of 12" }), "the engine's answer shows as 3 of 12")
    check(state()["status"] as? String == "found" && state()["count"] as? Int == 12 && state()["index"] as? Int == 3, "the reported state carries the count and the index")
    check(find("previous") && spin(timeout: 3, until: { findActions.count == 2 }) && findActions.last?["backwards"] as? Bool == true && findActions.last?["restart"] as? Bool == false,
          "⇧⌘G asks for the previous match of the same search")
    _ = flareSidebarFindResult(host, 12, 2, true)
    check(spin(timeout: 3, until: { state()["label"] as? String == "2 of 12" }), "and the label follows")

    // Selecting another page ends the search on the page that was searched.
    findActions = []
    check(update(selected: 8, pages: [7, 8]) && findActions.map { $0["kind"] as? String } == ["stop"] && state()["status"] as? String == "idle" && state()["visible"] as? Bool == true,
          "selecting another page stops the search and keeps the bar open")
    findActions = []
    check(find("selection") && spin(timeout: 3, until: { findActions.first?["kind"] as? String == "selection" }), "⌘E asks the shell for the page's selection")
    check("picked".withCString { flareSidebarFindSelection(host, $0) } && spin(timeout: 3, until: { state()["query"] as? String == "picked" }), "the selection becomes the bar's text")
    findActions = []
    check(find("close") && state()["visible"] as? Bool == false && findActions.map { $0["kind"] as? String } == ["stop", "focusPage"],
          "Escape closes the bar, ends the search and gives the keyboard back to the page")
    check(!find("query", "late"), "typing into a closed bar is refused")

    // Placement: the bar belongs to the page's top trailing corner (the WebKit app's overlay alignment).
    let page = state()["page"] as? [Double] ?? []
    let expected = ChromiumWindowMetrics.page(size: Unmanaged<NSView>.fromOpaque(host).takeUnretainedValue().bounds.size, sidebar: 240)
    check(page.count == 4 && page[0] == Double(expected.minX) && page[1] == Double(expected.minY), "the bar is placed in the page's rect, below Flare's page bar")
}
