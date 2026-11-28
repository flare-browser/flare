import Foundation

func runWindowsPlanTests() {
    typealias W = WindowsPlan
    check(W.canMoveToNewWindow(isPrivate: false, address: "https://example.com", pageCount: 2), "windows: a web page of a Space with other tabs can move")
    check(!W.canMoveToNewWindow(isPrivate: true, address: "https://example.com", pageCount: 2), "windows: a private page never moves")
    check(!W.canMoveToNewWindow(isPrivate: false, address: "https://example.com", pageCount: 1), "windows: the Space's last tab stays")
    check(!W.canMoveToNewWindow(isPrivate: false, address: nil, pageCount: 3), "windows: a page with no web address cannot move")
    check(!W.canMoveToNewWindow(isPrivate: false, address: "https://example.com", pageCount: 0), "windows: no pages means nothing to move")
}
