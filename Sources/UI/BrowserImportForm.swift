import AppKit
import SwiftUI

/// The original import form; destinations own persistence and engine policy.
struct BrowserImportForm: View {
    @ObservedObject var model: BrowserImportViewModel
    let workspaceCount: Int
    let historyScopeName: String?
    let canImportHistory: Bool
    let perform: (BrowserImporter.Preview, Bool, Bool) -> ImportReport
    let close: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                Image(systemName: "square.and.arrow.down.on.square").font(.system(size: 28)).foregroundStyle(.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Import from Another Browser").font(.system(size: 16, weight: .semibold))
                    Text(historyScopeName == nil ? "Bookmarks or sidebar become new Spaces. Passwords, cookies and extensions are not imported." : "Bookmarks or sidebar become new Spaces; history goes to the Profile selected when you press Import. Passwords, cookies and extensions are not imported.")
                        .font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            if model.sources.isEmpty {
                Text("No other browser’s data was found on this Mac.").foregroundStyle(.secondary)
            } else {
                Picker("Browser", selection: Binding(get: { model.source }, set: { model.choose($0) })) {
                    Text("Choose…").tag(ImportSource?.none)
                    ForEach(model.sources) { Text($0.displayName).tag(ImportSource?.some($0)) }
                }
                .frame(width: 280)
            }
            HStack {
                if !model.profiles.isEmpty {
                    Picker("Profile", selection: Binding(get: { model.profileID }, set: { model.chooseProfile($0) })) {
                        ForEach(model.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }.frame(maxWidth: 300)
                }
                Spacer()
                Button("Choose Bookmark File…") { model.chooseFile() }
            }
            if model.isLoading { ProgressView("Reading browser data…").controlSize(.small) }
            if let preview = model.preview {
                if let label = preview.label { Text(label).font(.caption).foregroundStyle(.secondary) }
                VStack(alignment: .leading, spacing: 8) {
                    Toggle(model.spacesLabel, isOn: $model.includeSpaces).disabled(preview.spaces.isEmpty)
                    if model.includeSpaces {
                        let skipped = ImportBuilder.plan(preview.spaces, existing: workspaceCount).skipped
                        if skipped > 0 {
                            Label("\(skipped) pages cannot be imported because of unsupported addresses or Flare’s capacity limits. The source files stay unchanged.", systemImage: "exclamationmark.triangle")
                                .font(.caption).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    if let historyScopeName {
                        Toggle("\(preview.history.count) history entries into \(historyScopeName)", isOn: Binding(get: { canImportHistory && model.includeHistory }, set: { model.includeHistory = $0 })).disabled(preview.history.isEmpty || !canImportHistory)
                    } else {
                        Text("History import into Chromium is not available yet.").font(.caption).foregroundStyle(.secondary)
                    }
                    ForEach(preview.problems, id: \.self) { Label($0, systemImage: "exclamationmark.triangle.fill").font(.system(size: 12)).foregroundStyle(.secondary) }
                }
            }
            if let report = model.report {
                Label(report, systemImage: model.reportHasProblem ? "exclamationmark.triangle.fill" : "checkmark.circle.fill").font(.system(size: 12.5)).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button(model.report == nil ? "Cancel" : "Done", action: close).keyboardShortcut(.cancelAction)
                Button("Import") { model.run(using: perform, allowHistory: canImportHistory) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(!model.canImport || (!canImportHistory && !(model.includeSpaces && !(model.preview?.spaces.isEmpty ?? true))))
            }
        }
        .padding(22)
        .frame(width: 560)
        .onDisappear { model.cancel() }
    }
}

@MainActor
final class BrowserImportViewModel: ObservableObject {
    @Published private(set) var sources = BrowserImporter.available()
    @Published private(set) var source: ImportSource?
    @Published private(set) var preview: BrowserImporter.Preview?
    @Published private(set) var profiles: [BrowserImportProfile] = []
    @Published private(set) var profileID: String?
    @Published private(set) var isLoading = false
    /// Browsers found on this Mac with their counts; filled by `refreshDetected()` off the main thread.
    @Published private(set) var detected: [BrowserImporter.Detected] = []
    @Published private(set) var isDetecting = false
    private var detectTask: Task<Void, Never>?
    private var generation = 0
    private var task: Task<Void, Never>?
    @Published var includeSpaces = true
    @Published var includeHistory = true
    @Published private(set) var report: String?
    @Published private(set) var reportHasProblem = false

    private let readsHistory: Bool
    init(readsHistory: Bool = true) { self.readsHistory = readsHistory }

    var spacesLabel: String {
        guard let preview else { return "" }
        let pages = preview.spaces.reduce(0) { $0 + $1.pageCount }
        return "\(pages) bookmarks, as a new Space"
    }

    var canImport: Bool {
        guard let preview, report == nil, !isLoading else { return false }
        let spaces = includeSpaces && !preview.spaces.isEmpty
        let history = includeHistory && !preview.history.isEmpty
        return spaces || history
    }

    func refreshDetected(home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        detectTask?.cancel(); isDetecting = true
        detectTask = Task { [weak self] in
            let rows = await Task.detached(priority: .utility) { BrowserImporter.detected(home: home) }.value
            guard let self, !Task.isCancelled else { return }
            self.detected = rows; self.isDetecting = false; self.detectTask = nil
        }
    }

    func choose(_ next: ImportSource?) {
        source = next
        profiles = next.map { BrowserImportProfiles.discover($0, home: FileManager.default.homeDirectoryForCurrentUser) } ?? []
        chooseProfile(profiles.first?.id)
    }

    func chooseProfile(_ id: String?) {
        profileID = id
        guard let profile = profiles.first(where: { $0.id == id }) else { cancel(); preview = nil; report = nil; return }
        let readsHistory = readsHistory
        load { BrowserImporter.preview(profile, includeHistory: readsHistory) }
    }

    func chooseFile() {
        let panel = NSOpenPanel()
        panel.message = "Choose a bookmarks HTML file, browser Bookmarks JSON, or Safari plist."
        panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
        // Chromium's Bookmarks file has no extension, so keep the chooser unrestricted.
        guard panel.runModal() == .OK, let file = panel.url else { return }
        chooseFile(file)
    }

    func chooseFile(_ file: URL) {
        source = nil; profiles = []; profileID = nil
        load { BrowserImporter.previewFile(file) }
    }

    private func load(_ read: @escaping @Sendable () -> BrowserImporter.Preview) {
        cancel(); preview = nil; report = nil; isLoading = true
        let current = generation
        task = Task { [weak self] in
            let result = await Task.detached(priority: .userInitiated, operation: read).value
            guard let self, !Task.isCancelled, self.generation == current else { return }
            self.preview = result
            self.includeSpaces = !result.spaces.isEmpty
            self.includeHistory = !result.history.isEmpty
            self.isLoading = false
            self.task = nil
        }
    }

    func cancel() { generation += 1; task?.cancel(); task = nil; isLoading = false }

    /// Ends everything in flight: the preview read and the browser scan.
    func stop() { cancel(); detectTask?.cancel(); detectTask = nil; isDetecting = false }

    func run(using perform: (BrowserImporter.Preview, Bool, Bool) -> ImportReport, allowHistory: Bool = true) {
        guard let preview else { return }
        let result = perform(preview, includeSpaces, includeHistory && allowHistory)
        reportHasProblem = !result.problems.isEmpty || (result.spaces == 0 && result.historyEntries == 0)
        report = result.summary + (result.problems.isEmpty ? "" : " " + result.problems.joined(separator: " "))
    }
}

