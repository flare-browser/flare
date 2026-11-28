import Foundation

/// One live Chromium page, as the native shell reports it to the idle sweep.
struct ChromiumLivePage: Codable, Equatable {
    var browser: Int
    var record: UUID
    /// Seconds since the page was last on screen in its window.
    var idle: Double
    /// On screen now, or otherwise in use by the shell (being opened, closed or joined to a split).
    var visible: Bool
    var loading: Bool
    var url: String?
}

/// What an idle sweep may do, before the shell has asked each page whether it holds edited fields.
struct ChromiumIdlePlan: Codable, Equatable {
    /// Pages to close while their records stay in the sidebar.
    var unload: [Int] = []
    /// Ordinary tabs due for the Archive (their Space's Auto-Archive interval).
    var archive: [UUID] = []
}

/// Chromium keeps a renderer per open page, so pages left alone are unloaded: the browser closes, the record keeps its
/// address, title and icon, and choosing it loads the page again. The WebKit app has no separate rule for this (its
/// pages share fewer processes and it frees them only through Auto-Archive); the guards are the ones its Auto-Archive
/// sweep uses: never a page on screen, loading, playing media or in a split, and the shell also asks for edited fields.
enum ChromiumTabUnloading {
    /// How long a page stays loaded after it was last on screen.
    static let idleSeconds: TimeInterval = 3600
    /// Keep recently used pages warm, but reclaim older background pages in busy sessions.
    static let loadedTabTarget = 12
    static let minimumBudgetIdle: TimeInterval = 120

    /// - Parameters:
    ///   - viewing: the page each open window shows.
    ///   - playing: browsers with media playing.
    ///   - sleepAfter: Space sleeping (`ChromiumSpaceSleep`); `visibleSpaces` are the Spaces open in a window.
    ///   - interval: each Space's Auto-Archive interval (its profile's choice over Flare's).
    static func plan(pages: [ChromiumLivePage], playing: Set<Int>, model: BrowserModel, splits: SplitDocument, viewing: Set<UUID>,
                     now: Date, unloadAfter: TimeInterval? = nil, sleepAfter: SpaceSleepInterval = .never,
                     visibleSpaces: Set<UUID> = [], interval: (UUID) -> AutoArchiveInterval) -> ChromiumIdlePlan {
        let busy = Set(pages.filter { $0.visible || $0.loading || playing.contains($0.browser) }.map(\.record))
        let split = Set(splits.groups.flatMap(\.tabIDs))
        // As in the WebKit sweep, a split on screen protects all its panes from the Archive.
        let shownSplit = Set(splits.groups.filter { !viewing.isDisjoint(with: $0.tabIDs) }.flatMap(\.tabIDs))
        var plan = ChromiumIdlePlan()
        plan.archive = model.inactiveTabs(now: now, interval: interval, excluding: busy.union(viewing).union(shownSplit))
        let threshold = unloadAfter ?? idleSeconds
        let archiving = Set(plan.archive)
        let eligible: (ChromiumLivePage) -> Bool = { page in
            guard page.idle.isFinite, !busy.contains(page.record), !viewing.contains(page.record),
                  !split.contains(page.record), !archiving.contains(page.record) else { return false }
            switch model.location(of: page.record) {
            case .regular(let space):
                // A blank tab has nothing to come back to.
                return model.workspace(space)?.tabs.first { $0.id == page.record }?.url != nil
            case .pinned, .favorite:
                // A pinned tab or Favorite reloads at its saved address, so it is unloaded only while it shows that page.
                guard let saved = model.savedPage(page.record), !saved.url.isEmpty else { return false }
                return page.url == saved.url
            case .archived, nil: return false
            }
        }
        // A sleeping Space discards every page the rules above allow, whatever its own idle time.
        let sleepers = ChromiumSpaceSleep.sleeping(pages: pages.map { page in
            let space: UUID?
            switch model.location(of: page.record) {
            case .regular(let id), .pinned(let id): space = id
            case .favorite, .archived, nil: space = nil
            }
            return SpaceSleepPage(record: page.record, space: space, idle: page.idle, busy: page.visible || page.loading || viewing.contains(page.record),
                                  playing: playing.contains(page.browser), inSplit: split.contains(page.record), restorable: eligible(page))
        }, visibleSpaces: visibleSpaces, interval: sleepAfter)
        plan.unload = pages.filter { sleepers.contains($0.record) }.map(\.browser)
        guard threshold.isFinite, threshold >= 0 else { return plan }
        let useBudget = unloadAfter == nil && pages.count > loadedTabTarget
        let minimumIdle = useBudget ? minimumBudgetIdle : threshold
        let candidates = pages.filter { $0.idle >= minimumIdle && eligible($0) && !sleepers.contains($0.record) }
        plan.unload += candidates.filter { $0.idle >= threshold }.map(\.browser)
        if useBudget {
            let excess = max(0, pages.count - loadedTabTarget - plan.unload.count)
            let oldest = candidates.filter { $0.idle < threshold }.sorted {
                if $0.idle != $1.idle { return $0.idle > $1.idle }
                return $0.browser < $1.browser
            }
            plan.unload += oldest.prefix(excess).map(\.browser)
        }
        return plan
    }
}
