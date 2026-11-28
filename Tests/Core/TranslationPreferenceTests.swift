import Foundation

@MainActor
func runTranslationPreferenceTests(root: URL) {
    let choice = PageTranslationPreference(source: "auto", target: "fr-Latn-FR")
    check(choice.sanitized == choice, "translation preferences preserve language identity")
    for bad in [PageTranslationPreference(source: "auto", target: "auto"), .init(source: "en", target: "en"), .init(source: "../en", target: "fr"), .init(source: "auto", target: "fr\n"), .init(source: "auto", target: "")] {
        check(bad.sanitized == nil, "malformed translation language choices are dropped")
    }
    let directory = freshDirectory(root, "translation-preferences")
    let sites = SitePreferencesModel(store: DocumentStore(directory: directory))
    let url = URL(string: "https://translate.example/page")!
    check(sites.update(for: url) { $0.translation = choice }, "translation preferences save through their existing owner")
    let restored = SitePreferencesModel(store: DocumentStore(directory: directory))
    check(restored.values(for: url).translation == choice, "site language choices survive relaunch")
    check(restored.values(for: URL(string: "http://translate.example/page")).translation == nil && restored.values(for: URL(string: "https://other.example/")).translation == nil, "language choices belong to the exact origin")
    let work = restored.forProfile(UUID())
    check(work.values(for: url).translation == nil, "language choices do not leak across Profiles")
    work.update(for: url) { $0.translation = .init(source: "auto", target: "de") }
    check(restored.values(for: url).translation == choice, "another Profile keeps an independent translation choice")
    restored.reset(for: url)
    check(restored.values(for: url).translation == nil, "resetting site preferences clears remembered translation")
}
