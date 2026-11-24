import Foundation

/// A saved topic labels consecutive ordinary tabs. Ownership follows tab IDs; stale members
/// are removed when tabs move, close or become pins. A manual reorder ends a topic at each gap.
struct TabTopic: Codable, Equatable {
    var label: String
    var ids: [UUID]

    static func reconciled(_ groups: [TabTopic], tabs: [TabRecord]) -> [TabTopic] {
        let live = Set(tabs.map(\.id))
        var labels: [UUID: String] = [:]
        for group in groups.prefix(BrowserModel.maxTabsPerWorkspace) {
            let label = String(group.label.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
                .map(String.init).joined().trimmingCharacters(in: .whitespacesAndNewlines).prefix(TopicTidying.maxLabel))
            guard !label.isEmpty else { continue }
            for id in group.ids where live.contains(id) && labels[id] == nil { labels[id] = label }
        }
        var result: [TabTopic] = []
        var lastWasLabeled = false
        for tab in tabs {
            guard let label = labels[tab.id] else { lastWasLabeled = false; continue }
            if lastWasLabeled, result.last?.label == label { result[result.count - 1].ids.append(tab.id) }
            else { result.append(TabTopic(label: label, ids: [tab.id])) }
            lastWasLabeled = true
        }
        return result
    }
}

extension Workspace {
    var visibleTopics: [TabTopic] { TabTopic.reconciled(topics, tabs: tabs) }
}

extension BrowserModel {
    mutating func setTabTopics(_ groups: [TabTopic], in workspace: UUID) throws {
        guard let w = index(of: workspace) else { throw ModelError.unknownWorkspace }
        workspaces[w].topics = TabTopic.reconciled(groups, tabs: workspaces[w].tabs)
    }
}
