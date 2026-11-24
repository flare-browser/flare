import Foundation

// Windowless. Passwords and autofill are Chrome's own; these checks cover Flare's part: the three
// preference names, the manager addresses and commands, and the private-window rule, asked through the real layout bridge.
// Nothing here opens Chromium, a keychain or the network.

func runAutofillSettingsTests(ask: (String, [String: Any]) -> [String: Any]) {
    func info(private isPrivate: Bool) -> [String: Any]? { ask("autofillInfo", isPrivate ? ["isPrivate": true] : [:])["autofill"] as? [String: Any] }
    guard let normal = info(private: false), let hidden = info(private: true) else { check(false, "the layout answers autofillInfo"); return }
    let switches = normal["switches"] as? [[String: String]] ?? []
    check(switches.map { $0["pref"] } == ["credentials_enable_service", "autofill.profile_enabled", "autofill.credit_card_enabled"],
          "the three switches are Chrome's password, address and payment card preferences")
    check(switches.map { $0["id"] } == ["passwords", "addresses", "payments"] && Set(switches.compactMap { $0["title"] }).count == 3, "each switch has its own identity and title")
    let managers = normal["managers"] as? [[String: Any]] ?? []
    check(managers.compactMap { $0["url"] as? String } == ["chrome://password-manager/passwords", "chrome://settings/autofill", "chrome://settings/payments"],
          "the managers are Chrome's own pages")
    check(managers.map { $0["command"] as? String } == ["IDC_SHOW_PASSWORD_MANAGER", "IDC_SHOW_PAYMENT_METHODS", "IDC_SHOW_PAYMENT_METHODS"],
          "each manager opens through a Chrome command; addresses, which has none of its own, borrows the payment methods tab")
    check(managers.compactMap { $0["opens"] as? String } == ["chrome://password-manager/passwords", "chrome://settings/payments", "chrome://settings/payments"],
          "a manager says which page its command opens, so only the addresses page needs one more navigation")
    check(managers.map { $0["id"] as? String } == switches.map { $0["id"] }, "managers and switches share identities")
    check(normal["editable"] as? Bool == true && normal["isPrivate"] as? Bool == false, "a normal window may change its profile's switches")
    check(hidden["editable"] as? Bool == false && hidden["isPrivate"] as? Bool == true, "a private window never changes the switches")
    check(NSDictionary(dictionary: normal).isEqual(to: ["switches": normal["switches"]!, "managers": normal["managers"]!, "editable": true, "isPrivate": false]),
          "the reply carries nothing else, so nothing about a saved login can reach the layout")
    check((hidden["switches"] as? [[String: String]]) == switches && (hidden["managers"] as? [[String: Any]])?.count == managers.count,
          "a private window sees the same managers and switches, read-only")
}
