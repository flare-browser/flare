import Foundation

/// The shipped Powerups catalog. Settings, bulk controls and persistence checks share these exact flags.
enum Powerup: String, CaseIterable, Identifiable {
    case tidyTabs, instantLinks, linkPreviews, tidyTitles, tidyDownloads, askPage
    var id: String { rawValue }

    var title: String {
        switch self {
        case .tidyTabs: return "Tidy Tabs"
        case .instantLinks: return "Instant Links"
        case .linkPreviews: return "Link Previews"
        case .tidyTitles: return "Tidy Tab Titles"
        case .tidyDownloads: return "Tidy Downloads"
        case .askPage: return "Ask on Page"
        }
    }

    var detail: String {
        switch self {
        case .tidyTabs: return "Click ✦ beside your Space name to group today’s tabs by website, or by topic with your local model. Undo anytime."
        case .instantLinks: return "Press ⇧↩ in the command bar to open the top result directly. Separate searches with semicolons, or type “folder of …” to gather results with your local model."
        case .linkPreviews: return "Hold ⇧ over a link for a short summary from your local model, or preview automatically on the sites below. The page loads without your cookies."
        case .tidyTitles: return "Pinned tabs and Favorites get shorter, cleaner names. Names you typed yourself are never changed."
        case .tidyDownloads: return "Files called “download.pdf” are renamed after their page. Restore the original from Library ▸ Downloads."
        case .askPage: return "Press ⌘F, then ask about the page or request a summary. Answers come from your local model."
        }
    }

    var flag: WritableKeyPath<AppSettings, Bool> {
        switch self {
        case .tidyTabs: return \.tidyTabsEnabled
        case .instantLinks: return \.instantLinks
        case .linkPreviews: return \.linkSummaries
        case .tidyTitles: return \.tidyTabTitles
        case .tidyDownloads: return \.smartDownloadNames
        case .askPage: return \.askPageEnabled
        }
    }
}

extension AppSettings {
    var allPowerupsEnabled: Bool { Powerup.allCases.allSatisfy { self[keyPath: $0.flag] } }
    mutating func setAllPowerups(_ enabled: Bool) {
        for powerup in Powerup.allCases { self[keyPath: powerup.flag] = enabled }
    }
}
