import AppKit
import SwiftUI

// Archived Tabs as a page: newest first, grouped by day, each row with its site icon, title, host and Space, and Restore.
// Used by the Library and by the standalone Archive window. The layout owner keeps the archive; this only lists it.
// No @State (use Flag/@StateObject); macOS 13.

struct ArchiveDaySection: Identifiable, Equatable {
    var day: LibraryDay
    var entries: [ArchivedTab]
    var id: LibraryDay { day }
}

enum ArchivePageLogic {
    /// Newest first, filtered by title, address and Space name.
    static func rows(_ entries: [ArchivedTab], query: String) -> [ArchivedTab] {
        entries.sorted { $0.archivedAt > $1.archivedAt }
            .filter { SearchText.matches(query, in: [$0.displayTitle, $0.url, $0.workspaceName]) }
    }

    static func sections(_ entries: [ArchivedTab], query: String, now: Date, calendar: Calendar) -> [ArchiveDaySection] {
        LibraryDay.group(rows(entries, query: query), date: \.archivedAt, now: now, calendar: calendar)
            .map { ArchiveDaySection(day: $0.day, entries: $0.items) }
    }

    /// The notice for a restore that left the entry in the archive; nil when it is gone or the archive is unknown.
    static func restoreProblem(_ id: UUID, archive: [ArchivedTab]?) -> String? {
        guard let entry = archive?.first(where: { $0.id == id }) else { return nil }
        return "\(entry.displayTitle) could not be restored."
    }

    /// The row's second line: the site and the Space it was in.
    static func detail(_ entry: ArchivedTab) -> String {
        [LibraryHost.of(entry.url), entry.workspaceName.isEmpty ? nil : entry.workspaceName].compactMap { $0 }.joined(separator: " · ")
    }
}

struct ArchivePage: View {
    let entries: [ArchivedTab]
    let query: String
    var problem: String? = nil
    /// Clears `problem` in the owner; nil leaves the banner without a dismiss button.
    var dismissProblem: (() -> Void)? = nil
    let restore: (UUID) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        let sections = ArchivePageLogic.sections(entries, query: query, now: Date(), calendar: .current)
        VStack(alignment: .leading, spacing: 8) {
            if let problem { LibraryNotice(kind: .error, text: problem, dismiss: dismissProblem) }
            if entries.isEmpty {
                LibraryEmptyPage(art: .archive, title: "No archived tabs",
                                 message: "Tabs you close, and the ones Flare tidies away after a while, rest here so you can bring them back.")
            } else if sections.isEmpty {
                LibraryEmptyPage(art: .search, title: "No archived tabs match",
                                 message: "Try part of the page title, its site, or the Space it came from.")
            } else {
                ArchiveList(sections: sections, restore: restore)
            }
        }
        .animation(LibraryMotion.fade(reduced), value: entries.map(\.id))
    }
}

private struct ArchiveList: View {
    let sections: [ArchiveDaySection]
    let restore: (UUID) -> Void
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(sections) { section in
                    LibraryBandHeader(title: section.day.title, count: section.entries.count)
                    ForEach(section.entries) { entry in ArchiveRowView(entry: entry, restore: restore) }
                }
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
    }
}

struct ArchiveRowView: View {
    let entry: ArchivedTab
    let restore: (UUID) -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        HStack(spacing: 12) {
            LibrarySiteIcon(address: entry.url, size: 18)
                .frame(width: 32, height: 32)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.08)))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.displayTitle).font(.system(size: 13, weight: .medium)).lineLimit(1)
                Text(ArchivePageLogic.detail(entry)).font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(0.6)).lineLimit(1)
            }
            Spacer(minLength: 8)
            Text(entry.archivedAt.formatted(date: .omitted, time: .shortened)).font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Color.primary.opacity(0.45)).opacity(hover.on ? 0 : 1)
            // Hidden means out of reach too: invisible, not clickable, not in the accessibility tree. The row's own
            // "Restore" accessibility action keeps it available to VoiceOver and the keyboard.
            LibraryPillButton(title: "Restore", symbol: "arrow.uturn.backward") { restore(entry.id) }
                .opacity(hover.on ? 1 : 0)
                .allowsHitTesting(hover.on)
                .accessibilityHidden(!hover.on)
        }
        .padding(.horizontal, 10).frame(minHeight: 48)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.09 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .onTapGesture(count: 2) { restore(entry.id) }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .help("\(entry.url)\nDouble-click to restore")
        .accessibilityElement(children: .contain)
        .accessibilityLabel("\(entry.displayTitle), \(ArchivePageLogic.detail(entry))")
        .accessibilityAction(named: Text("Restore")) { restore(entry.id) }
    }
}
