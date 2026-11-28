import AppKit
import SwiftUI
import UniformTypeIdentifiers

// Share a Space: the panels behind the Space menu's Export Space… and Import Space…. The file format, its limits and its
// sanitising live in Sources/Core/SpaceShare.swift; the layout owner commits an import (ChromiumSpaceShareHost). Nothing
// here talks to the network. No @State; macOS 13.

/// What the import preview card says, from the sanitized file; pure.
struct SpaceShareCard: Equatable {
    let name: String
    let icon: String?
    let lines: [String]

    init(_ shared: SharedSpace) {
        name = shared.name
        icon = shared.icon
        var lines = [Self.count(shared.pinnedPageCount, "pinned tab"), Self.count(shared.folderCount, "folder")]
        if !shared.today.isEmpty { lines.append(Self.count(shared.today.count, "open tab")) }
        if shared.skipped > 0 { lines.append(Self.count(shared.skipped, "item") + " left out (not a web address)") }
        self.lines = lines
    }

    static func count(_ n: Int, _ noun: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")" }
}

private struct ChromiumSpaceImportCard: View {
    let card: SpaceShareCard
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle().fill(Color.primary.opacity(scheme == .dark ? 0.14 : 0.08))
                Text(card.icon ?? String(card.name.prefix(1)).uppercased()).font(.system(size: 20))
            }
            .frame(width: 44, height: 44).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.name).font(.system(size: 14, weight: .semibold)).lineLimit(1)
                ForEach(card.lines, id: \.self) { Text($0).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 0)
        }
        .padding(12)
        .frame(width: 280, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.05)))
        .accessibilityElement(children: .combine)
    }
}

@MainActor
enum ChromiumSpaceShare {
    static var fileType: UTType { UTType(filenameExtension: SpaceShare.fileExtension, conformingTo: .json) ?? .json }

    /// Export Space…: asks where, and whether to include Today's tabs (off). `current` is the shown Space's record, used when
    /// the layout owner is not reachable.
    static func export(_ id: UUID, current: Workspace?) {
        guard let workspace = ChromiumSpaceShareHost.workspace(id) ?? (current?.id == id ? current : nil) else {
            return alert("That Space couldn't be exported", "It is no longer in your Spaces.")
        }
        let box = NSButton(checkboxWithTitle: "Include Today tabs", target: nil, action: nil)
        box.state = .off
        box.sizeToFit()
        let panel = NSSavePanel()
        panel.title = "Export Space"
        panel.message = "Shares pinned tabs and folders: titles and web addresses only. No cookies, history or passwords."
        panel.allowedContentTypes = [fileType]
        panel.nameFieldStringValue = SpaceShare.suggestedFileName(for: workspace)
        panel.canCreateDirectories = true
        panel.accessoryView = box
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            let includeToday = box.state == .on
            Task { @MainActor in
                guard let data = SpaceShare.export(workspace, includeToday: includeToday) else {
                    return alert("That Space couldn't be exported", "It is too large to share as one file.")
                }
                do { try data.write(to: url, options: .atomic) }
                catch { alert("Couldn't save \(url.lastPathComponent)", error.localizedDescription) }
            }
        }
    }

    /// Import Space…: choose a file, review the card, then Import adds the Space beside the others.
    static func importSpace() {
        let panel = NSOpenPanel()
        panel.title = "Import Space"
        panel.allowedContentTypes = [fileType, .json]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.begin { response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in importFile(url) }
        }
    }

    /// Shows the preview for a file and commits it on Import; also the entry for opening a Space file from Finder or the Dock (see FlareLayoutImportSpaceFile).
    static func importFile(_ url: URL) {
        switch SpaceShare.load(from: url) {
        case .failure(let failure): alert("That Space couldn't be imported", failure.description)
        case .success(let shared):
            let card = NSAlert()
            card.messageText = "Import this Space?"
            card.informativeText = "It is added beside your Spaces. Nothing is changed or replaced."
            let host = NSHostingView(rootView: ChromiumSpaceImportCard(card: SpaceShareCard(shared)))
            host.frame = NSRect(origin: .zero, size: host.fittingSize)
            card.accessoryView = host
            card.addButton(withTitle: "Import")
            card.addButton(withTitle: "Cancel")
            let finish: (NSApplication.ModalResponse) -> Void = { response in
                guard response == .alertFirstButtonReturn else { return }
                if case .failure(let error) = ChromiumSpaceShareHost.addShared(shared) { alert("That Space couldn't be imported", error.localizedDescription) }
            }
            // A sheet where a window is key (a nested modal loop would hold up quit); a modal alert otherwise.
            if let window = NSApp.keyWindow { card.beginSheetModal(for: window, completionHandler: finish) } else { finish(card.runModal()) }
        }
    }

    private static func alert(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

// Finder and Dock open-document events (engine.mm): detection and the import entry stay here, so the native side holds no
// format knowledge. Both run on the main thread.

/// True when `path` names a Space file by extension (`.flarespace`).
@_cdecl("FlareLayoutIsSpaceFile")
public func flareLayoutIsSpaceFile(_ path: UnsafePointer<CChar>?) -> Bool {
    guard let path else { return false }
    return SpaceShare.isSpaceFile(URL(fileURLWithPath: String(cString: path)))
}

/// Opens the normal Import Space card for the file at `path`. False when not on the main thread or `path` is not a Space file.
@_cdecl("FlareLayoutImportSpaceFile")
public func flareLayoutImportSpaceFile(_ path: UnsafePointer<CChar>?) -> Bool {
    guard Thread.isMainThread, let path else { return false }
    let url = URL(fileURLWithPath: String(cString: path))
    guard SpaceShare.isSpaceFile(url) else { return false }
    MainActor.assumeIsolated { ChromiumSpaceShare.importFile(url) }
    return true
}
