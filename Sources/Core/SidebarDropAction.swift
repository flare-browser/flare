import Foundation

/// One row has thin reorder edges and a larger center target. Folder centers keep their nesting behavior.
enum SidebarDropAction: Equatable {
    case place(DropIntent)
    case split(SplitDirection)

    static func at(y: Double, height: Double, folder: Bool, copy: Bool, sourceIsFolder: Bool = false) -> Self? {
        guard y.isFinite, height.isFinite, height > 0, (0...height).contains(y) else { return nil }
        let edge = min(7, height * 0.25)
        if y < edge { return .place(.before) }
        if y > height - edge { return .place(.after) }
        if folder { return .place(.into) }
        // Option-drag retains the existing copy/reorder behavior. A folder cannot become a web pane.
        if copy || sourceIsFolder { return .place(y < height / 2 ? .before : .after) }
        return .split(.right)
    }
}
