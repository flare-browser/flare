import AppKit
import Foundation

// Themed panel kit (App/Panels/PanelKit.swift) and its reference panel, Site Settings. Windowless: pure colour and copy rules.

private func theme(_ hexes: [String]) -> WorkspaceTheme {
    WorkspaceTheme(points: hexes.enumerated().map { ThemeColorPoint(id: UUID(), x: Double($0.offset) / 4, y: 0.5, hex: $0.element) })
}

func runPanelKitTests() {
    // Accent: the Space theme's, never red, calm blue without a theme.
    check(PanelPalette.accent(for: nil) == PanelPalette.fallback, "no theme gives the calm blue accent")
    check(!PanelPalette.isRed(PanelPalette.fallback) && !PanelPalette.isRed(PanelPalette.neutral), "the fallback accents are not red")
    for red in ["#E5192F", "#B3261E", "#FF3B30", "#C8102E", "#FF0000"] {
        check(PanelPalette.isRed(PanelRGB(hex: UInt32(red.dropFirst(), radix: 16)!)), "\(red) counts as red")
    }
    for other in ["#FF8A00", "#8F61D9", "#0057FF", "#00E5A0", "#4F9DDE"] {
        check(!PanelPalette.isRed(PanelRGB(hex: UInt32(other.dropFirst(), radix: 16)!)), "\(other) is not red")
    }
    let warm = PanelPalette.accent(for: theme(["#E5192F", "#C8102E"]))
    check(warm != PanelPalette.fallback && !PanelPalette.isRed(warm) && abs(warm.hsb.h - PanelPalette.warmAmberHue) < 0.01 && warm.r > warm.b,
          "a theme of reds only gets a calm amber of its own warm family, not blue and not red")
    check(PanelPalette.fill(warm).contrast(with: .white) >= 4.5, "white text on the amber fill reads at 4.5:1")
    let skipped = PanelPalette.accent(for: theme(["#E5192F", "#0057FF"]))
    check(!PanelPalette.isRed(skipped) && skipped.b > skipped.r, "a red first colour is skipped for the next non-red one")
    check(PanelPalette.accent(for: theme(["#808080", "#2A2A2A"])) == PanelPalette.neutral, "a grey theme gets the neutral slate")
    let purple = PanelPalette.accent(for: theme(["#8F61D9", "#DB7093"]))
    check(abs(purple.hsb.h - PanelRGB(hex: 0x8F61D9).hsb.h) < 0.01, "the accent keeps the theme colour's hue")
    let neon = PanelPalette.accent(for: theme(["#00FF66"]))
    check(neon.hsb.s <= 0.621 && neon.hsb.v <= 0.821 && neon.hsb.v >= 0.499, "a neon theme colour is calmed")
    let dark = PanelPalette.accent(for: theme(["#0F1A40"]))
    check(dark.hsb.v >= 0.499, "a very dark theme colour is lifted so it reads as an accent")

    // Legibility of the derived colours.
    for accent in [PanelPalette.fallback, PanelPalette.neutral, purple, neon, PanelRGB(hex: 0xFFE14D), PanelRGB(hex: 0x7FFFD4)] {
        check(PanelPalette.fill(accent).contrast(with: .white) >= 4.5, "white text on the accent fill reads at 4.5:1")
        check(PanelPalette.text(accent, on: PanelRGB(0.97, 0.97, 0.97)).contrast(with: PanelRGB(0.97, 0.97, 0.97)) >= 4.5, "accent text reads on a light panel")
        check(PanelPalette.text(accent, on: PanelRGB(0.17, 0.17, 0.18)).contrast(with: PanelRGB(0.17, 0.17, 0.18)) >= 4.5, "accent text reads on a dark panel")
    }
    let round = PanelRGB(h: PanelRGB(hex: 0x4F9DDE).hsb.h, s: PanelRGB(hex: 0x4F9DDE).hsb.s, v: PanelRGB(hex: 0x4F9DDE).hsb.v)
    check(abs(round.r - PanelRGB(hex: 0x4F9DDE).r) < 0.001 && abs(round.b - PanelRGB(hex: 0x4F9DDE).b) < 0.001, "HSB round-trips")

    // PanelStyle's tokens draw with the kit accent, not the system accent.
    let saved = PanelPalette.current
    PanelPalette.current = PanelRGB(hex: 0x0057FF)
    let fill = PanelContrast.accentFill().usingColorSpace(.sRGB)!
    check(fill.blueComponent > fill.redComponent && PanelContrast.ratio(fill, .white) >= 4.5, "PanelStyle's accent fill follows the Space accent")
    PanelPalette.current = saved

    // Toasts stay long enough to read and never linger.
    check(PanelToastCenter.duration(for: "Done") == 2.2, "a short toast stays the minimum time")
    check(PanelToastCenter.duration(for: String(repeating: "x", count: 400)) == 6, "a long toast is capped")
    check(PanelToastCenter.duration(for: "Saved choices forgotten") > PanelToastCenter.duration(for: "Done"), "longer text stays longer")

    // Site Settings copy.
    check(ChromiumSiteSettingsCopy.displayHost("https://example.com") == "example.com", "the header shows the host")
    check(ChromiumSiteSettingsCopy.displayHost("http://localhost:8080") == "localhost:8080", "a port is kept")
    check(ChromiumSiteSettingsCopy.displayHost(nil) == nil, "no origin, no host")
    check(ChromiumSiteSettingsCopy.symbol("https://example.com") == "lock.fill" && ChromiumSiteSettingsCopy.symbol("http://example.com") == "globe",
          "https shows a lock, http a globe")
    var blocked = SitePreference(); blocked.camera = .block
    let listed = ChromiumSiteSettingsCopy.remembered(["https://b.example": blocked, "http://a.example": blocked, "https://a.example": blocked,
                                                      "https://empty.example": SitePreference()])
    check(listed.map(\.origin) == ["http://a.example", "https://a.example", "https://b.example"], "saved sites sort by host and skip sites with nothing saved")
}
