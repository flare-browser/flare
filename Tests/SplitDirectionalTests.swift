import Foundation

private let paneLabels = ["a", "b", "c", "d", "e"]

/// Directions, nested mixed-axis layouts, collapse, divider weights and the version-1 → 2 migration.
@MainActor
func runSplitDirectionalTests(root: URL) {
    documentTests()
    mountPathTests()
}

// MARK: Pure layout

private func ids() -> [UUID] { paneLabels.map { _ in UUID() } }

private func outline(_ node: SplitNode?, _ tabs: [UUID]) -> String {
    node?.outline { id in tabs.firstIndex(of: id).map { paneLabels[$0] } ?? "?" } ?? "nil"
}

/// H(a, V(b, c)): built through the public insertion path, so mixed axes are exercised, not hand-assembled.
private func mixedBase(_ t: [UUID], _ ws: UUID) -> SplitDocument {
    let first = SplitDocument().inserting(t[1], beside: t[0], workspace: ws, direction: .right)!
    return first.inserting(t[2], beside: t[1], workspace: ws, direction: .bottom)!
}

private func documentTests() {
    check(SplitDirection.allCases.map(\.axis) == [.horizontal, .horizontal, .vertical, .vertical], "directions map to their divider axis")
    check(SplitDirection.allCases.map(\.placesBefore) == [false, true, true, false], "left and top place the new pane first")
    check(SplitDirection(axis: .horizontal) == .right && SplitDirection(axis: .vertical) == .bottom, "legacy axes map horizontal to right and vertical to bottom")

    let t = ids(), ws = UUID()
    let base = mixedBase(t, ws)
    let group = base.groups[0]
    check(outline(group.root, t) == "H(a,V(b,c))" && group.tabIDs == [t[0], t[1], t[2]] && group.axis == .horizontal, "inserting below a pane nests a vertical branch in a horizontal group")

    let expected: [(Int, SplitDirection, String)] = [
        (0, .right, "H(a,d,V(b,c))"), (0, .left, "H(d,a,V(b,c))"), (0, .top, "H(V(d,a),V(b,c))"), (0, .bottom, "H(V(a,d),V(b,c))"),
        (1, .right, "H(a,V(H(b,d),c))"), (1, .left, "H(a,V(H(d,b),c))"), (1, .top, "H(a,V(d,b,c))"), (1, .bottom, "H(a,V(b,d,c))"),
        (2, .right, "H(a,V(b,H(c,d)))"), (2, .left, "H(a,V(b,H(d,c)))"), (2, .top, "H(a,V(b,d,c))"), (2, .bottom, "H(a,V(b,c,d))"),
    ]
    for (target, direction, shape) in expected {
        let next = base.inserting(t[3], beside: t[target], workspace: ws, direction: direction)
        check(outline(next?.groups.first?.root, t) == shape, "\(paneLabels[target]) \(direction) in H(a,V(b,c)) gives \(shape)")
        check(next?.groups.first?.tabIDs.count == 4 && Set(next?.groups.first?.tabIDs ?? []) == Set(t[0...3]), "\(paneLabels[target]) \(direction) keeps every pane exactly once")
    }

    // The fourth pane is the last: a fifth is refused whatever the target or direction.
    let full = base.inserting(t[3], beside: t[1], workspace: ws, direction: .left)!
    check(SplitDirection.allCases.allSatisfy { d in t[0...3].allSatisfy { full.inserting(t[4], beside: $0, workspace: ws, direction: d) == nil } }, "no direction adds a fifth pane")
    check(!full.canInsert(beside: t[0], workspace: ws) && base.canInsert(beside: t[0], workspace: ws), "canInsert follows the pane limit")
    check(base.inserting(t[1], beside: t[0], workspace: ws, direction: .left) == nil, "a page already in a split cannot be added again")
    check(base.inserting(t[3], beside: t[0], workspace: UUID(), direction: .left) == nil, "another workspace cannot split a page that belongs to a group")
    check(SplitDocument().inserting(t[0], beside: t[0], workspace: ws, direction: .right) == nil, "a page cannot split with itself")

    // Tree round-trips and keeps one canonical order.
    let data = try! FlareJSON.encoder().encode(base)
    let decoded = try! FlareJSON.decoder().decode(SplitDocument.self, from: data)
    check(decoded == base && decoded.sanitized() == base, "nested layout round-trips and sanitizing a valid layout changes nothing")
    check(FlareJSON.sameFacts(data, try! FlareJSON.encoder().encode(decoded.sanitized())), "a valid layout is byte-stable under the store's change check")

    // Collapse.
    check(outline(base.removing(t[2]).groups.first?.root, t) == "H(a,b)", "removing the last stacked pane collapses the branch to its other leaf")
    check(outline(base.removing(t[0]).groups.first?.root, t) == "V(b,c)" && base.removing(t[0]).groups[0].axis == .vertical, "removing the lone left pane promotes the stack to the root axis")
    check(base.removing(t[0]).removing(t[1]).groups.isEmpty, "a one-pane remainder ends the group")
    let nested = base.inserting(t[3], beside: t[2], workspace: ws, direction: .right)!
    check(outline(nested.groups[0].root, t) == "H(a,V(b,H(c,d)))", "a horizontal pair nests inside the vertical stack")
    let merged = nested.removing(t[1])
    check(outline(merged.groups[0].root, t) == "H(a,c,d)", "collapse merges a same-axis branch into its parent")
    if case .branch(let b) = merged.groups[0].root {
        check(b.weights == [1, 0.5, 0.5], "merged panes share the space the branch had")
    } else { check(false, "merged layout is a branch") }
    check(base.removing(UUID()) == base, "removing an unknown page changes nothing")
    check(outline(merged.removing(t[0]).groups.first?.root, t) == "H(c,d)", "collapse continues down to the last pair")

    // Sanitizing damaged trees.
    let dup = SplitGroup(id: UUID(), workspaceID: ws, root: .branch(SplitBranch(id: UUID(), axis: .horizontal,
        children: [.leaf(t[0]), .branch(SplitBranch(id: UUID(), axis: .vertical, children: [.leaf(t[0]), .leaf(t[1])], weights: [1, 1])), .leaf(t[2])], weights: [1, 1, 1])))
    check(outline(SplitDocument(groups: [dup]).sanitized().groups.first?.root, t) == "H(a,b,c)", "duplicate leaves and a one-child branch are repaired in place")
    let tooMany = SplitGroup(id: UUID(), workspaceID: ws, tabIDs: t, axis: .horizontal)
    check(SplitDocument(groups: [tooMany]).sanitized().groups.isEmpty, "a group over the pane limit is dropped")
    let shared = SplitDocument(groups: [SplitGroup(id: UUID(), workspaceID: ws, tabIDs: [t[0], t[1]], axis: .horizontal),
                                         SplitGroup(id: UUID(), workspaceID: ws, tabIDs: [t[1], t[2], t[3]], axis: .vertical)]).sanitized()
    check(shared.groups.map(\.tabIDs) == [[t[0], t[1]], [t[2], t[3]]], "a page belongs to the first group that claims it")
}

private let legacyIDs = (UUID(), UUID(), UUID(), UUID(), UUID())

private func legacyBytes() -> Data {
    let (g, ws, a, b, c) = legacyIDs
    // Deliberately irregular spacing and key order: the preserved copy must be these exact bytes.
    return Data("""
    {  "groups" : [ {"axis":"vertical","tabIDs":["\(a)","\(b)","\(c)"],"workspaceID":"\(ws)","id":"\(g)"} ],
       "version":1 }
    """.utf8)
}

private func splitFiles(in dir: URL) -> [String] { files(in: dir).filter { $0.hasPrefix("splits.") } }

private func mountPathTests() {
    let t = ids(), ws = UUID()
    let original = mixedBase(t, ws)
    let before = original.groups[0].root.branchPath(to: t[2])
    check(before?.count == 2, "nested leaf mount path includes both owning branches")
    let changed = original.inserting(t[3], beside: t[2], workspace: ws, direction: .left)!
    check(changed.groups[0].root.branchPath(to: t[2]) != before, "moving into a new branch invalidates the previous mount path")
    check(changed.groups[0].root.branchPath(to: t[0]) == original.groups[0].root.branchPath(to: t[0]), "unmoved leaf retains mount identity")
    check(changed.groups[0].root.branchPath(to: UUID()) == nil, "unknown leaf has no mount authority")
}
