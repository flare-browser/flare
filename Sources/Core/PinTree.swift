import Foundation

// The pinned area of one workspace is a single ordered tree. A folder owns its children by containment, so a page has
// exactly one parent, a cycle cannot be represented, and order is just array order. Nothing else records hierarchy.

struct PinFolder: Codable, Equatable, Identifiable {
    var id: UUID
    var name: String
    var collapsed: Bool
    var children: [PinNode]
    // Files written by older versions may carry a `live` key; it is ignored, so such a folder loads as a plain folder.
}

enum PinNode: Codable, Equatable, Identifiable {
    case page(SavedPage)
    case folder(PinFolder)

    var id: UUID {
        switch self {
        case .page(let page): return page.id
        case .folder(let folder): return folder.id
        }
    }

    private enum CodingKeys: String, CodingKey { case type, page, folder }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        switch try c.decode(String.self, forKey: .type) {
        case "page": self = .page(try c.decode(SavedPage.self, forKey: .page))
        case "folder": self = .folder(try c.decode(PinFolder.self, forKey: .folder))
        case let other:
            throw DecodingError.dataCorruptedError(forKey: .type, in: c, debugDescription: "unknown pinned item type \(other)")
        }
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .page(let page):
            try c.encode("page", forKey: .type)
            try c.encode(page, forKey: .page)
        case .folder(let folder):
            try c.encode("folder", forKey: .type)
            try c.encode(folder, forKey: .folder)
        }
    }

    /// How many folder levels this node contains, itself included (a page is 0).
    var folderLevels: Int {
        switch self {
        case .page: return 0
        case .folder(let folder): return 1 + (folder.children.map(\.folderLevels).max() ?? 0)
        }
    }
}

/// A pinned-area row as the sidebar draws it.
struct PinRow: Identifiable, Equatable {
    var node: PinNode
    var depth: Int
    var id: UUID { node.id }
}

struct FolderInfo: Equatable, Identifiable {
    var id: UUID
    var name: String
    var depth: Int
}

extension Array where Element == PinNode {
    /// Every page in display order, whether or not its folder is collapsed.
    var pages: [SavedPage] {
        var result: [SavedPage] = []
        collectPages(into: &result)
        return result
    }

    private func collectPages(into result: inout [SavedPage]) {
        for node in self {
            switch node {
            case .page(let page): result.append(page)
            case .folder(let folder): folder.children.collectPages(into: &result)
            }
        }
    }

    var folderInfos: [FolderInfo] {
        var result: [FolderInfo] = []
        collectFolderInfos(depth: 1, into: &result)
        return result
    }

    private func collectFolderInfos(depth: Int, into result: inout [FolderInfo]) {
        for node in self {
            if case .folder(let folder) = node {
                result.append(FolderInfo(id: folder.id, name: folder.name, depth: depth))
                folder.children.collectFolderInfos(depth: depth + 1, into: &result)
            }
        }
    }

    func node(_ id: UUID) -> PinNode? {
        for node in self {
            if node.id == id { return node }
            if case .folder(let folder) = node, let hit = folder.children.node(id) { return hit }
        }
        return nil
    }

    func containsNode(_ id: UUID) -> Bool { node(id) != nil }

    /// Depth of a folder (1 for a top-level folder), or nil if there is no such folder.
    func folderDepth(_ id: UUID) -> Int? { folderDepth(id, base: 1) }

    private func folderDepth(_ id: UUID, base: Int) -> Int? {
        for node in self {
            guard case .folder(let folder) = node else { continue }
            if folder.id == id { return base }
            if let hit = folder.children.folderDepth(id, base: base + 1) { return hit }
        }
        return nil
    }

    /// The parent folder (nil at top level) and the ordered sibling IDs of a node.
    func siblings(of id: UUID) -> (parent: UUID?, ids: [UUID])? { siblings(of: id, parent: nil) }

    private func siblings(of id: UUID, parent: UUID?) -> (parent: UUID?, ids: [UUID])? {
        if contains(where: { $0.id == id }) { return (parent, map(\.id)) }
        for node in self {
            if case .folder(let folder) = node, let hit = folder.children.siblings(of: id, parent: folder.id) { return hit }
        }
        return nil
    }

    /// Folders that contain this node, outermost first; empty at top level, nil if the node isn't in the tree.
    func ancestorFolderIDs(of id: UUID) -> [UUID]? {
        for node in self {
            if node.id == id { return [] }
            if case .folder(let folder) = node, let inner = folder.children.ancestorFolderIDs(of: id) { return [folder.id] + inner }
        }
        return nil
    }

    /// Ordered child IDs of a folder, or of the top level when `folder` is nil.
    func childIDs(of folder: UUID?) -> [UUID]? {
        guard let folder else { return map(\.id) }
        guard case .folder(let f)? = node(folder) else { return nil }
        return f.children.map(\.id)
    }

    /// Rows for the sidebar: children of collapsed folders are left out.
    func rows(depth: Int = 0) -> [PinRow] {
        flatMap { node -> [PinRow] in
            guard case .folder(let folder) = node, !folder.collapsed else { return [PinRow(node: node, depth: depth)] }
            return [PinRow(node: node, depth: depth)] + folder.children.rows(depth: depth + 1)
        }
    }

    @discardableResult
    mutating func removeNode(_ id: UUID) -> PinNode? {
        if let i = firstIndex(where: { $0.id == id }) { return remove(at: i) }
        for i in indices {
            guard case .folder(var folder) = self[i], let hit = folder.children.removeNode(id) else { continue }
            self[i] = .folder(folder)
            return hit
        }
        return nil
    }

    /// Inserts under `parent` (top level when nil) before the sibling `anchor` (at the end when nil).
    /// Returns false, changing nothing, if the folder or anchor is not where it must be.
    mutating func insertNode(_ node: PinNode, parent: UUID?, before anchor: UUID?) -> Bool {
        guard let parent else {
            if let anchor {
                guard let i = firstIndex(where: { $0.id == anchor }) else { return false }
                insert(node, at: i)
            } else {
                append(node)
            }
            return true
        }
        return withFolder(parent) { $0.children.insertNode(node, parent: nil, before: anchor) } ?? false
    }

    /// Replaces a node with a list of nodes at the same position and returns what was replaced.
    @discardableResult
    mutating func replaceNode(_ id: UUID, with replacement: [PinNode]) -> PinNode? {
        if let i = firstIndex(where: { $0.id == id }) {
            let old = self[i]
            replaceSubrange(i...i, with: replacement)
            return old
        }
        for i in indices {
            guard case .folder(var folder) = self[i], let hit = folder.children.replaceNode(id, with: replacement) else { continue }
            self[i] = .folder(folder)
            return hit
        }
        return nil
    }

    @discardableResult
    mutating func withFolder<R>(_ id: UUID, _ body: (inout PinFolder) -> R) -> R? {
        for i in indices {
            guard case .folder(var folder) = self[i] else { continue }
            if folder.id == id {
                let result = body(&folder)
                self[i] = .folder(folder)
                return result
            }
            if let result = folder.children.withFolder(id, body) {
                self[i] = .folder(folder)
                return result
            }
        }
        return nil
    }

    mutating func updatePage(_ id: UUID, _ body: (inout SavedPage) -> Void) -> Bool {
        for i in indices {
            switch self[i] {
            case .page(var page) where page.id == id:
                body(&page)
                self[i] = .page(page)
                return true
            case .folder(var folder):
                if folder.children.updatePage(id, body) { self[i] = .folder(folder); return true }
            default: break
            }
        }
        return false
    }

    var folderCount: Int {
        reduce(0) { total, node in
            guard case .folder(let folder) = node else { return total }
            return total + 1 + folder.children.folderCount
        }
    }
}
