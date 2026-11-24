import Foundation

/// One validation boundary for drag previews, tab menus and committed split moves.
enum SplitPlacementFailure: String, Error {
    case notPage, samePage, unavailable, capacity, full
    var message: String {
        switch self {
        case .notPage: return "Drag a tab, rather than a folder or workspace."
        case .samePage: return "Choose another tab to create a split."
        case .unavailable: return "This tab is no longer available."
        case .capacity: return "This Space has reached its saved-tab capacity. Move or close a tab first."
        case .full: return "A split can contain up to four panes."
        }
    }
}

extension SplitDocument {
    func placementProblem(_ payload: DragPayload, beside target: UUID, model: BrowserModel) -> SplitPlacementFailure? {
        guard case .item(let source) = payload else { return .notPage }
        guard source != target else { return .samePage }
        if model.folder(source) != nil || model.folder(target) != nil { return .notPage }
        guard let sourceLocation = model.location(of: source), model.location(of: target) != nil else { return .unavailable }
        guard let workspace = model.workspaces.first(where: { $0.selectableIDs.contains(target) }) else { return .notPage }
        guard workspace.selectableIDs.contains(source) else {
            guard sourceLocation != .archived else { return .unavailable }
            // A deliberate cross-Space drop moves the existing saved entry, preserving its kind and ID.
            // Dry-run the owning model's placement rules so the hover preview agrees with commit.
            var moved = model
            do { try moved.move(source, to: workspace.id) }
            catch ModelError.limitReached { return .capacity }
            catch { return .unavailable }
            return removing(source).canInsert(beside: target, workspace: workspace.id) ? nil : .full
        }
        // Removing the source first permits repositioning an existing pane even in a full group.
        return removing(source).canInsert(beside: target, workspace: workspace.id) ? nil : .full
    }

    func relocating(_ source: UUID, beside target: UUID, workspace: UUID, direction: SplitDirection) -> SplitDocument? {
        guard source != target else { return nil }
        return removing(source).inserting(source, beside: target, workspace: workspace, direction: direction)
    }
}

/// Coordinates are normalized and measured from the top left. A direct center drop opens side by side.
enum SplitDropZone {
    static func direction(x: Double, y: Double) -> SplitDirection? {
        guard x.isFinite, y.isFinite, (0...1).contains(x), (0...1).contains(y) else { return nil }
        let edges: [(SplitDirection, Double)] = [(.left, x), (.right, 1-x), (.top, y), (.bottom, 1-y)]
        guard let nearest = edges.min(by: { $0.1 < $1.1 }) else { return nil }
        return nearest.1 <= 0.28 ? nearest.0 : .right
    }
}
