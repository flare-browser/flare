import SwiftUI

/// What a pinned folder card says about its contents. Direct children only: the card reads as "this folder holds N things".
enum SidebarFolderCard {
    static func count(_ folder: PinFolder) -> Int { folder.children.count }
    static func countText(_ folder: PinFolder) -> String { String(count(folder)) }
    /// Spoken beside the folder name ("Work, folder, 3 items").
    static func spoken(_ folder: PinFolder) -> String {
        let n = count(folder)
        return "\(folder.name), folder, \(n) \(n == 1 ? "item" : "items")"
    }
    static func symbol(_ folder: PinFolder) -> String {
        return folder.collapsed ? "folder" : "folder.fill"
    }
}

/// A pinned folder as a rounded card: icon, name, item count and a collapse chevron. The caller owns the button, hover and drag/drop.
struct SidebarFolderCardLabel: View {
    let folder: PinFolder
    var hovered = false
    /// Inside a folder card the card is the backing, so the header row draws none of its own.
    var inCard = false
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let palette = SidebarPalette(scheme: scheme)
        let shape = RoundedRectangle(cornerRadius: SidebarMetrics.rowRadius, style: .continuous)
        HStack(spacing: 8) {
            Image(systemName: SidebarFolderCard.symbol(folder)).font(.system(size: 13)).frame(width: SidebarMetrics.rowIcon)
                .foregroundStyle(.secondary).accessibilityHidden(true)
            Text(folder.name).font(.system(size: 14.5, weight: .regular)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
            Image(systemName: "chevron.up").font(.system(size: 9, weight: .bold)).foregroundStyle(.tertiary)
                .rotationEffect(.degrees(folder.collapsed ? 180 : 0)).frame(width: 10)
                .animation(FlareChrome.disclosure(reduced), value: folder.collapsed).accessibilityHidden(true)
            Spacer(minLength: 0)
            Text(SidebarFolderCard.countText(folder)).font(.system(size: 12, weight: .medium)).monospacedDigit().foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(.horizontal, 10)
        .background(shape.fill(Color.primary.opacity(inCard ? (hovered ? palette.tileHover : 0) : (hovered ? palette.tile + palette.tileHover : palette.tile))))
    }
}


/// The pinned rows cut into what the sidebar draws: a top-level folder and everything under it become one card ;
/// other rows stand alone.
struct SidebarPinSegment: Identifiable {
    var rows: [PinRow]
    var card: Bool
    var id: UUID { rows[0].id }
    static func segments(_ rows: [PinRow]) -> [SidebarPinSegment] {
        var out: [SidebarPinSegment] = []
        for row in rows {
            if row.depth > 0, let last = out.last, last.card { out[out.count - 1].rows.append(row); continue }
            if case .folder = row.node, row.depth == 0 { out.append(SidebarPinSegment(rows: [row], card: true)) }
            else { out.append(SidebarPinSegment(rows: [row], card: false)) }
        }
        return out
    }
}
