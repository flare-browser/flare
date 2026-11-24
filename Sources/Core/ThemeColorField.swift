import Foundation

/// The color picker's field: a square where a handle's position is its color. The angle around the centre is the hue
/// and the distance from the centre is the saturation, so the middle is grey and the edge is the most vivid; brightness
/// is fixed, because the theme's intensity and appearance decide how strongly the color shows. Positions are in the unit
/// square, top-left origin. (Flare's own mapping; it is not taken from another browser.)
enum ThemeColorField {
    static let brightness = 0.86

    /// The color at a position. Points outside the inscribed circle take the circle's edge color.
    static func hex(atX x: Double, y: Double) -> String {
        let dx = (x.isFinite ? x : 0.5) - 0.5, dy = (y.isFinite ? y : 0.5) - 0.5
        let saturation = min(1, hypot(dx, dy) / 0.5)
        var hue = atan2(-dy, dx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        return hexFrom(hue: hue, saturation: saturation, brightness: brightness)
    }

    /// Where a color sits on the field: its hue and saturation (brightness is ignored).
    static func position(of hex: String) -> (x: Double, y: Double) {
        guard let rgb = WorkspaceTheme.rgb(hex) else { return (0.5, 0.5) }
        let (hue, saturation) = hueSaturation(rgb)
        let angle = hue * 2 * .pi, radius = saturation * 0.5
        return (0.5 + radius * cos(angle), 0.5 - radius * sin(angle))
    }

    static func hueSaturation(_ rgb: (r: Double, g: Double, b: Double)) -> (hue: Double, saturation: Double) {
        let maxC = max(rgb.r, rgb.g, rgb.b), minC = min(rgb.r, rgb.g, rgb.b), delta = maxC - minC
        guard maxC > 0, delta > 0 else { return (0, 0) }
        var hue: Double
        if maxC == rgb.r { hue = (rgb.g - rgb.b) / delta }
        else if maxC == rgb.g { hue = 2 + (rgb.b - rgb.r) / delta }
        else { hue = 4 + (rgb.r - rgb.g) / delta }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, delta / maxC)
    }

    static func hexFrom(hue: Double, saturation: Double, brightness: Double) -> String {
        let h = (hue - floor(hue)) * 6, s = min(1, max(0, saturation)), v = min(1, max(0, brightness))
        let i = Int(h) % 6, f = h - floor(h)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        let (r, g, b): (Double, Double, Double) = [(v, t, p), (q, v, p), (p, v, t), (p, q, v), (t, p, v), (v, p, q)][i]
        return String(format: "#%02X%02X%02X", Int((r * 255).rounded()), Int((g * 255).rounded()), Int((b * 255).rounded()))
    }

    /// Flare's preset colors for the picker, in pages of nine.
    static let presetPages: [[String]] = [
        ["#F2F2F2", "#E58FB5", "#B07CC6", "#E5534B", "#F0883E", "#E8C547", "#4CC38A", "#4FB3E8", "#7A7FC8"],
        ["#8C6D5A", "#C9A27E", "#5E8C7A", "#3E6E9E", "#5A4E8C", "#9E4E6E", "#2E2E2E", "#6B7A8F", "#B8C4A0"],
    ]

    /// The most colors the picker manages (the designer allows more).
    static let maxPickerColors = 3

    /// Noise dial steps; a click moves to the next one, wrapping to none.
    static let noiseSteps: [Double] = [0, 0.25, 0.5, 0.75, 1]
    static func nextNoise(after value: Double) -> Double {
        noiseSteps.first { $0 > value + 0.01 } ?? 0
    }
}
