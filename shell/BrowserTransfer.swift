import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Chromium presentation only. The shared layout owner supplies all facts and
/// commits; this controller never opens a browser page or maintains a layout.
@MainActor
enum ChromiumBrowserTransfers {
    private static var imports: [UUID: ChromiumImportPanel] = [:]

    static func showImport(windowID: UUID, parent: NSWindow,
                           count: @escaping () -> Int,
                           perform: @escaping (BrowserImporter.Preview) -> ImportReport,
                           cancel: @escaping () -> Void) {
        if let existing = imports[windowID] { existing.window.makeKeyAndOrderFront(nil); return }
        let panel = ChromiumImportPanel(windowID:windowID,parent:parent,count:count,perform:perform,cancel:cancel)
        imports[windowID] = panel
        panel.window.center()
        panel.window.makeKeyAndOrderFront(nil)
    }

    static func didClose(_ panel: ChromiumImportPanel) {
        if imports[panel.windowID] === panel { imports.removeValue(forKey:panel.windowID) }
    }

    static func closeAll() {
        for panel in Array(imports.values) { panel.window.close() }
    }

    static func exportBookmarks(_ text: String, parent: NSWindow) {
        // Take the exact export snapshot before asking for its destination.
        let data = Data(text.utf8)
        let panel = NSSavePanel()
        panel.title = "Export Bookmarks"
        panel.nameFieldStringValue = "Flare Bookmarks.html"
        panel.allowedContentTypes = [.html]
        panel.canCreateDirectories = true
        panel.beginSheetModal(for:parent) { result in
            guard result == .OK, let url = panel.url else { return }
            do { try StoreFiles.write(data,to:url) }
            catch { NSAlert(error:error).beginSheetModal(for:parent) }
        }
    }

    /// File > Export Flare Data...: a save panel names the new export folder; Flare's documents, media and a bookmarks file go inside it.
    /// With `testDestination` (the `--flare-test-export-dir` hook) no panel is shown and the export goes straight into that folder.
    static func exportData(workspaces: [Workspace], dataDirectory: URL, parent: NSWindow, testDestination: URL?, announce: @escaping (String, Bool) -> Void) {
        func run(parentFolder: URL, name: String?) {
            do {
                let report = try DataExport.export(workspaces: workspaces, dataDirectory: dataDirectory, to: parentFolder, folderName: name)
                announce(report.summary + " Cookies, website data, passwords and extensions are not included.", false)
                fputs("Flare: data exported to \(report.folder.path)\n", stderr)
            } catch { announce("Couldn't export Flare data: \(error.localizedDescription)", true) }
        }
        if let testDestination { run(parentFolder: testDestination, name: nil); return }
        let panel = NSSavePanel()
        panel.title = "Export Flare Data"
        panel.message = "Flare makes a new folder with your Spaces as bookmarks and a copy of Flare's data. Cookies, website data and passwords are not included."
        panel.prompt = "Export"
        panel.nameFieldStringValue = "Flare Export \(ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withFullDate]))"
        panel.canCreateDirectories = true
        panel.directoryURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
        panel.beginSheetModal(for: parent) { result in
            guard result == .OK, let url = panel.url else { return }
            run(parentFolder: url.deletingLastPathComponent(), name: url.lastPathComponent)
        }
    }

    static func showError(_ error: Error, parent:NSWindow) {
        NSAlert(error:error).beginSheetModal(for:parent)
    }
}

@MainActor
final class ChromiumImportPanel: NSObject, NSWindowDelegate {
    let windowID:UUID
    let window:NSWindow
    let model = BrowserImportViewModel(readsHistory:false)
    private let capacity:ChromiumImportCapacity
    var workspaceCount:Int { capacity.count }
    private let count: () -> Int
    private let commit: (BrowserImporter.Preview) -> ImportReport
    private let cancel: () -> Void
    private var observers:[NSObjectProtocol] = []
    private var isClosed = false

    init(windowID:UUID,parent:NSWindow,count:@escaping () -> Int,
         perform:@escaping (BrowserImporter.Preview) -> ImportReport,cancel:@escaping () -> Void) {
        self.windowID = windowID
        self.count = count; self.commit = perform; self.cancel = cancel
        self.capacity = ChromiumImportCapacity(count:count())
        PanelSpaceTheme.shared.refresh()
        let theme = PanelSpaceTheme.shared.theme
        window = PanelChrome.make(.dialog,theme:theme,resizable:true)
        super.init()
        window.setContentSize(NSSize(width:PanelWindowKind.dialog.size.width,height:500))
        window.title = "Import"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = PanelWindow.hosting(ChromiumImportContent(capacity:capacity,model:model,theme:theme,
            perform:{ [weak self] preview,spaces,history in
                self?.perform(preview,spaces:spaces,history:history) ?? ImportReport(problems:["The import window is closed."])
            },close:{ [weak self] in self?.window.close() }))
        ChromiumKeyLoop.configure(window)
        model.refreshDetected()
        observers.append(NotificationCenter.default.addObserver(forName:NSWindow.willCloseNotification,object:parent,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { self?.window.close() }
        })
        observers.append(NotificationCenter.default.addObserver(forName:NSNotification.Name("FlareChromiumLayoutDidChange"),object:nil,queue:.main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { self.capacity.count = self.count() } }
        })
    }

    func perform(_ preview:BrowserImporter.Preview, spaces:Bool, history:Bool) -> ImportReport {
        guard !isClosed else { return ImportReport(problems:["The originating import window is closed."]) }
        guard spaces else { return ImportReport(problems:["Choose bookmarks or sidebar items to import."]) }
        return commit(preview)
    }

    func windowWillClose(_ notification:Notification) {
        guard !isClosed else { return }
        isClosed = true
        model.stop()
        cancel()
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers.removeAll()
        // The view observes only count state. Its actions hold this controller
        // weakly, so deferred SwiftUI teardown cannot retain the layout owner.
        window.contentView = nil
        window.delegate = nil
        ChromiumBrowserTransfers.didClose(self)
    }
}

@MainActor
private final class ChromiumImportCapacity: ObservableObject {
    @Published var count:Int
    init(count:Int) { self.count = count }
}

/// Pure presentation rules of the Import window.
enum ChromiumImportCopy {
    static let subtitle = "Bookmarks or sidebar items become new Spaces, added after the ones you have. Passwords, cookies and extensions stay behind."
    static let history = "History import is not available in this preview yet."

    /// System Settings › Privacy & Security › Full Disk Access.
    @MainActor static func openFullDiskAccess() {
        if let url = URL(string:"x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") { NSWorkspace.shared.open(url) }
    }

    /// Why Import is unavailable, in the order a person can fix it; nil when it is available or still reading.
    static func importBlocker(hasPreview: Bool, loading: Bool, reported: Bool, includeSpaces: Bool, spacesEmpty: Bool) -> String? {
        if loading { return nil }
        if reported { return "Imported. Choose Done to close." }
        if !hasPreview { return "Choose a browser or a bookmark file to preview first." }
        if spacesEmpty { return "This source has no Spaces to import." }
        if !includeSpaces { return "Turn on the switch under “What to import”." }
        return nil
    }

    /// The notice for pages the plan leaves out; nil when none are skipped.
    static func skipped(_ count: Int) -> String? {
        guard count > 0 else { return nil }
        return "\(count) \(count == 1 ? "page" : "pages") can’t be imported (unsupported address or Flare’s limits). The source stays unchanged."
    }
}

private struct ChromiumImportContent: View {
    @ObservedObject var capacity:ChromiumImportCapacity
    @ObservedObject var model:BrowserImportViewModel
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme
    let theme:WorkspaceTheme?
    let perform:(BrowserImporter.Preview,Bool,Bool) -> ImportReport
    let close:() -> Void

    /// Chromium imports bookmarks and sidebar items only; history has no destination here yet.
    private var canRun: Bool {
        model.canImport && model.includeSpaces && !(model.preview?.spaces.isEmpty ?? true)
    }

    var body:some View {
        VStack(spacing:0) {
            PanelTitleBar(title:"Import from Another Browser",subtitle:ChromiumImportCopy.subtitle,symbol:"square.and.arrow.down.on.square")
                .accessibilitySortPriority(3)
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment:.leading,spacing:PanelKitMetric.groupGap) {
                        source
                        if model.isLoading { PanelLoading(text:"Reading browser data…") }
                        if let preview = model.preview { previewGroup(preview) }
                        if let report = model.report {
                            PanelNotice(kind:model.reportHasProblem ? .warning : .success,text:report).id("importReport")
                        }
                    }
                    .padding(.horizontal,PanelKitMetric.gutter).padding(.top,2).padding(.bottom,PanelKitMetric.gutter)
                }
                // The result is the last thing in a tall panel: bring it into view when it arrives.
                .onChange(of:model.report) { report in
                    guard report != nil else { return }
                    if reduced { proxy.scrollTo("importReport",anchor:.bottom) }
                    else { withAnimation(PanelMotion.reveal(false)) { proxy.scrollTo("importReport",anchor:.bottom) } }
                }
            }
            footer
        }
        .panelThemedRoot(theme:theme)
        .panelAnimation(model.report)
        .panelAnimation(model.isLoading)
        .onDisappear { model.stop() }
    }

    private var footer:some View {
        HStack(spacing:8) {
            if !canRun, let why = ChromiumImportCopy.importBlocker(hasPreview:model.preview != nil,loading:model.isLoading,reported:model.report != nil,
                                                                   includeSpaces:model.includeSpaces,spacesEmpty:model.preview?.spaces.isEmpty ?? true) {
                Text(why).font(PanelKitType.help).foregroundStyle(PanelInk.secondary(scheme)).lineLimit(2).accessibilityLabel("Import unavailable: \(why)")
            }
            Spacer()
            Button(model.report == nil ? "Cancel" : "Done",action:close).buttonStyle(PanelActionStyle(kind:.secondary)).keyboardShortcut(.cancelAction)
            Button("Import") { model.run(using:perform,allowHistory:false) }
                .buttonStyle(PanelActionStyle(kind:.primary)).keyboardShortcut(.defaultAction).disabled(!canRun)
        }
        .padding(.horizontal,PanelKitMetric.gutter).padding(.vertical,14)
    }

    private var source:some View {
        PanelGroup(title:"Source") {
            if model.sources.isEmpty {
                PanelEmptyBlock(symbol:"safari",title:"No other browser found",message:"Choose a bookmark file you exported instead.",compact:true)
            } else {
                // Counts arrive after a background scan; until then the rows show the browser names only.
                let rows = model.detected.isEmpty ? model.sources.map { BrowserImporter.Detected(source:$0,profiles:0,bookmarks:0,note:"Reading…") }
                                                  : model.detected
                ForEach(Array(rows.enumerated()),id:\.element.id) { index,row in
                    if index > 0 { PanelGroupDivider() }
                    PanelItemRow(title:row.source.displayName,subtitle:row.detail,symbol:"globe") {
                        HStack(spacing:8) {
                            if row.note == BrowserImporter.accessNote {
                                Button("Open Settings…") { ChromiumImportCopy.openFullDiskAccess() }
                                    .buttonStyle(PanelActionStyle(kind:.secondary))
                                    .accessibilityLabel("Open Full Disk Access settings for \(row.source.displayName)")
                            }
                            if model.source == row.source {
                                Image(systemName:"checkmark.circle.fill").foregroundStyle(PanelColor.success).accessibilityHidden(true)
                            }
                            // The control keeps its role: Preview, or Reload once chosen .
                            Button(model.source == row.source ? "Reload" : "Preview") { model.choose(row.source) }
                                .buttonStyle(PanelActionStyle(kind:.secondary)).disabled(model.isLoading)
                                .accessibilityLabel(model.source == row.source ? "Reload \(row.source.displayName) preview" : "Preview \(row.source.displayName)")
                                .accessibilityAddTraits(model.source == row.source ? .isSelected : [])
                        }
                    }
                }
            }
            if !model.profiles.isEmpty {
                PanelGroupDivider()
                ChromiumImportChoiceRow(title:"Profile",symbol:"person.crop.circle",selection:Binding(get:{ model.profileID },set:{ model.chooseProfile($0) })) {
                    ForEach(model.profiles) { Text($0.name).tag(Optional($0.id)) }
                }
            }
            PanelGroupDivider(tiled:!model.sources.isEmpty || !model.profiles.isEmpty)
            PanelItemRow(title:"Bookmark file",subtitle:"A file you exported from a browser.",symbol:"doc") {
                Button("Choose File…") { model.chooseFile() }.buttonStyle(PanelActionStyle(kind:.secondary))
                    .accessibilityLabel("Choose Bookmark File")
            }
        }
    }

    private func previewGroup(_ preview:BrowserImporter.Preview) -> some View {
        let skipped = model.includeSpaces ? ChromiumImportCopy.skipped(ImportBuilder.plan(preview.spaces,existing:capacity.count).skipped) : nil
        return VStack(alignment:.leading,spacing:8) {
            PanelGroup(title:"What to import",footer:preview.label) {
                PanelItemRow(title:model.spacesLabel,subtitle:preview.spaces.isEmpty ? "This source has no Spaces to import." : nil,symbol:"square.stack") {
                    Toggle(model.spacesLabel,isOn:$model.includeSpaces).toggleStyle(PanelKitSwitchStyle())
                }
                .disabled(preview.spaces.isEmpty)
            }
            if let skipped { ChromiumImportNotice(text:skipped,warning:true) }
            ChromiumImportNotice(text:ChromiumImportCopy.history,warning:false)
            ForEach(preview.problems,id:\.self) { ChromiumImportNotice(text:$0,warning:true) }
            if preview.problems.contains(where:{ $0.contains(BrowserImporter.accessHint) }) {
                Button("Open Privacy Settings…") { ChromiumImportCopy.openFullDiskAccess() }.buttonStyle(PanelActionStyle(kind:.secondary))
            }
        }
    }
}

/// A small inline note under the import choices: a glyph and one or two lines of 12 pt text.
private struct ChromiumImportNotice: View {
    let text:String
    let warning:Bool
    @Environment(\.colorScheme) private var scheme
    var body:some View {
        HStack(alignment:.firstTextBaseline,spacing:6) {
            Image(systemName:warning ? "exclamationmark.triangle.fill" : "info.circle")
                .font(.system(size:11)).foregroundStyle(warning ? PanelColor.warning : Color.primary.opacity(0.55)).accessibilityHidden(true)
            Text(text).font(PanelKitType.help).foregroundStyle(warning ? Color.primary.opacity(0.85) : PanelInk.secondary(scheme))
                .fixedSize(horizontal:false,vertical:true)
        }
        .padding(.horizontal,4)
        .accessibilityElement(children:.combine)
    }
}

/// A row whose trailing control is a menu (tinted by the panel root).
private struct ChromiumImportChoiceRow<Value:Hashable,Options:View>: View {
    let title:String
    let symbol:String
    @Binding var selection:Value
    @ViewBuilder let options:Options
    var body:some View {
        PanelItemRow(title:title,symbol:symbol) {
            Picker(title,selection:$selection) { options }.labelsHidden().fixedSize().frame(minWidth:0,maxWidth:260,alignment:.trailing)
        }
    }
}
