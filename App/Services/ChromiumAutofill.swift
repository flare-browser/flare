import Foundation

/// Passwords and autofill in the Chromium app are Chrome's own: its password manager and its address and payment card
/// autofill run in the engine, per profile. Flare owns only three things: where its menu opens each manager, which Chrome
/// preference each on/off switch is, and the rule that a private window never changes them or offers to remember anything.
enum ChromiumAutofill {
    struct Switch: Encodable, Equatable {
        var id: String
        /// The Chrome preference the switch is, read and written through the profile's request context.
        var pref: String
        var title: String
    }
    struct Manager: Encodable, Equatable {
        var id: String
        var title: String
        /// Where the person should land. Flare's saved pages are web pages only, so a chrome:// page opens through Chrome.
        var url: String
        /// The Chrome command that opens a tab in the window's own profile.
        var command: String
        /// The page that command opens. Chrome has no command for the addresses page, so the shell navigates the tab the
        /// payment methods command opened (`opens`) on to `url`; where `opens` equals `url` the tab is already right.
        var opens: String
    }
    struct Info: Encodable, Equatable {
        var switches: [Switch]
        var managers: [Manager]
        /// False in a private window: Chrome keeps nothing there, and Flare does not offer to change the profile's choices from it.
        var editable: Bool
        var isPrivate: Bool
    }

    static let switches = [
        Switch(id: "passwords", pref: "credentials_enable_service", title: "Offer to Save Passwords"),
        Switch(id: "addresses", pref: "autofill.profile_enabled", title: "Save and Fill Addresses"),
        Switch(id: "payments", pref: "autofill.credit_card_enabled", title: "Save and Fill Payment Methods"),
    ]
    static let managers = [
        Manager(id: "passwords", title: "Passwords…", url: "chrome://password-manager/passwords", command: "IDC_SHOW_PASSWORD_MANAGER", opens: "chrome://password-manager/passwords"),
        Manager(id: "addresses", title: "Addresses…", url: "chrome://settings/autofill", command: "IDC_SHOW_PAYMENT_METHODS", opens: "chrome://settings/payments"),
        Manager(id: "payments", title: "Payment Methods…", url: "chrome://settings/payments", command: "IDC_SHOW_PAYMENT_METHODS", opens: "chrome://settings/payments"),
    ]

    static func info(isPrivate: Bool) -> Info {
        Info(switches: switches, managers: managers, editable: !isPrivate, isPrivate: isPrivate)
    }
}
