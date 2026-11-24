import SwiftUI

/// A profile's own settings as a form, shared by the WebKit Settings pane and the Chromium preview's Profile Settings window.
/// Each choice starts at "Same as Flare", which follows Flare's setting as it changes. `update` applies a change to the profile's
/// own choices and saves them; the engine decides what each choice does.
struct ProfileSettingsForm: View {
    let name: String
    let own: ProfileSettings
    let flare: AppSettings
    let update: (_ change: (inout ProfileSettings) -> Void) -> Void
    let close: () -> Void

    private func binding<Value>(_ key: WritableKeyPath<ProfileSettings, Value?>) -> Binding<Value?> {
        Binding(get: { own[keyPath: key] }, set: { value in update { $0[keyPath: key] = value } })
    }

    private func onOff(_ value: Bool) -> String { value ? "On" : "Off" }

    var body: some View {
        SettingsGroup(title: "“\(name)” Settings", footer: "These apply in Spaces that use this profile. Private windows always use Flare's settings.") {
            SettingsPickerRow(title: "Search engine", selection: binding(\.searchEngine)) {
                Text("Same as Flare (\(flare.searchEngine.displayName))").tag(SearchEngine?.none)
                ForEach(SearchEngine.allCases, id: \.self) { Text($0.displayName).tag(SearchEngine?.some($0)) }
            }
            SettingsDivider()
            SettingsPickerRow(title: "Search suggestions", selection: binding(\.searchSuggestions)) {
                Text("Same as Flare (\(onOff(flare.searchSuggestions)))").tag(Bool?.none)
                Text("On").tag(Bool?.some(true))
                Text("Off").tag(Bool?.some(false))
            }
            SettingsDivider()
            SettingsPickerRow(title: "Archive tabs after", selection: binding(\.autoArchive)) {
                Text("Same as Flare (\(flare.autoArchive.displayName))").tag(AutoArchiveInterval?.none)
                ForEach(AutoArchiveInterval.allCases, id: \.self) { Text($0.displayName).tag(AutoArchiveInterval?.some($0)) }
            }
            SettingsDivider()
            SettingsRow(title: "Download location", subtitle: own.downloadFolder.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? "Same as Flare") {
                HStack(spacing: 6) {
                    Button("Change…", action: chooseFolder)
                    if own.downloadFolder != nil { Button("Same as Flare") { update { $0.downloadFolder = nil } } }
                }
            }
            SettingsDivider()
            SettingsPickerRow(title: "Ask where to save each file", selection: binding(\.askWhereToSave)) {
                Text("Same as Flare (\(onOff(flare.askWhereToSave)))").tag(Bool?.none)
                Text("On").tag(Bool?.some(true))
                Text("Off").tag(Bool?.some(false))
            }
            SettingsDivider()
            SettingsPickerRow(title: "New Document opens", selection: binding(\.documentApp)) {
                Text("Same as Flare (\(flare.documentApp.displayName))").tag(DocumentApp?.none)
                ForEach(DocumentApp.allCases, id: \.self) { Text($0.displayName).tag(DocumentApp?.some($0)) }
            }
            SettingsDivider()
            SettingsRow(title: own.settingsSummary) {
                HStack(spacing: 6) {
                    Button("Use Flare's Settings") { update { $0 = ProfileSettings() } }.disabled(own.isEmpty)
                    Button("Done", action: close)
                }
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        update { $0.downloadFolder = url.path }
    }
}

private extension ProfileSettings {
    var settingsSummary: String {
        let count = [searchEngine != nil, searchSuggestions != nil, autoArchive != nil, downloadFolder != nil, askWhereToSave != nil, documentApp != nil].filter { $0 }.count
        return count == 0 ? "Follows all of Flare's settings." : "\(count) setting\(count == 1 ? "" : "s") chosen for this profile."
    }
}
