import Foundation

/// `horizontal` lays panes side by side (a vertical divider); `vertical` stacks them.
enum SplitAxis: String, Codable { case horizontal, vertical }

/// Where a new pane goes relative to the selected pane.
enum SplitDirection: String, Codable, CaseIterable {
    case right, left, top, bottom

    var axis: SplitAxis { self == .right || self == .left ? .horizontal : .vertical }
    var placesBefore: Bool { self == .left || self == .top }

    /// The pre-direction API: a horizontal split adds on the right, a vertical one below.
    init(axis: SplitAxis) { self = axis == .horizontal ? .right : .bottom }
}

/// One divider level. `weights` are relative pane sizes (one per child); they are never rescaled in place, so
/// validating a stored document is exact and a rewrite of unchanged data is byte-stable.
struct SplitBranch: Codable, Equatable, Identifiable {
    var id: UUID
    var axis: SplitAxis
    var children: [SplitNode]
    var weights: [Double]

    var hasValidWeights: Bool {
        weights.count == children.count && weights.allSatisfy { $0.isFinite && $0 > 0 }
    }

    var usableWeights: [Double] { hasValidWeights ? weights : Array(repeating: 1, count: children.count) }
}

/// The canonical layout: a leaf references one tab, a branch splits its space between children. Mixed axes nest.
indirect enum SplitNode: Equatable {
    case leaf(UUID)
    case branch(SplitBranch)

    /// Panes in reading order. The only definition of a group's pane order.
    var leaves: [UUID] {
        switch self {
        case .leaf(let id): return [id]
        case .branch(let branch): return branch.children.flatMap(\.leaves)
        }
    }

    /// Branch identities that own this leaf's mount. A layout change invalidates the old host's path.
    func branchPath(to tab: UUID) -> [UUID]? {
        switch self {
        case .leaf(let id): return id == tab ? [] : nil
        case .branch(let branch):
            for child in branch.children {
                if let path = child.branchPath(to: tab) { return [branch.id] + path }
            }
            return nil
        }
    }

    func contains(_ tab: UUID) -> Bool {
        switch self {
        case .leaf(let id): return id == tab
        case .branch(let branch): return branch.children.contains { $0.contains(tab) }
        }
    }

    /// Stable view key: a pane's tab, or a branch's own id.
    var key: UUID {
        switch self {
        case .leaf(let id): return id
        case .branch(let branch): return branch.id
        }
    }

    /// Compact structure for diagnostics and tests, e.g. `H(a,V(b,c))` with `name` mapping tabs to labels.
    func outline(_ name: (UUID) -> String) -> String {
        switch self {
        case .leaf(let id): return name(id)
        case .branch(let branch):
            return (branch.axis == .horizontal ? "H(" : "V(") + branch.children.map { $0.outline(name) }.joined(separator: ",") + ")"
        }
    }

    /// Keeps the panes `keep` accepts, in order. Emptied branches vanish, a one-child branch becomes that child, and a
    /// branch left directly inside a same-axis branch is merged into it.
    func filtering(_ keep: (UUID) -> Bool) -> SplitNode? {
        switch self {
        case .leaf(let id): return keep(id) ? self : nil
        case .branch(let branch):
            var children: [SplitNode] = [], weights: [Double] = []
            for (child, weight) in zip(branch.children, branch.usableWeights) {
                if let kept = child.filtering(keep) { children.append(kept); weights.append(weight) }
            }
            return SplitNode.merging(SplitBranch(id: branch.id, axis: branch.axis, children: children, weights: weights))
        }
    }

    private static func merging(_ branch: SplitBranch) -> SplitNode? {
        var children: [SplitNode] = [], weights: [Double] = []
        for (child, weight) in zip(branch.children, branch.usableWeights) {
            if case .branch(let inner) = child, inner.axis == branch.axis {
                let total = inner.usableWeights.reduce(0, +)
                for (grandchild, share) in zip(inner.children, inner.usableWeights) {
                    children.append(grandchild); weights.append(weight * share / total)
                }
            } else {
                children.append(child); weights.append(weight)
            }
        }
        switch children.count {
        case 0: return nil
        case 1: return children[0]
        default:
            let valid = weights.allSatisfy { $0.isFinite && $0 > 0 }
            return .branch(SplitBranch(id: branch.id, axis: branch.axis, children: children,
                                       weights: valid ? weights : Array(repeating: 1, count: children.count)))
        }
    }

    /// Adds `new` next to the pane `target`. Inside a branch on the direction's axis the pane becomes a sibling and
    /// takes half of the target's space; otherwise the target is wrapped in a new branch on that axis (mixed layout).
    func inserting(_ new: UUID, beside target: UUID, direction: SplitDirection) -> SplitNode? {
        guard !contains(new) else { return nil }
        switch self {
        case .leaf(let id):
            guard id == target else { return nil }
            let pair: [SplitNode] = direction.placesBefore ? [.leaf(new), self] : [self, .leaf(new)]
            return .branch(SplitBranch(id: UUID(), axis: direction.axis, children: pair, weights: [1, 1]))
        case .branch(var branch):
            branch.weights = branch.usableWeights
            for index in branch.children.indices {
                if case .leaf(let id) = branch.children[index], id == target {
                    if branch.axis == direction.axis {
                        let half = branch.weights[index] / 2
                        let at = direction.placesBefore ? index : index + 1
                        branch.weights[index] = half
                        branch.children.insert(.leaf(new), at: at)
                        branch.weights.insert(half, at: at)
                    } else {
                        guard let wrapped = branch.children[index].inserting(new, beside: target, direction: direction) else { return nil }
                        branch.children[index] = wrapped
                    }
                    return .branch(branch)
                }
                if branch.children[index].contains(target) {
                    guard let grown = branch.children[index].inserting(new, beside: target, direction: direction) else { return nil }
                    branch.children[index] = grown
                    return .branch(branch)
                }
            }
            return nil
        }
    }

    /// Replaces one branch's relative sizes. Nil when the branch is absent or the weights do not fit it.
    func settingWeights(_ weights: [Double], branch id: UUID) -> SplitNode? {
        guard case .branch(var branch) = self else { return nil }
        if branch.id == id {
            guard weights.count == branch.children.count, weights.allSatisfy({ $0.isFinite && $0 > 0 }) else { return nil }
            branch.weights = weights
            return .branch(branch)
        }
        for index in branch.children.indices {
            if let updated = branch.children[index].settingWeights(weights, branch: id) {
                branch.children[index] = updated
                return .branch(branch)
            }
        }
        return nil
    }
}

extension SplitNode: Codable {
    private enum Keys: String, CodingKey { case tab, branch }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: Keys.self)
        if let id = try container.decodeIfPresent(UUID.self, forKey: .tab) {
            self = .leaf(id)
        } else {
            self = .branch(try container.decode(SplitBranch.self, forKey: .branch))
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: Keys.self)
        switch self {
        case .leaf(let id): try container.encode(id, forKey: .tab)
        case .branch(let branch): try container.encode(branch, forKey: .branch)
        }
    }
}

/// Layout references only. BrowserModel remains the sole owner of tabs and their workspace.
struct SplitGroup: Codable, Equatable, Identifiable {
    static let maxNameLength = 80

    var id: UUID
    var workspaceID: UUID
    var root: SplitNode
    /// The user's name for the split; nil shows its pages' titles.
    var name: String?
    /// The layout "Expand Current Split" replaced, saved so Restore still works after a restart. Kept only while the
    /// group's layout is still the one expanding that layout produced (`SplitExpansion.current`).
    var restoreRoot: SplitNode?

    /// Panes in reading order, derived from the layout tree.
    var tabIDs: [UUID] { root.leaves }

    /// The outermost divider axis; a (degenerate) single pane reports horizontal.
    var axis: SplitAxis {
        if case .branch(let branch) = root { return branch.axis }
        return .horizontal
    }

    init(id: UUID, workspaceID: UUID, root: SplitNode, name: String? = nil, restoreRoot: SplitNode? = nil) {
        self.id = id; self.workspaceID = workspaceID; self.root = root; self.name = name; self.restoreRoot = restoreRoot
    }

    /// The saved expansion, when the layout is still the one it produced.
    var expansion: SplitExpansion? {
        guard let restoreRoot, let expansion = SplitExpansion.current(restore: restoreRoot, expanded: root) else { return nil }
        return expansion
    }

    static func cleanName(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return String(trimmed.prefix(maxNameLength))
    }

    /// A flat group of equal panes on one axis; its branch reuses the group id so migrating the same bytes is repeatable.
    /// A single tab is a degenerate group that sanitizing drops.
    init(id: UUID, workspaceID: UUID, tabIDs: [UUID], axis: SplitAxis) {
        self.id = id; self.workspaceID = workspaceID
        self.root = tabIDs.count == 1 ? .leaf(tabIDs[0])
            : .branch(SplitBranch(id: id, axis: axis, children: tabIDs.map { .leaf($0) },
                                  weights: Array(repeating: 1, count: tabIDs.count)))
    }
}

struct SplitDocument: VersionedDocument {
    static let fileName = "splits.json"
    /// 2: nested layout trees with divider weights. 1 (flat `tabIDs` + one axis) is read by `migratingLegacy`.
    static let currentVersion = 2
    static let legacyVersion = 1
    static let maxPanes = 4
    var version = currentVersion
    var groups: [SplitGroup] = []

    func sanitized() -> SplitDocument {
        var ids = Set<UUID>()
        var members = Set<UUID>()
        let valid = groups.compactMap { group -> SplitGroup? in
            guard !ids.contains(group.id) else { return nil }
            var local = Set<UUID>()
            guard let root = group.root.filtering({ !members.contains($0) && local.insert($0).inserted }) else { return nil }
            let tabs = root.leaves
            guard tabs.count >= 2, tabs.count <= Self.maxPanes else { return nil }
            ids.insert(group.id); members.formUnion(tabs)
            return SplitGroup(id: group.id, workspaceID: group.workspaceID, root: root, name: SplitGroup.cleanName(group.name),
                              restoreRoot: root == group.root ? group.restoreRoot : nil)
        }
        return SplitDocument(groups: valid)
    }

    /// A moved or closed page leaves its split. A one-pane remainder becomes an ordinary page.
    func reconciled(with model: BrowserModel) -> SplitDocument {
        var result = sanitized()
        result.groups = result.groups.compactMap { group in
            guard let workspace = model.workspace(group.workspaceID) else { return nil }
            // Favorites, pinned pages and tabs of the Space can all be panes: pinning or favoriting a split keeps it.
            let owned = Set(workspace.selectableIDs)
            guard let root = group.root.filtering({ owned.contains($0) }), root.leaves.count >= 2 else { return nil }
            return SplitGroup(id: group.id, workspaceID: group.workspaceID, root: root, name: group.name,
                              restoreRoot: root == group.root ? group.restoreRoot : nil)
        }
        return result
    }

    func group(containing id: UUID?, in workspace: UUID) -> SplitGroup? {
        guard let id else { return nil }
        return groups.first { $0.workspaceID == workspace && $0.root.contains(id) }
    }

    /// The document with `tab` added beside `selected`, or nil when that is not allowed (same page, a page already in
    /// a split, or `maxPanes` reached).
    func inserting(_ tab: UUID, beside selected: UUID, workspace: UUID, direction: SplitDirection) -> SplitDocument? {
        guard tab != selected, !groups.contains(where: { $0.root.contains(tab) }) else { return nil }
        var next = self
        if let index = groups.firstIndex(where: { $0.workspaceID == workspace && $0.root.contains(selected) }) {
            guard groups[index].tabIDs.count < Self.maxPanes,
                  let root = groups[index].root.inserting(tab, beside: selected, direction: direction) else { return nil }
            next.groups[index].root = root
        } else {
            guard !groups.contains(where: { $0.root.contains(selected) }),
                  let root = SplitNode.leaf(selected).inserting(tab, beside: selected, direction: direction) else { return nil }
            next.groups.append(SplitGroup(id: UUID(), workspaceID: workspace, root: root))
        }
        return next
    }

    func canInsert(beside selected: UUID, workspace: UUID) -> Bool {
        inserting(UUID(), beside: selected, workspace: workspace, direction: .right) != nil
    }

    /// Takes a page out of its split; a branch left with one child collapses into that child.
    func removing(_ tab: UUID) -> SplitDocument {
        var next = self
        next.groups = groups.compactMap { group in
            guard group.root.contains(tab) else { return group }
            guard let root = group.root.filtering({ $0 != tab }), root.leaves.count >= 2 else { return nil }
            return SplitGroup(id: group.id, workspaceID: group.workspaceID, root: root, name: group.name)
        }
        return next
    }

    /// How a list of sibling pages shows in the sidebar: a split whose panes are all in `ordered` is drawn once, as
    /// one row in place of its first pane; its other panes get no row of their own. Splits spread over several lists
    /// (some panes pinned, some not) keep ordinary rows.
    func sidebarGrouping(_ ordered: [UUID], workspace: UUID) -> (leaders: [UUID: SplitGroup], hidden: Set<UUID>) {
        let present = Set(ordered)
        var leaders: [UUID: SplitGroup] = [:], hidden = Set<UUID>()
        for group in groups where group.workspaceID == workspace && group.tabIDs.allSatisfy(present.contains) {
            guard let first = ordered.first(where: group.root.contains) else { continue }
            leaders[first] = group
            hidden.formUnion(group.tabIDs.filter { $0 != first })
        }
        return (leaders, hidden)
    }

    func renaming(_ group: UUID, to name: String?) -> SplitDocument? {
        guard let index = groups.firstIndex(where: { $0.id == group }) else { return nil }
        var next = self
        next.groups[index].name = SplitGroup.cleanName(name)
        return next
    }

    /// The same split, owned by another Space (its pages are moving there).
    func reassigning(_ group: UUID, to workspace: UUID) -> SplitDocument? {
        guard let index = groups.firstIndex(where: { $0.id == group }) else { return nil }
        var next = self
        next.groups[index].workspaceID = workspace
        return next
    }

    func settingWeights(_ weights: [Double], branch: UUID) -> SplitDocument? {
        for index in groups.indices {
            if let root = groups[index].root.settingWeights(weights, branch: branch) {
                var next = self
                next.groups[index].root = root
                return next
            }
        }
        return nil
    }

    // MARK: Version 1

    enum LegacyOutcome: Equatable {
        /// Not a version-1 file: whatever made `DocumentStore.load` fail is not this migration's to handle.
        case notLegacy
        case migrated(SplitDocument)
        case invalid(String)
    }

    private struct LegacyGroup: Decodable {
        var id: UUID
        var workspaceID: UUID
        var tabIDs: [UUID]
        var axis: SplitAxis
    }

    private struct LegacyDocument: Decodable { var groups: [LegacyGroup] }

    /// Reads version-1 bytes into the current model without touching the file. The caller keeps the original bytes in
    /// place; the generic store preserves them byte-for-byte before the first write replaces the file.
    static func migratingLegacy(_ data: Data) -> LegacyOutcome {
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let version = object["version"] as? Int, version == legacyVersion else { return .notLegacy }
        do {
            let legacy = try FlareJSON.decoder().decode(LegacyDocument.self, from: data)
            let groups = legacy.groups.map { SplitGroup(id: $0.id, workspaceID: $0.workspaceID, tabIDs: $0.tabIDs, axis: $0.axis) }
            return .migrated(SplitDocument(groups: groups).sanitized())
        } catch {
            return .invalid("invalid version 1 data: \(error.localizedDescription)")
        }
    }
}
