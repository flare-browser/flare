import Foundation

/// A device a page can be made to look like: the screen size, pixel density, touch-style layout and browser identity
/// DevTools' `Emulation` domain overrides. Built from the developer viewport presets so both engines offer the same
/// devices; the WebKit app only narrows the page (and optionally changes its user agent).
struct DeviceProfile: Equatable {
    let preset: DeveloperViewportPreset
    let width: Int
    let height: Int
    let deviceScaleFactor: Double
    let mobile: Bool
    let userAgent: String?

    var title: String { preset.title }
    var name: String { preset.rawValue }

    /// `Emulation.setDeviceMetricsOverride`.
    var metricsParams: [String: Any] {
        ["width": width, "height": height, "deviceScaleFactor": deviceScaleFactor, "mobile": mobile]
    }

    /// `Emulation.setUserAgentOverride`; an empty agent removes the override.
    var userAgentParams: [String: Any] { ["userAgent": userAgent ?? ""] }
}

enum DeviceEmulation {
    /// The devices offered, in menu order.
    static let profiles: [DeviceProfile] = [
        DeviceProfile(preset: .phone, width: 390, height: 844, deviceScaleFactor: 3, mobile: true, userAgent: DeveloperViewportPreset.phone.userAgent),
        DeviceProfile(preset: .largePhone, width: 430, height: 932, deviceScaleFactor: 3, mobile: true, userAgent: DeveloperViewportPreset.largePhone.userAgent),
        DeviceProfile(preset: .tablet, width: 768, height: 1024, deviceScaleFactor: 2, mobile: true, userAgent: DeveloperViewportPreset.tablet.userAgent),
        DeviceProfile(preset: .laptop, width: 1024, height: 768, deviceScaleFactor: 2, mobile: false, userAgent: nil)
    ]

    /// The device for a preset's raw value. Nil for "off", Responsive, Custom Width and anything unknown.
    static func profile(named name: String) -> DeviceProfile? { profiles.first { $0.name == name } }

    static func serialized(_ value: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(value), let data = try? JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }
}
