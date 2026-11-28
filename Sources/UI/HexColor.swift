import SwiftUI
import AppKit

extension WorkspaceTheme {
    static func color(_ hex: String) -> Color {
        let rgb = Self.rgb(hex) ?? Self.rgb(Self.defaultPrimary)!
        return Color(red: rgb.r, green: rgb.g, blue: rgb.b)
    }
    static func hex(_ color: Color) -> String {
        guard let rgb = NSColor(color).usingColorSpace(.sRGB) else { return "#8F61D9" }
        func channel(_ value: CGFloat) -> Int { value.isFinite ? Int((min(1, max(0, value)) * 255).rounded()) : 0 }
        return String(format: "#%02X%02X%02X", channel(rgb.redComponent), channel(rgb.greenComponent), channel(rgb.blueComponent))
    }
}
