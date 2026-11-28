import Foundation

// Library, start page and menu fixes. Windowless: pure action JSON, copy,
// message tone, the start page's HTML, and a source guard that a control hidden until hover can no longer be clicked unseen.
@MainActor
func runLibraryStartPageTests() {
    // Folder rows are live: the payload is the sidebar's own toggleFolder with the folder's id, and the Library stays open.
    let folder = UUID()
    let payload = (try? JSONSerialization.jsonObject(with: LibraryActions.data("toggleFolder", folder: folder))) as? [String: String]
    check(payload == ["operation": "toggleFolder", "folder": folder.uuidString], "toggleFolder carries the folder's id")
    var sent: [(Data, Bool)] = []
    LibraryBoardActions { data, leaves in sent.append((data, leaves)) }.toggleFolder(folder)
    check(sent.count == 1 && sent[0].0 == LibraryActions.data("toggleFolder", folder: folder) && sent[0].1 == false, "a folder toggle sends once and does not close the Library")
    check(LibraryActions.data("beginNewSpace") == LibraryActions.data("beginNewSpace", folder: nil), "no folder, no field")

    // One search placeholder everywhere.
    check(LibrarySearchField.placeholder(for: "Archived Tabs") == "Search archived tabs", "placeholder reads like the standalone windows")
    check(LibraryRoute.rail.allSatisfy { !LibrarySearchField.placeholder(for: LibraryRoute.railTitle($0)).contains("…") }, "no rail section's placeholder ends in an ellipsis")

    // Notices carry a severity: a glyph, a spoken word and a tint per kind.
    let kinds: [PanelNoticeKind] = [.error, .warning, .success, .info]
    check(Set(kinds.map(LibraryNotice.symbol)).count == 4 && Set(kinds.map(LibraryNotice.spoken)).count == 4, "each notice kind has its own glyph and spoken word")
    check(LibraryNotice.spoken(.error) == "Error" && LibraryNotice.spoken(.warning) == "Warning", "VoiceOver hears the severity first")

    // Start page: the search field is named like its placeholder; hover motion is eased and off under Reduce Motion.
    let page = FlareStartPage.html(engine: .duckDuckGo, favorites: [], theme: nil, scheme: nil)
    check(page.contains("aria-label=\"\(FlareStartPage.searchPlaceholder)\""), "the search field's accessible name is its placeholder")
    check(page.contains(".dot{transition:transform .12s ease-out}"), "the favourite tile's tilt is eased")
    check(page.contains("@media (prefers-reduced-motion:reduce)") && page.contains("transform:none"), "Reduce Motion removes the tilt")

    // Source guard: a control faded out until hover must also be out of reach (no click, no VoiceOver focus) while hidden.
    let hidden = ["App/Library/LibraryArchivePage.swift", "App/Library/MediaLibraryView.swift", "App/Library/LibraryDownloadsPage.swift"]
    for path in hidden {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { check(false, "\(path) is readable"); continue }
        let lines = text.components(separatedBy: "\n")
        check(!text.contains("0.0001"), "\(path) hides nothing at an opacity that still receives clicks")
        for (index, line) in lines.enumerated() where line.contains("hover.on ? 1 : 0)") || line.contains("hown ? 1 : 0)") {
            let near = lines[index...min(index + 2, lines.count - 1)].joined(separator: " ")
            check(near.contains("allowsHitTesting"), "\(path):\(index + 1) a control hidden until hover is not hit-testable")
            check(near.contains("accessibilityHidden"), "\(path):\(index + 1) a control hidden until hover is hidden from VoiceOver")
        }
    }
}
