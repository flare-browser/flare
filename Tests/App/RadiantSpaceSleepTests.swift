import SwiftUI
import Foundation

// The Radiant theme preset's panel accent and contrast, and Space sleeping (policy, settings and its place in the
// idle plan). Windowless; the native discard itself is the existing unload path and is not exercised here.

@MainActor
func runRadiantSpaceSleepTests() {
    radiantTests()
    sleepPolicyTests()
    sleepPlanTests()
    spaceSleepSettingsTests()
}

@MainActor private func radiantTests() {
    guard let radiant = WorkspaceTheme.presets.first(where: { $0.id == "radiant" }) else { check(false, "the Radiant preset exists"); return }
    check(WorkspaceTheme.presets.filter { $0.id == "radiant" }.count == 1 && radiant.theme.points.count == 3, "Radiant is one preset with three colours")
    check(radiant.theme == radiant.theme.sanitized(), "Radiant survives sanitizing unchanged")
    let accent = PanelPalette.accent(for: radiant.theme)
    // #A8133C is a crimson-pink (hue about 343 degrees), outside the red band, so the first colour is calmed and used.
    check(!PanelPalette.isRed(accent) && !PanelPalette.isGrey(accent), "Radiant's panel accent is neither red nor grey")
    check(accent.hsb.s <= 0.621 && accent.hsb.v >= 0.499 && accent.hsb.v <= 0.821, "Radiant's accent is calmed")
    check(PanelPalette.fill(accent).contrast(with: .white) >= ChromiumThemeContrast.textRatio, "white text on Radiant's accent fill reads at 4.5:1")
    for scheme in [ColorScheme.light, .dark] {
        let surface = ChromiumThemeContrast.inkSurface(radiant.theme, scheme: scheme)
        let panel = PanelRGB(surface.r, surface.g, surface.b)
        let text = PanelPalette.text(accent, on: panel)
        check(text.contrast(with: panel) >= ChromiumThemeContrast.textRatio, "Radiant accent text reads at 4.5:1 on its \(scheme) surface")
    }
}

private func page(_ record: UUID, _ space: UUID?, idle: Double, busy: Bool = false, playing: Bool = false, split: Bool = false, restorable: Bool = true) -> SpaceSleepPage {
    SpaceSleepPage(record: record, space: space, idle: idle, busy: busy, playing: playing, inSplit: split, restorable: restorable)
}

private func sleepPolicyTests() {
    typealias S = ChromiumSpaceSleep
    let (a, b, c) = (UUID(), UUID(), UUID())
    let (t1, t2, t3, t4) = (UUID(), UUID(), UUID(), UUID())
    check(SpaceSleepInterval.allCases.map(\.seconds) == [nil, 1800, 3600, 14400], "the sleep choices are Never, 30 min, 1 h and 4 h")
    check(SpaceSleepInterval.allCases.map(\.displayName) == ["Never", "After 30 minutes", "After 1 hour", "After 4 hours"], "sleep choices are labelled")
    check(AppSettings().spaceSleep == .never, "Space sleeping is off by default")
    let idle = [page(t1, a, idle: 7200), page(t2, a, idle: 5000)]
    check(S.sleeping(pages: idle, visibleSpaces: [], interval: .never).isEmpty, "Never sleeps nothing")
    check(S.sleeping(pages: idle, visibleSpaces: [], interval: .hour1) == [t1, t2], "a Space idle past the interval sleeps whole")
    check(S.sleeping(pages: idle, visibleSpaces: [], interval: .hours4).isEmpty, "not yet idle for 4 h")
    check(S.sleeping(pages: idle, visibleSpaces: [a], interval: .minutes30).isEmpty, "a Space on screen never sleeps")
    // One recently used page keeps its whole Space awake.
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t2, a, idle: 60)], visibleSpaces: [], interval: .minutes30).isEmpty, "a recently used page keeps the Space awake")
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t2, a, idle: 9000, playing: true)], visibleSpaces: [], interval: .minutes30).isEmpty, "audio keeps the Space awake")
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t2, a, idle: 9000, busy: true)], visibleSpaces: [], interval: .minutes30).isEmpty, "a loading or visible page keeps the Space awake")
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t2, a, idle: .infinity)], visibleSpaces: [], interval: .minutes30).isEmpty, "an unknown idle time keeps the Space awake")
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t2, a, idle: 9000, split: true)], visibleSpaces: [], interval: .minutes30) == [t1], "a split pane is never discarded")
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t2, a, idle: 9000, restorable: false)], visibleSpaces: [], interval: .minutes30) == [t1], "a page with nothing to come back to stays")
    // Spaces are judged separately; Favorites and unplaced pages neither sleep nor keep a Space awake.
    let mixed = [page(t1, a, idle: 9000), page(t2, b, idle: 10), page(t3, nil, idle: 10), page(t4, c, idle: 9000)]
    check(S.sleeping(pages: mixed, visibleSpaces: [c], interval: .minutes30) == [t1], "each Space is judged on its own pages")
    check(S.sleeping(pages: [page(t1, a, idle: 9000), page(t3, nil, idle: 9000)], visibleSpaces: [], interval: .minutes30) == [t1], "Favorites never sleep with a Space")
    check(S.sleeping(pages: [], visibleSpaces: [], interval: .minutes30).isEmpty, "no pages, nothing to sleep")
}

private func sleepPlanTests() {
    let (a, b) = (UUID(), UUID())
    let (tabA, tabB, tabSplit, tabPlay, fav, pinned) = (UUID(), UUID(), UUID(), UUID(), UUID(), UUID())
    func record(_ id: UUID) -> TabRecord { TabRecord(id: id, url: "https://example.com/\(id.uuidString.prefix(4))", title: "T") }
    let saved = SavedPage(id: pinned, url: "https://pinned.example/", title: "Pinned")
    let favorite = SavedPage(id: fav, url: "https://fav.example/", title: "Fav")
    var spaceB = Workspace(id: b, name: "B", icon: nil, color: .gray, pinTree: [.page(saved)], tabs: [record(tabB), record(tabSplit), record(tabPlay)])
    spaceB.favorites = [favorite]
    let spaceA = Workspace(id: a, name: "A", icon: nil, color: .gray, pinTree: [], tabs: [record(tabA)])
    let model = BrowserModel(selectedWorkspaceID: a, workspaces: [spaceA, spaceB])
    let splits = SplitDocument(groups: [SplitGroup(id: UUID(), workspaceID: b, tabIDs: [tabSplit, tabPlay], axis: .horizontal)])
    func live(_ browser: Int, _ id: UUID, idle: Double, url: String? = nil) -> ChromiumLivePage {
        ChromiumLivePage(browser: browser, record: id, idle: idle, visible: false, loading: false, url: url)
    }
    let pages = [live(1, tabA, idle: 5), live(2, tabB, idle: 2000), live(3, tabSplit, idle: 2000), live(4, tabPlay, idle: 2000),
                 live(5, pinned, idle: 2000, url: "https://pinned.example/"), live(6, fav, idle: 2000, url: "https://fav.example/")]
    func plan(_ sleep: SpaceSleepInterval, playing: Set<Int> = [], unloadAfter: TimeInterval? = nil, visible: Set<UUID>? = nil) -> ChromiumIdlePlan {
        ChromiumTabUnloading.plan(pages: pages, playing: playing, model: model, splits: splits, viewing: [tabA], now: Date(), unloadAfter: unloadAfter,
                                  sleepAfter: sleep, visibleSpaces: visible ?? [a], interval: { _ in .off })
    }
    check(plan(.never, unloadAfter: 3600).unload.isEmpty, "with sleeping off a 2000 s idle page stays loaded")
    // The pinned page counts as Space B's and sleeps with it at its saved address; the Favorite and the split panes stay.
    check(Set(plan(.minutes30, unloadAfter: 3600).unload) == [2, 5], "an idle Space discards its tab and pinned page, not its split panes or Favorite")
    check(plan(.hour1, unloadAfter: 3600).unload.isEmpty, "not asleep until idle for the whole interval")
    check(plan(.minutes30, unloadAfter: 3600, visible: [a, b]).unload.isEmpty, "a Space shown in any window stays awake")
    check(plan(.minutes30, playing: [4], unloadAfter: 3600).unload.isEmpty, "audio in a Space keeps all its tabs loaded")
    check(plan(.minutes30, unloadAfter: .infinity).unload.sorted() == [2, 5], "sleeping does not depend on the idle sweep's own threshold")
    check(plan(.minutes30, unloadAfter: 3600).unload.count == Set(plan(.minutes30, unloadAfter: 3600).unload).count, "a page is listed once")
}

private func spaceSleepSettingsTests() {
    var settings = AppSettings()
    settings.spaceSleep = .hours4
    let data = (try? JSONEncoder().encode(settings)) ?? Data()
    check((try? JSONDecoder().decode(AppSettings.self, from: data))?.spaceSleep == .hours4, "the sleep choice round-trips")
    check((try? JSONDecoder().decode(AppSettings.self, from: Data("{\"spaceSleep\":\"nonsense\"}".utf8)))?.spaceSleep == .never, "an unknown sleep choice falls back to Never")
    check((try? JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)))?.spaceSleep == .never, "a settings file without the choice reads Never")
    if let panes = try? String(contentsOfFile: "App/Settings/SettingsPanes.swift", encoding: .utf8) {
        check(panes.contains("Sleep inactive Spaces after") && panes.contains("model.binding(\\.spaceSleep)"), "Settings > Advanced offers the sleep choice")
    }
    if let bridge = try? String(contentsOfFile: "App/Bridge/LayoutBridge.swift", encoding: .utf8) {
        check(bridge.contains("sleepAfter: settings.spaceSleep"), "the idle plan reads the sleep setting")
    }
}
