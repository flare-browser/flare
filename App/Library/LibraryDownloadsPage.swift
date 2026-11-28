import AppKit
import SwiftUI
import UniformTypeIdentifiers

// The Downloads page, drawn the same way inside the Library and in the standalone Downloads window: rows grouped by day,
// a file-type icon, the source site, size or progress, and hover actions. The download ledger owns every fact about a
// download (`ChromiumDownloadRow`: what can be paused, resumed, retried, cancelled, whether the file exists); this file only
// projects those facts into rows and sends the user's choice back. No @State (use Flag/@StateObject); macOS 13.

// MARK: - Projection

/// What a row can do. The raw values are the ledger's own action names (`ChromiumDownloads.perform`); Copy Link is local.
enum DownloadRowAction: String, CaseIterable, Equatable {
    case open, reveal, pause, resume, retry, cancel, remove, copyLink

    /// The Library's row operation for this action (`ChromiumLibraryProjection.rowOperations`); nil for Copy Link.
    var libraryOperation: String? {
        switch self {
        case .open: return "openDownload"
        case .reveal: return "revealDownload"
        case .pause: return "pauseDownload"
        case .resume: return "resumeDownload"
        case .retry: return "retryDownload"
        case .cancel: return "cancelDownload"
        case .remove: return "removeDownload"
        case .copyLink: return nil
        }
    }

    var title: String {
        switch self {
        case .open: return "Open"
        case .reveal: return "Show in Finder"
        case .pause: return "Pause"
        case .resume: return "Resume"
        case .retry: return "Try Again"
        case .cancel: return "Cancel"
        case .remove: return "Remove from List"
        case .copyLink: return "Copy Link"
        }
    }

    var symbol: String {
        switch self {
        case .open: return "arrow.up.forward.square"
        case .reveal: return "folder"
        case .pause: return "pause.fill"
        case .resume: return "play.fill"
        case .retry: return "arrow.clockwise"
        case .cancel: return "xmark"
        case .remove: return "trash"
        case .copyLink: return "link"
        }
    }
}

/// Where a download stands, as the row shows it.
enum DownloadPhase: Equatable {
    /// Running; nil progress when the size is not known yet.
    case active(Double?)
    case paused
    case done
    /// Finished, but the file is no longer where Flare saved it.
    case missing
    case failed(String?)
    case cancelled
}

/// The ledger's answer for one download (a `ChromiumDownloadRow`), or what can be told from the record alone.
struct DownloadFacts: Equatable {
    var progress: Double?
    var canPause = false
    var canResume = false
    var canRetry = false
    var canCancel = false
    var exists = false
    var note: String? = nil
}

struct DownloadEntry: Identifiable, Equatable {
    var id: UUID
    var filename: String
    var host: String?
    var sourceURL: String?
    var path: String
    var startedAt: Date
    var phase: DownloadPhase
    var size: Int64?
    /// In the order the row shows them.
    var actions: [DownloadRowAction]
    var note: String?

    /// A finished file that is on disk can be dragged out of the row.
    var canDrag: Bool { phase == .done }
}

struct DownloadDaySection: Identifiable, Equatable {
    var day: LibraryDay
    var entries: [DownloadEntry]
    var id: LibraryDay { day }
}

enum DownloadsPageLogic {
    /// The ledger's facts for one row.
    static func facts(_ row: ChromiumDownloadRow) -> DownloadFacts {
        DownloadFacts(progress: row.state == DownloadState.inProgress.rawValue ? row.progress : nil, canPause: row.canPause, canResume: row.canResume,
                      canRetry: row.canRetry, canCancel: row.canCancel, exists: row.exists, note: row.note)
    }

    /// When only the record is known (the Library before the ledger's rows are supplied): progress is unknown, and only what
    /// the state itself allows is offered. The ledger still refuses anything it cannot do.
    static func facts(_ record: DownloadRecord, exists: Bool) -> DownloadFacts {
        let fromWeb = record.sourceURL.flatMap(URL.init(string:)) != nil
        return DownloadFacts(progress: nil, canPause: record.state == .inProgress, canResume: record.state == .paused,
                             canRetry: fromWeb && [.failed, .cancelled].contains(record.state),
                             canCancel: record.state == .inProgress || record.state == .paused, exists: exists)
    }

    static func phase(_ record: DownloadRecord, facts: DownloadFacts) -> DownloadPhase {
        switch record.state {
        case .inProgress: return .active(facts.progress)
        case .paused: return .paused
        case .completed: return facts.exists ? .done : .missing
        case .failed: return .failed(record.detail)
        case .cancelled: return .cancelled
        }
    }

    /// The row's actions, most useful first. Remove is never offered for a running download (the ledger refuses it).
    static func actions(_ phase: DownloadPhase, facts: DownloadFacts, hasLink: Bool) -> [DownloadRowAction] {
        var list: [DownloadRowAction] = []
        switch phase {
        case .active:
            if facts.canPause { list.append(.pause) }
            if facts.canCancel { list.append(.cancel) }
        case .paused:
            if facts.canResume { list.append(.resume) } else if facts.canRetry { list.append(.retry) }
            if facts.canCancel { list.append(.cancel) }
        case .done:
            list += [.open, .reveal]
        case .missing:
            break
        case .failed, .cancelled:
            if facts.canResume { list.append(.resume) } else if facts.canRetry { list.append(.retry) }
            if facts.exists { list.append(.reveal) }
        }
        if hasLink { list.append(.copyLink) }
        if case .active = phase {} else { list.append(.remove) }
        return list
    }

    /// Rows newest first. `rows`, when given, are the ledger's facts by ID; a record without one falls back to its state.
    static func entries(records: [DownloadRecord], rows: [ChromiumDownloadRow]?, exists: (String) -> Bool, size: (String) -> Int64?) -> [DownloadEntry] {
        let byID = Dictionary((rows ?? []).map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return records.reversed().map { record in
            let facts = byID[record.id].map(Self.facts) ?? Self.facts(record, exists: exists(record.path))
            let phase = phase(record, facts: facts)
            return DownloadEntry(id: record.id, filename: record.filename, host: LibraryHost.of(record.sourceURL), sourceURL: record.sourceURL,
                                 path: record.path, startedAt: record.startedAt, phase: phase,
                                 size: phase == .done ? size(record.path) : nil,
                                 actions: actions(phase, facts: facts, hasLink: record.sourceURL?.isEmpty == false), note: facts.note)
        }
    }

    static func filter(_ entries: [DownloadEntry], query: String) -> [DownloadEntry] {
        entries.filter { SearchText.matches(query, in: [$0.filename, $0.path, $0.sourceURL ?? ""]) }
    }

    static func sections(_ entries: [DownloadEntry], now: Date, calendar: Calendar) -> [DownloadDaySection] {
        LibraryDay.group(entries, date: \.startedAt, now: now, calendar: calendar).map { DownloadDaySection(day: $0.day, entries: $0.items) }
    }

    /// Whether Clear Finished has anything to clear: a download that is neither running nor paused.
    static func hasFinished(_ entries: [DownloadEntry]) -> Bool {
        entries.contains { entry in
            switch entry.phase { case .active, .paused: return false; default: return true }
        }
    }

    /// Only actions the host can carry out: `operations` are the Library's supported row operations; Copy Link is always local.
    static func supported(_ actions: [DownloadRowAction], operations: Set<String>) -> [DownloadRowAction] {
        actions.filter { $0.libraryOperation.map(operations.contains) ?? true }
    }

    // MARK: Words

    static func kind(_ filename: String) -> (symbol: String, label: String) {
        let ext = (filename as NSString).pathExtension.lowercased()
        switch ext {
        case "pdf": return ("doc.richtext", "PDF")
        case "png", "jpg", "jpeg", "gif", "heic", "webp", "svg", "tiff", "bmp": return ("photo", "Image")
        case "mp4", "mov", "m4v", "webm", "mkv", "avi": return ("film", "Video")
        case "mp3", "m4a", "wav", "aac", "flac", "ogg": return ("music.note", "Audio")
        case "zip", "gz", "tgz", "bz2", "xz", "7z", "rar", "tar": return ("doc.zipper", "Archive")
        case "dmg", "pkg", "app", "iso": return ("shippingbox", "Installer")
        case "csv", "xls", "xlsx", "numbers": return ("tablecells", "Spreadsheet")
        case "doc", "docx", "pages", "rtf", "txt", "md": return ("doc.text", "Document")
        case "key", "ppt", "pptx": return ("rectangle.on.rectangle", "Presentation")
        case "json", "js", "ts", "html", "css", "swift", "py", "sh", "xml": return ("chevron.left.forwardslash.chevron.right", "Code")
        default: return ("doc", ext.isEmpty ? "File" : ext.uppercased())
        }
    }

    /// The row's second line: what it is and where it came from, or how far it has got.
    static func detail(_ entry: DownloadEntry) -> String {
        let from = entry.host.map { " from \($0)" } ?? ""
        switch entry.phase {
        case .active(let progress):
            guard let progress else { return "Downloading\(from)…" }
            return "Downloading · \(Int((min(max(progress, 0), 1) * 100).rounded()))%"
        case .paused: return "Paused\(from)"
        case .done:
            let size = entry.size.map { " · " + ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? ""
            return "\(kind(entry.filename).label)\(from)\(size)"
        case .missing: return "Moved or deleted\(from)"
        case .failed(let reason): return reason.map { "Didn’t finish · \($0)" } ?? "Didn’t finish\(from)"
        case .cancelled: return "Cancelled\(from)"
        }
    }

    static func fileSize(_ path: String) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: path)[.size] as? NSNumber)?.int64Value
    }
}

// MARK: - Page

/// The page's inputs and what it does with a choice. The host (Library or Downloads window) decides how actions run.
struct DownloadsPageActions {
    var perform: (DownloadRowAction, UUID) -> Void
    var clearFinished: (() -> Void)?
}

/// UI-only state of a Downloads page: whether Clear Finished is waiting for confirmation.
final class DownloadsPageState: ObservableObject {
    @Published var confirmingClear = false
}

struct DownloadsPage: View {
    let entries: [DownloadEntry]
    let query: String
    let actions: DownloadsPageActions
    @ObservedObject var state: DownloadsPageState
    var problem: String? = nil
    /// Clears `problem` in the owner; nil leaves the banner without a dismiss button.
    var dismissProblem: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let problem { LibraryNotice(kind: .warning, text: problem, dismiss: dismissProblem) }
            if state.confirmingClear, let clear = actions.clearFinished {
                LibraryInlineConfirm(question: "Clear finished downloads from this list? The files stay on disk.", confirm: "Clear",
                                     perform: { state.confirmingClear = false; clear() }, cancel: { state.confirmingClear = false })
                    .padding(.horizontal, 10).padding(.vertical, 8).librarySurface(radius: 10)
            }
            content
        }
        .animation(LibraryMotion.fade(reduced), value: state.confirmingClear)
        .animation(LibraryMotion.fade(reduced), value: entries.map(\.id))
    }

    @ViewBuilder private var content: some View {
        let visible = DownloadsPageLogic.filter(entries, query: query)
        if entries.isEmpty {
            LibraryEmptyPage(art: .downloads, title: "Nothing downloaded yet",
                             message: "When you save a file from the web it lands here, grouped by day, ready to open or drag into place.")
        } else if visible.isEmpty {
            LibraryEmptyPage(art: .search, title: "No downloads match",
                             message: "Nothing is named “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”. Try part of the file name or the site.")
        } else {
            DownloadsList(sections: DownloadsPageLogic.sections(visible, now: Date(), calendar: .current), perform: actions.perform)
        }
    }
}

/// The Clear Finished capsule for the host's header; it asks the page (through `state`) to confirm.
struct DownloadsClearButton: View {
    @ObservedObject var state: DownloadsPageState
    let enabled: Bool
    var body: some View {
        LibraryPillButton(title: "Clear Finished", symbol: "sparkles") { state.confirmingClear = true }
            .disabled(!enabled || state.confirmingClear)
            .help("Remove finished, failed and cancelled downloads from this list; the files stay on disk")
    }
}

private struct DownloadsList: View {
    let sections: [DownloadDaySection]
    let perform: (DownloadRowAction, UUID) -> Void
    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 2) {
                ForEach(sections) { section in
                    LibraryBandHeader(title: section.day.title, count: section.entries.count)
                    ForEach(section.entries) { entry in DownloadRowView(entry: entry, perform: perform) }
                }
            }
            .padding(.bottom, 16)
        }
        .scrollIndicators(.hidden)
    }
}

// MARK: - Row

struct DownloadRowView: View {
    let entry: DownloadEntry
    let perform: (DownloadRowAction, UUID) -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: 12) {
            DownloadIcon(entry: entry)
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.filename).font(.system(size: 13, weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(DownloadsPageLogic.detail(entry)).font(PanelType.caption).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(1)
                    .libraryHelp(entry.note.map { "Resume is not offered: \($0)" })
            }
            Spacer(minLength: 8)
            DownloadRowActions(entry: entry, shown: hover.on || entry.phase.isRunning, perform: perform)
        }
        .padding(.horizontal, 10).frame(minHeight: 52)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(hover.on ? 0.09 : 0)))
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .onTapGesture(count: 2) { if entry.actions.contains(.open) { perform(.open, entry.id) } }
        .modifier(DownloadDragOut(entry: entry))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(entry.filename), \(DownloadsPageLogic.detail(entry))")
        .modifier(DownloadAccessibilityActions(entry: entry, perform: perform))
    }
}

private extension DownloadPhase {
    var isRunning: Bool { if case .active = self { return true }; return self == .paused }
}

/// A finished file drags out of the row as the file itself (into Finder, Mail, a page's upload field).
private struct DownloadDragOut: ViewModifier {
    let entry: DownloadEntry
    @ViewBuilder func body(content: Content) -> some View {
        if entry.canDrag {
            content.onDrag { NSItemProvider(contentsOf: URL(fileURLWithPath: entry.path)) ?? NSItemProvider() }
        } else { content }
    }
}

/// Every action stays reachable by VoiceOver even while the hover buttons are hidden.
private struct DownloadAccessibilityActions: ViewModifier {
    let entry: DownloadEntry
    let perform: (DownloadRowAction, UUID) -> Void
    func body(content: Content) -> some View {
        entry.actions.reduce(AnyView(content)) { view, action in
            AnyView(view.accessibilityAction(named: Text(action.title)) { perform(action, entry.id) })
        }
    }
}

private struct DownloadRowActions: View {
    let entry: DownloadEntry
    let shown: Bool
    let perform: (DownloadRowAction, UUID) -> Void
    var body: some View {
        HStack(spacing: 6) {
            ForEach(entry.actions, id: \.self) { action in
                LibraryRoundButton(symbol: action.symbol, label: action.title, destructive: action == .remove || action == .cancel) {
                    perform(action, entry.id)
                }
            }
        }
        .opacity(shown ? 1 : 0)
        .allowsHitTesting(shown)
        .accessibilityHidden(!shown)
    }
}

/// The file-type tile, with a progress ring around it while the download runs.
private struct DownloadIcon: View {
    let entry: DownloadEntry
    var body: some View {
        let kind = DownloadsPageLogic.kind(entry.filename)
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.09)).frame(width: 34, height: 34)
            Image(systemName: kind.symbol).font(.system(size: 15)).foregroundStyle(Color.primary.opacity(entry.phase == .missing ? 0.35 : 0.75))
            badge
        }
        .frame(width: 40, height: 40)
        .accessibilityHidden(true)
    }

    @ViewBuilder private var badge: some View {
        switch entry.phase {
        case .active(let progress): DownloadProgressRing(progress: progress)
        case .paused: DownloadProgressRing(progress: nil, paused: true)
        case .failed: DownloadBadge(symbol: "exclamationmark", tint: PanelColor.warning)
        case .missing: DownloadBadge(symbol: "questionmark", tint: Color.primary.opacity(0.5))
        default: EmptyView()
        }
    }
}

private struct DownloadBadge: View {
    let symbol: String
    let tint: Color
    var body: some View {
        Image(systemName: symbol).font(.system(size: 8, weight: .heavy)).foregroundStyle(.white)
            .frame(width: 15, height: 15).background(Circle().fill(tint)).offset(x: 14, y: 14)
    }
}

/// A ring around the icon: the fraction done, or a slowly turning arc while the size is unknown (still under Reduce Motion).
struct DownloadProgressRing: View {
    let progress: Double?
    var paused = false
    @StateObject private var spinning = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            Circle().stroke(Color.primary.opacity(0.15), lineWidth: 2.5)
            Circle().trim(from: 0, to: fraction)
                .stroke(Color.primary.opacity(paused ? 0.45 : 0.85), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                .rotationEffect(.degrees(spinning.on ? 270 : -90))
                .animation(reduced ? nil : (spins ? .linear(duration: 1.1).repeatForever(autoreverses: false) : .easeOut(duration: 0.2)), value: spinning.on)
        }
        .frame(width: 40, height: 40)
        .onAppear { if spins { spinning.on = true } }
        .accessibilityLabel(progress.map { "\(Int(($0 * 100).rounded())) percent" } ?? "Downloading")
    }

    private var spins: Bool { progress == nil && !paused && !reduced }
    private var fraction: CGFloat { CGFloat(progress.map { min(max($0, 0.02), 1) } ?? 0.28) }
}

// MARK: - Copy Link

enum DownloadLinks {
    /// Puts the download's source address on the clipboard as a URL and as text.
    static func copy(_ address: String?, to pasteboard: NSPasteboard = .general) {
        guard let address, let url = URL(string: address) else { return }
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
        pasteboard.setString(address, forType: .string)
    }
}
