import Foundation

struct ExtensionCommandDescriptor: Equatable, Identifiable {
    var installation: UUID
    /// nil invokes the extension's main action; otherwise this is its manifest command ID.
    var command: String?
    var extensionName: String
    var title: String
    var shortcut: String?
    var id: String { installation.uuidString + ":" + (command ?? "_action") }
}
