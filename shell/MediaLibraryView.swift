import AppKit
import AVKit
import SwiftUI
import UniformTypeIdentifiers

// The Library's Media section (ported from the WebKit app, `MediaModel` unchanged). Colours follow the
// surrounding theme (`.primary`); video plays in an in-view overlay rather than a sheet so the child window stays one surface.
// No @State (use Flag/@StateObject); macOS 13.

struct MediaLibraryView: View {
    @ObservedObject var model: MediaModel
    let query: String
    let openURL: (URL) -> Void
    @StateObject private var playback = MediaPlaybackState()
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        ZStack {
            VStack(alignment: .leading, spacing: 14) {
                toolbar
                if let error = model.error { LibraryNotice(kind: .error, text: error) }
                MediaGrid(model: model, items: visibleItems, query: query, playback: playback, openURL: openURL, importFiles: importFiles)
            }
            if let item = playback.item, let url = model.fileURL(item) {
                MediaPlayerOverlay(url: url, title: item.title) { playback.item = nil }.transition(.opacity)
            }
        }
        .animation(LibraryMotion.hover(reduced), value: playback.item?.id)
    }

    private var visibleItems: [MediaItem] {
        model.document.items.reversed().filter { SearchText.matches(query, in: [$0.title, $0.sourceURL ?? ""]) }
    }

    private var toolbar: some View {
        HStack(spacing: 10) {
            // An empty library offers Import in its empty state instead, so there is one clear action.
            if !model.document.items.isEmpty || model.importing {
                LibraryPillButton(title: "Import Media…", symbol: "plus", prominent: true, action: importFiles).disabled(model.importing)
            }
            if model.importing {
                ProgressView().controlSize(.small)
                LibraryPillButton(title: "Cancel Import") { model.cancelImport() }
            }
            Text("Captures saved to Library appear here too.").font(.system(size: 11.5)).foregroundStyle(Color.primary.opacity(0.6))
            Spacer(minLength: 0)
        }
    }

    private func importFiles() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic, .gif, .webP, .pdf, .mpeg4Movie, .quickTimeMovie, UTType(filenameExtension: "m4v") ?? .movie]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        model.importFiles(panel.urls)
    }
}

private struct MediaGrid: View {
    @ObservedObject var model: MediaModel
    let items: [MediaItem]
    let query: String
    @ObservedObject var playback: MediaPlaybackState
    let openURL: (URL) -> Void
    let importFiles: () -> Void

    var body: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220, maximum: 320), spacing: 16)], spacing: 16) {
                ForEach(items) { item in MediaCard(model: model, item: item, playback: playback, openURL: openURL) }
            }
            if model.document.items.isEmpty { MediaEmptyState(importFiles: importFiles) }
            else if items.isEmpty { MediaNoMatches(query: query) }
        }.scrollIndicators(.hidden)
    }
}

private struct MediaCard: View {
    @ObservedObject var model: MediaModel
    let item: MediaItem
    @ObservedObject var playback: MediaPlaybackState
    let openURL: (URL) -> Void
    @StateObject private var hover = Flag()
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            thumbnail.frame(maxWidth: .infinity).frame(height: 140)
            Text(item.title).font(.system(size: 13, weight: .semibold)).lineLimit(2)
            if let video = item.video { Text(MediaCard.detail(video)).font(PanelType.caption).foregroundStyle(PanelInk.secondary(scheme)) }
            Text(item.createdAt.formatted()).font(PanelType.caption).foregroundStyle(PanelInk.secondary(scheme))
            HStack(spacing: 4) {
                LibraryPillButton(title: item.kind == .video ? "Play" : "Open", action: openItem)
                    .accessibilityLabel("\(item.kind == .video ? "Play" : "Open") \(item.title)")
                Spacer(minLength: 0)
                // Hidden means out of reach too: not clickable and not in the accessibility tree. The card's own
                // accessibility actions below keep every one of them available to VoiceOver and the keyboard.
                actionButtons.opacity(hover.on ? 1 : 0).allowsHitTesting(hover.on).accessibilityHidden(!hover.on)
            }
        }
        .onDrag { model.fileURL(item).map { NSItemProvider(object: $0 as NSURL) } ?? NSItemProvider() }
        .padding(14).librarySurface(radius: 14, hovered: hover.on)
        .contentShape(Rectangle())
        .onHover { hover.on = $0 }
        .animation(LibraryMotion.hover(reduced), value: hover.on)
        .accessibilityElement(children: .contain)
        .accessibilityAction(named: Text("Show in Finder"), showInFinder)
        .accessibilityAction(named: Text("Rename"), rename)
        .accessibilityAction(named: Text("Remove from Media")) { model.remove(item.id) }
    }

    private func showInFinder() {
        if let url = model.fileURL(item) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    /// Plain buttons rather than a menu, shown on hover; each is also an accessibility action on the card.
    private var actionButtons: some View {
        HStack(spacing: 4) {
            LibraryRoundButton(symbol: "folder", label: "Show \(item.title) in Finder", size: 24, action: showInFinder)
            if let source = item.sourceURL.flatMap(URL.init(string:)) {
                LibraryRoundButton(symbol: "safari", label: "Open the page it came from", size: 24) { openURL(source) }
            }
            LibraryRoundButton(symbol: "pencil", label: "Rename \(item.title)", size: 24, action: rename)
            LibraryRoundButton(symbol: "trash", label: "Remove \(item.title) from Media (the file is kept)", destructive: true, size: 24) { model.remove(item.id) }
        }
    }

    @ViewBuilder private var thumbnail: some View {
        if let image = model.thumbnail(item) { Image(nsImage: image).resizable().scaledToFit() }
        else { Image(systemName: MediaCard.symbol(item.kind)).font(.system(size: 44)).foregroundStyle(Color.primary.opacity(0.5)) }
    }

    private func openItem() {
        if item.kind == .video { playback.item = item }
        else if let url = model.fileURL(item) { NSWorkspace.shared.open(url) }
    }

    private func rename() {
        let alert = NSAlert()
        alert.messageText = "Rename Media"
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        let field = NSTextField(string: item.title)
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)
        alert.accessoryView = field
        if alert.runModal() == .alertFirstButtonReturn { model.rename(item.id, to: field.stringValue) }
    }

    static func symbol(_ kind: MediaKind) -> String {
        switch kind {
        case .pdf: return "doc.richtext"
        case .video: return "film"
        case .image: return "photo"
        }
    }

    static func detail(_ video: VideoMetadata) -> String {
        let seconds = Int(video.duration)
        let size = ByteCountFormatter.string(fromByteCount: Int64(video.byteCount), countStyle: .file)
        return "\(seconds / 60):\(String(format: "%02d", seconds % 60)) · \(Int(video.width)) × \(Int(video.height)) · \(size)"
    }
}

private struct MediaNoMatches: View {
    let query: String
    var body: some View {
        Text("No media matches “\(query.trimmingCharacters(in: .whitespacesAndNewlines))”.")
            .font(.system(size: 12.5)).foregroundStyle(Color.primary.opacity(0.6)).frame(maxWidth: .infinity).padding(40)
    }
}

private struct MediaEmptyState: View {
    let importFiles: () -> Void
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "photo.on.rectangle").font(.system(size: 34, weight: .light)).foregroundStyle(Color.primary.opacity(0.55))
            Text("Your captures and media").font(.system(size: 16, weight: .semibold))
            Text("Import an image, PDF or local video, or use File ▸ Capture Page to Media Library.")
                .font(.system(size: 12.5)).foregroundStyle(Color.primary.opacity(0.6)).multilineTextAlignment(.center)
            LibraryPillButton(title: "Import Media…", prominent: true, action: importFiles).padding(.top, 4)
        }.frame(maxWidth: .infinity).padding(40)
    }
}

/// Playback lives only while the overlay is up: dismissing it stops decoding and releases the file.
private struct MediaPlayerOverlay: View {
    let url: URL
    let title: String
    let done: () -> Void
    @StateObject private var playback = MediaPlaybackState()

    var body: some View {
        ZStack {
            Color.black.opacity(0.55).onTapGesture(perform: done)
            VStack(spacing: 10) {
                HStack {
                    Text(title).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                    Button("Done", action: done).keyboardShortcut(.cancelAction)
                }
                VideoPlayer(player: playback.player).frame(minWidth: 520, minHeight: 320)
            }
            .padding(16).frame(maxWidth: 820, maxHeight: 560)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(.regularMaterial))
        }
        .onAppear { playback.player = AVPlayer(playerItem: AVPlayerItem(asset: LocalVideoImport.asset(url))) }
        .onDisappear { playback.stop() }
    }
}

private final class MediaPlaybackState: ObservableObject {
    @Published var item: MediaItem?
    @Published var player: AVPlayer?
    func stop() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
    deinit {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
    }
}
