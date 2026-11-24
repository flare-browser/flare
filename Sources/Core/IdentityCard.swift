import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Flare's local identity card: a monochrome, procedurally drawn card showing the display name. One renderer produces
/// the pixels for both the on-screen preview and every export. Nothing here is an account, and nothing leaves the Mac.
enum IdentityCard {
    static let pixelWidth = 600
    static let pixelHeight = 760
    static let variantCount = 6

    /// Any stored value maps onto a real design; negatives wrap rather than clamp.
    static func variant(_ design: Int) -> Int {
        let wrapped = design % variantCount
        return wrapped < 0 ? wrapped + variantCount : wrapped
    }

    static func next(_ design: Int) -> Int { variant(variant(design) + 1) }

    static func accessibilityDescription(name: String, design: Int) -> String {
        "Flare local identity card for \(displayName(name)). Design \(variant(design) + 1) of \(variantCount), monochrome geometric artwork."
    }

    static func displayName(_ name: String) -> String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "Flare Explorer" : trimmed
    }

    /// Renders the card at `pixelWidth` × `pixelHeight`. Returns nil only if the bitmap context cannot be created.
    static func render(name: String, design: Int) -> CGImage? {
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        guard let ctx = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.setShouldAntialias(true)
        // Sub-pixel (LCD) smoothing would tint glyph edges; the card is strictly grayscale.
        ctx.setShouldSmoothFonts(false)
        let look = Look.of(variant(design))
        let card = CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight)

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: card, cornerWidth: 44, cornerHeight: 44, transform: nil))
        ctx.clip()
        ctx.setFillColor(gray: look.background, alpha: 1)
        ctx.fill(card)

        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: panel, cornerWidth: 30, cornerHeight: 30, transform: nil))
        ctx.clip()
        ctx.setFillColor(gray: look.panel, alpha: 1)
        ctx.fill(panel)
        ctx.translateBy(x: panel.minX, y: panel.minY)
        for shape in art(design: design) { draw(shape, in: ctx) }
        ctx.restoreGState()

        let ink = look.text
        drawName(displayName(name), color: ink, in: ctx)
        drawText("Local to this Mac", size: 17, weight: .regular, color: ink, alpha: 0.6, kern: 0.2, at: CGPoint(x: 40, y: 112), maxWidth: 520, in: ctx)
        drawWordmark(color: ink, in: ctx)
        ctx.restoreGState()
        return ctx.makeImage()
    }

    static func pngData(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }

    // MARK: Geometry

    static let panel = CGRect(x: 28, y: 232, width: 544, height: 500)

    struct Look: Equatable {
        var background: CGFloat, panel: CGFloat, ink: CGFloat
        var text: CGFloat { background < 0.5 ? 0.97 : 0.06 }

        static func of(_ variant: Int) -> Look {
            switch variant {
            case 0: return Look(background: 0.06, panel: 0.13, ink: 0.96)
            case 1: return Look(background: 0.96, panel: 0.87, ink: 0.07)
            case 2: return Look(background: 0.10, panel: 0.95, ink: 0.08)
            case 3: return Look(background: 0.91, panel: 0.12, ink: 0.94)
            case 4: return Look(background: 0.17, panel: 0.30, ink: 0.93)
            default: return Look(background: 0.80, panel: 0.62, ink: 0.05)
            }
        }
        /// Gray between the panel and the ink; 0 is the panel, 1 the ink.
        func tone(_ amount: CGFloat) -> CGFloat { panel + (ink - panel) * amount }
    }

    /// Shapes in panel coordinates (origin bottom-left). Gray level only: there is no hue to preserve or lose.
    enum Shape: Equatable {
        case disc(x: CGFloat, y: CGFloat, r: CGFloat, tone: CGFloat)
        case ring(x: CGFloat, y: CGFloat, r: CGFloat, width: CGFloat, tone: CGFloat)
        case pie(x: CGFloat, y: CGFloat, r: CGFloat, from: CGFloat, to: CGFloat, tone: CGFloat)
        case rect(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, angle: CGFloat, tone: CGFloat)
        case line(x1: CGFloat, y1: CGFloat, x2: CGFloat, y2: CGFloat, width: CGFloat, tone: CGFloat)
    }

    /// Deterministic: the same design always yields the same shapes, on every launch and machine.
    static func art(design: Int) -> [Shape] {
        let v = variant(design)
        let look = Look.of(v)
        var rng = SplitMix(seed: 0x5241_5900 &+ UInt64(v) &* 0x9E37_79B9)
        let w = panel.width, h = panel.height
        var out: [Shape] = []
        switch v {
        case 0: // concentric rings with satellites
            let cx = w * 0.5, cy = h * 0.52
            for i in 0..<7 {
                let r = 44 + CGFloat(i) * 34
                out.append(.ring(x: cx, y: cy, r: r, width: 2 + rng.unit() * 9, tone: look.tone(i % 2 == 0 ? 1 : 0.55)))
                let a = rng.unit() * 2 * .pi
                out.append(.disc(x: cx + cos(a) * r, y: cy + sin(a) * r, r: 7 + rng.unit() * 17, tone: look.tone(1)))
            }
            out.append(.disc(x: cx - 36, y: cy + 20, r: 74, tone: look.tone(1)))
            out.append(.disc(x: cx - 8, y: cy + 38, r: 36, tone: look.tone(0)))
        case 1: // quarter-circle tiles
            let cell: CGFloat = 68
            for row in 0..<8 {
                for col in 0..<8 {
                    let x = CGFloat(col) * cell, y = CGFloat(row) * cell
                    let corner = Int(rng.next() % 4)
                    let kind = Int(rng.next() % 5)
                    let tone = look.tone(kind % 2 == 0 ? 1 : 0.5)
                    let cx = x + (corner == 1 || corner == 2 ? cell : 0), cy = y + (corner >= 2 ? cell : 0)
                    switch kind {
                    case 0, 1, 2: out.append(.pie(x: cx, y: cy, r: cell, from: CGFloat(corner) * 90, to: CGFloat(corner + 1) * 90, tone: tone))
                    case 3: out.append(.rect(x: x + cell / 2, y: y + cell / 2, w: cell * 0.46, h: cell * 0.46, angle: 45, tone: look.tone(0.8)))
                    default: break
                    }
                }
            }
        case 2: // sunrise: half disc and fanned rays
            let cx = w * 0.5, base: CGFloat = 36
            for i in 0..<25 {
                let a = (8 + CGFloat(i) * 7.0) * .pi / 180
                let length = 210 + rng.unit() * 230
                out.append(.line(x1: cx + cos(a) * 140, y1: base + sin(a) * 140, x2: cx + cos(a) * length, y2: base + sin(a) * length,
                                 width: 3 + rng.unit() * 9, tone: look.tone(i % 2 == 0 ? 1 : 0.5)))
            }
            out.append(.disc(x: cx, y: base, r: 124, tone: look.tone(1)))
            out.append(.disc(x: cx, y: base, r: 74, tone: look.tone(0)))
            out.append(.disc(x: cx, y: base, r: 34, tone: look.tone(1)))
        case 3: // horizontal bands with beads
            var y: CGFloat = 0
            var index = 0
            while y < h {
                let band = min(h - y, 38 + rng.unit() * 46)
                out.append(.rect(x: w / 2, y: y + band / 2, w: w, h: band, angle: 0, tone: look.tone([0, 0.25, 0.55, 0.12][index % 4])))
                let r = band * (0.34 + rng.unit() * 0.12)
                out.append(.disc(x: 40 + rng.unit() * (w - 80), y: y + band / 2, r: r, tone: look.tone(1)))
                if rng.next() % 2 == 0 { out.append(.disc(x: 40 + rng.unit() * (w - 80), y: y + band / 2, r: r * 0.6, tone: look.tone(0.7))) }
                y += band
                index += 1
            }
        case 4: // nested turning squares
            let cx = w * 0.5, cy = h * 0.5
            let turn = 7 + rng.unit() * 4
            for i in 0..<14 {
                let size = 700 - CGFloat(i) * 48
                out.append(.rect(x: cx, y: cy, w: size, h: size, angle: CGFloat(i) * turn, tone: look.tone(i % 2 == 0 ? 0.15 : 0.9)))
            }
            out.append(.disc(x: cx, y: cy, r: 22, tone: look.tone(0)))
        default: // fish-scale rows of rings
            let r: CGFloat = 34
            for row in 0..<16 {
                for col in -1..<9 {
                    let x = CGFloat(col) * 68 + (row % 2 == 0 ? 0 : 34), y = CGFloat(row) * 31
                    let filled = rng.next() % 7 == 0
                    out.append(filled ? .disc(x: x, y: y, r: r, tone: look.tone(0.8))
                                      : .ring(x: x, y: y, r: r - 2, width: 4, tone: look.tone(1)))
                }
            }
        }
        return out
    }

    // MARK: Drawing

    private static func draw(_ shape: Shape, in ctx: CGContext) {
        switch shape {
        case let .disc(x, y, r, tone):
            ctx.setFillColor(gray: tone, alpha: 1)
            ctx.fillEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        case let .ring(x, y, r, width, tone):
            ctx.setStrokeColor(gray: tone, alpha: 1)
            ctx.setLineWidth(width)
            ctx.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2))
        case let .pie(x, y, r, from, to, tone):
            ctx.setFillColor(gray: tone, alpha: 1)
            ctx.move(to: CGPoint(x: x, y: y))
            ctx.addArc(center: CGPoint(x: x, y: y), radius: r, startAngle: from * .pi / 180, endAngle: to * .pi / 180, clockwise: false)
            ctx.closePath()
            ctx.fillPath()
        case let .rect(x, y, w, h, angle, tone):
            ctx.saveGState()
            ctx.translateBy(x: x, y: y)
            ctx.rotate(by: angle * .pi / 180)
            ctx.setFillColor(gray: tone, alpha: 1)
            ctx.fill(CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
            ctx.restoreGState()
        case let .line(x1, y1, x2, y2, width, tone):
            ctx.setStrokeColor(gray: tone, alpha: 1)
            ctx.setLineWidth(width)
            ctx.setLineCap(.round)
            ctx.move(to: CGPoint(x: x1, y: y1))
            ctx.addLine(to: CGPoint(x: x2, y: y2))
            ctx.strokePath()
        }
    }

    private enum Weight { case regular, bold }

    private static func font(size: CGFloat, weight: Weight) -> CTFont {
        CTFontCreateUIFontForLanguage(weight == .bold ? .emphasizedSystem : .system, size, nil)
            ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    }

    private static func line(_ text: String, size: CGFloat, weight: Weight, color: CGFloat, alpha: CGFloat, kern: CGFloat) -> CTLine {
        let attributes: [CFString: Any] = [
            kCTFontAttributeName: font(size: size, weight: weight),
            kCTForegroundColorAttributeName: CGColor(gray: color, alpha: alpha),
            kCTKernAttributeName: kern,
        ]
        return CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, text as CFString, attributes as CFDictionary))
    }

    private static func drawText(_ text: String, size: CGFloat, weight: Weight, color: CGFloat, alpha: CGFloat, kern: CGFloat,
                                 at point: CGPoint, maxWidth: CGFloat, in ctx: CGContext) {
        var typeset = line(text, size: size, weight: weight, color: color, alpha: alpha, kern: kern)
        if CTLineGetTypographicBounds(typeset, nil, nil, nil) > Double(maxWidth) {
            let token = line("…", size: size, weight: weight, color: color, alpha: alpha, kern: kern)
            typeset = CTLineCreateTruncatedLine(typeset, Double(maxWidth), .end, token) ?? typeset
        }
        ctx.textPosition = point
        CTLineDraw(typeset, ctx)
    }

    /// The name shrinks to fit one line and is truncated only below the smallest size.
    private static func drawName(_ name: String, color: CGFloat, in ctx: CGContext) {
        let maxWidth: CGFloat = 520
        var size: CGFloat = 52
        while size > 30,
              CTLineGetTypographicBounds(line(name, size: size, weight: .bold, color: color, alpha: 1, kern: -0.5), nil, nil, nil) > Double(maxWidth) {
            size -= 2
        }
        drawText(name, size: size, weight: .bold, color: color, alpha: 1, kern: -0.5, at: CGPoint(x: 40, y: 148), maxWidth: maxWidth, in: ctx)
    }

    /// Small mark (a disc with a short flare fan above it) and the wordmark.
    private static func drawWordmark(color: CGFloat, in ctx: CGContext) {
        let cx: CGFloat = 52, cy: CGFloat = 54
        ctx.setFillColor(gray: color, alpha: 1)
        ctx.setStrokeColor(gray: color, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: cx - 6, y: cy - 6, width: 12, height: 12))
        ctx.setLineWidth(2.5)
        ctx.setLineCap(.round)
        for degrees in stride(from: 40.0, through: 140.0, by: 50.0) {
            let a = CGFloat(degrees) * .pi / 180
            ctx.move(to: CGPoint(x: cx + cos(a) * 11, y: cy + sin(a) * 11))
            ctx.addLine(to: CGPoint(x: cx + cos(a) * 17, y: cy + sin(a) * 17))
            ctx.strokePath()
        }
        drawText("Flare", size: 22, weight: .bold, color: color, alpha: 1, kern: 1.2, at: CGPoint(x: 76, y: 46), maxWidth: 200, in: ctx)
    }
}

/// Small deterministic generator so artwork never depends on the system's random source.
private struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
    /// 0..<1
    mutating func unit() -> CGFloat { CGFloat(next() >> 11) / CGFloat(1 << 53) }
}
