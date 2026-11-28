import Foundation

// Library Archive restore failures are surfaced, and disabled icon buttons dim without a hover plate.

@MainActor
func runArchiveRestoreTests() {
    func entry(_ title: String) -> ArchivedTab {
        ArchivedTab(id: UUID(), url: "https://g2.example/\(title)", title: title, archivedAt: Date(), lastActiveAt: Date(),
                    workspaceID: UUID(), workspaceName: "Home", reason: .closed)
    }
    let kept = entry("Kept"), gone = entry("Gone")
    check(ArchivePageLogic.restoreProblem(gone.id, archive: [kept]) == nil, "a restored entry leaves no notice")
    check(ArchivePageLogic.restoreProblem(kept.id, archive: nil) == nil, "an unknown archive is not reported as a failure")
    check(ArchivePageLogic.restoreProblem(kept.id, archive: [kept, gone])?.contains("Kept") == true, "an entry still archived is reported by title")

    // The model reads the result back from the owner after the action.
    var archive = [kept, gone]
    var acted: [Data] = []
    let data = { ChromiumLibraryData(spaces: [], current: UUID(), profiles: [], themes: [:], archived: archive) }
    let model = LibraryModel(section: .archive, data: data(), load: { data() }, act: { payload in
        acted.append(payload)
        // The owner restores "Gone" and refuses "Kept".
        if let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any], object["record"] as? String == gone.id.uuidString.lowercased() || object["record"] as? String == gone.id.uuidString {
            archive.removeAll { $0.id == gone.id }
        }
    })
    model.restoreArchived(kept.id)
    check(acted.count == 1 && model.archiveProblem?.contains("Kept") == true, "a refused restore shows a notice")
    model.restoreArchived(gone.id)
    check(acted.count == 2 && model.archiveProblem == nil && model.data.archived?.map(\.id) == [kept.id], "a successful restore clears the notice and the row")

    // Disabled icon buttons.
    check(IconButtonRule.opacity(enabled: true) == 1, "an enabled icon button is fully opaque")
    check(IconButtonRule.opacity(enabled: false) < 1, "a disabled icon button is dimmed")
    check(!IconButtonRule.isEnabled(true, environment: false), "an enclosing .disabled disables the button")
    check(!IconButtonRule.isEnabled(false, environment: true), "enabled: false disables the button")
    check(IconButtonRule.isEnabled(true, environment: true), "both enabled keeps it live")
    check(!IconButtonRule.hovering(true, enabled: false), "a disabled button shows no hover plate")
    check(IconButtonRule.hovering(true, enabled: true) && !IconButtonRule.hovering(false, enabled: true), "an enabled button shows the plate only while hovered")
}
