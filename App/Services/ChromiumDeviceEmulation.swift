import Foundation

// Device emulation for the Chromium shell. The browser applies the device (`Emulation.*` through DevTools, in
// PageDevTools.mm); the presets and their protocol parameters live in Sources/Core (`DeviceEmulation`).

/// The Emulation parameters for a device preset (its raw value). `{"ok":false}` for "off" or an unknown name. The caller
/// frees the reply with FlareLayoutFreeString.
@_cdecl("FlareLayoutDevicePlan")
public func flareLayoutDevicePlan(_ name: UnsafePointer<CChar>?) -> UnsafeMutablePointer<CChar>? {
    func reply(_ value: [String: Any]) -> UnsafeMutablePointer<CChar>? { strdup(DeviceEmulation.serialized(value)) }
    guard let name, let profile = DeviceEmulation.profile(named: String(cString: name)) else { return reply(["ok": false]) }
    return reply(["ok": true, "name": profile.name, "title": profile.title, "metrics": DeviceEmulation.serialized(profile.metricsParams),
                  "userAgent": DeviceEmulation.serialized(profile.userAgentParams), "hasUserAgent": profile.userAgent != nil, "mobile": profile.mobile,
                  "width": profile.width, "height": profile.height, "deviceScaleFactor": profile.deviceScaleFactor])
}
