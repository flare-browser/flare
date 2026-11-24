import AppKit

/// "Frame with Space background": a capture inside a rounded window frame (slim title bar, soft shadow) over the Space's
/// own gradient, with even padding, for sharing. Pure drawing: the caller supplies the picture and the theme.
enum CaptureFrame {
    static let cornerRadius: CGFloat = 14
    static let titleBarHeight: CGFloat = 28
    /// Padding is a share of the shorter side, kept within a range so small captures still breathe and large ones do not
    /// drown in margin.
    static let paddingRange: ClosedRange<CGFloat> = 32...120
    /// A capture larger than this on a side is not framed (the canvas would be unreasonable to allocate).
    static let maxSide: CGFloat = 8192

    static func padding(for source: CGSize) -> CGFloat {
        min(max(min(source.width, source.height) * 0.08, paddingRange.lowerBound), paddingRange.upperBound)
    }

    /// The framed picture's size in pixels; nil for an empty, non-finite or oversized source.
    static func canvasSize(for source: CGSize) -> CGSize? {
        guard source.width.isFinite, source.height.isFinite, source.width >= 1, source.height >= 1,
              source.width <= maxSide, source.height <= maxSide else { return nil }
        let pad = padding(for: source)
        return CGSize(width: ceil(source.width + pad * 2), height: ceil(source.height + titleBarHeight + pad * 2))
    }

    /// The backdrop colours: the theme's points in order (angle follows the theme), else a quiet neutral pair.
    static func backdrop(for theme: WorkspaceTheme?) -> (colors: [NSColor], angle: CGFloat) {
        let colors = (theme?.points ?? []).compactMap { point in
            WorkspaceTheme.rgb(point.hex).map { NSColor(srgbRed: $0.r, green: $0.g, blue: $0.b, alpha: 1) }
        }
        guard let theme, !colors.isEmpty else {
            return ([NSColor(srgbRed: 0.84, green: 0.85, blue: 0.88, alpha: 1), NSColor(srgbRed: 0.62, green: 0.64, blue: 0.7, alpha: 1)], -45)
        }
        return (colors.count == 1 ? [colors[0], colors[0].blended(withFraction: 0.35, of: .black) ?? colors[0]] : colors, CGFloat(-theme.angle))
    }

    /// PNG bytes of the framed capture, nil when the picture cannot be read or framed.
    static func render(png: Data, theme: WorkspaceTheme?) -> Data? {
        guard let rep = NSBitmapImageRep(data: png), rep.pixelsWide > 0, rep.pixelsHigh > 0 else { return nil }
        let image = NSImage(size: NSSize(width: rep.pixelsWide, height: rep.pixelsHigh))
        image.addRepresentation(rep)
        return bitmap(image, theme: theme)?.representation(using: .png, properties: [:])
    }

    /// Draws `image` (its size taken as pixels) framed, one canvas pixel per point.
    static func bitmap(_ image: NSImage, theme: WorkspaceTheme?) -> NSBitmapImageRep? {
        guard let size = canvasSize(for: image.size),
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = context
        let pad = padding(for: image.size)
        let canvas = NSRect(origin: .zero, size: size)
        let backdrop = backdrop(for: theme)
        NSGradient(colors: backdrop.colors)?.draw(in: canvas, angle: backdrop.angle)

        let window = NSRect(x: pad, y: pad, width: image.size.width, height: image.size.height + titleBarHeight)
        let shape = NSBezierPath(roundedRect: window, xRadius: cornerRadius, yRadius: cornerRadius)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
        shadow.shadowBlurRadius = pad * 0.5
        shadow.shadowOffset = NSSize(width: 0, height: -pad * 0.18)
        shadow.set()
        NSColor.white.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()

        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor(white: 0.93, alpha: 1).setFill()
        NSRect(x: window.minX, y: window.maxY - titleBarHeight, width: window.width, height: titleBarHeight).fill()
        for (index, color) in [NSColor.systemRed, .systemYellow, .systemGreen].enumerated() {
            color.setFill()
            NSBezierPath(ovalIn: NSRect(x: window.minX + 12 + CGFloat(index) * 18, y: window.maxY - titleBarHeight / 2 - 5, width: 10, height: 10)).fill()
        }
        image.draw(in: NSRect(x: window.minX, y: window.minY, width: image.size.width, height: image.size.height),
                   from: .zero, operation: .sourceOver, fraction: 1)
        NSGraphicsContext.restoreGraphicsState()
        NSColor.black.withAlphaComponent(0.14).setStroke()
        shape.lineWidth = 1
        shape.stroke()
        return rep
    }
}
