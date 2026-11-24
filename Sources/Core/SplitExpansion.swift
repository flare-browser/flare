import Foundation

/// "Expand Current Split": the focused pane takes the area and the others keep a sliver, by resizing every divider
/// above it through the ordinary divider-weight path. `SplitExpansion` remembers the layout to restore.
struct SplitExpansion: Equatable {
    /// Relative size each divider gives the panes that are not on the focused pane's path.
    static let collapsedWeight = 0.001

    /// The layout before expanding, and the one expanding produced. Expanded only while the saved layout is still `expanded`.
    var restore: SplitNode
    var expanded: SplitNode

    /// The expansion `restore` and `expanded` describe, or nil when `expanded` is not what expanding `restore` toward one of its
    /// panes produces (a divider was dragged, or the pages changed): then the saved restore layout is stale.
    static func current(restore: SplitNode, expanded: SplitNode) -> SplitExpansion? {
        guard restore != expanded, Set(restore.leaves) == Set(expanded.leaves) else { return nil }
        for leaf in restore.leaves where expanding(restore, toward: leaf) == expanded { return SplitExpansion(restore: restore, expanded: expanded) }
        return nil
    }

    /// One weight list per divider on the path from the root to `leaf`; nil when `leaf` is not in the tree.
    static func steps(_ root: SplitNode, toward leaf: UUID) -> [(branch: UUID, weights: [Double])]? {
        guard root.contains(leaf) else { return nil }
        guard case .branch(let branch) = root else { return [] }
        guard let focused = branch.children.firstIndex(where: { $0.contains(leaf) }),
              let inner = steps(branch.children[focused], toward: leaf) else { return nil }
        let weights = branch.children.indices.map { $0 == focused ? 1.0 : collapsedWeight }
        return [(branch.id, weights)] + inner
    }

    /// `root` with every divider above `leaf` resized by `steps`; nil when the tree does not accept them.
    static func expanding(_ root: SplitNode, toward leaf: UUID) -> SplitNode? {
        guard let steps = steps(root, toward: leaf) else { return nil }
        var result = root
        for step in steps {
            guard let next = result.settingWeights(step.weights, branch: step.branch) else { return nil }
            result = next
        }
        return result
    }
}
