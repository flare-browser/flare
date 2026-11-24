import SwiftUI

/// Settings ▸ Advanced ▸ Site Settings: every site with a saved choice, and a way to forget it.
struct RememberedSiteSettings: View {
    @ObservedObject var sites: SitePreferencesModel

    private var entries: [(origin: String, summary: String)] {
        sites.document.sites.compactMap { origin, preference in preference.savedSummary.map { (origin, $0) } }.sorted { $0.origin < $1.origin }
    }

    var body: some View {
        SettingsGroup(title: "Site Settings", footer: "Choices made in a page's Site Settings and permission prompts. Reset forgets them; the site asks again.") {
            let list = entries
            if list.isEmpty {
                SettingsRow(title: "No saved site settings") { EmptyView() }
            }
            ForEach(Array(list.enumerated()), id: \.element.origin) { index, entry in
                if index > 0 { SettingsDivider() }
                SettingsRow(title: entry.origin, subtitle: entry.summary) {
                    Button("Reset") { sites.reset(for: URL(string: entry.origin)) }
                }
            }
        }
    }
}
