// Stored settings from before Chromium's landing page was removed as an option still load, and carry no blank-page choice.
import Foundation

func runNewTabSettingsTests() {
    for stored in [#"{"showStartPageContent":false}"#, #"{"showStartPageContent":true}"#, "{}", #"{"showStartPageContent":"no"}"#] {
        let settings = try? JSONDecoder().decode(AppSettings.self, from: Data(stored.utf8))
        check(settings != nil && settings?.homepage == nil, "settings \(stored) load with no homepage, so new tabs use the start page")
        let reencoded = settings.flatMap { try? JSONEncoder().encode($0) }.flatMap { String(data: $0, encoding: .utf8) } ?? ""
        check(!reencoded.contains("showStartPageContent"), "the retired start-page switch is no longer written")
    }
}
