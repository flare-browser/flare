import CoreGraphics
import Foundation

/// Facts about a page that a DevTools screenshot needs, read from `Page.getLayoutMetrics` (CSS pixels) plus the
/// browser's own zoom and the display scale. `pointsPerCSSPixel` is the browser zoom: a region the user drags is in
/// the page view's points, the protocol takes CSS pixels of the document.
struct CapturePageMetrics: Equatable {
    /// The visible part of the page in CSS pixels, and where it sits in the document (the scroll offset).
    var cssWidth: Double
    var cssHeight: Double
    var pageX: Double
    var pageY: Double
    /// The whole scrollable document in CSS pixels.
    var contentWidth: Double
    var contentHeight: Double
    var pointsPerCSSPixel: Double
    var deviceScale: Double

    /// The page view in points.
    var viewBounds: CGRect { CGRect(x: 0, y: 0, width: cssWidth * pointsPerCSSPixel, height: cssHeight * pointsPerCSSPixel) }

    /// Reads a `Page.getLayoutMetrics` result. Nil when any value the capture depends on is missing or not finite.
    init?(layout: Data, pointsPerCSSPixel: Double, deviceScale: Double) {
        guard let root = try? JSONSerialization.jsonObject(with: layout) as? [String: Any],
              let visual = root["cssVisualViewport"] as? [String: Any], let content = root["cssContentSize"] as? [String: Any] else { return nil }
        func number(_ source: [String: Any], _ key: String) -> Double? {
            guard let value = (source[key] as? NSNumber)?.doubleValue, value.isFinite else { return nil }
            return value
        }
        guard let width = number(visual, "clientWidth"), let height = number(visual, "clientHeight"),
              let x = number(visual, "pageX"), let y = number(visual, "pageY"),
              let contentWidth = number(content, "width"), let contentHeight = number(content, "height"),
              width > 0, height > 0, contentWidth > 0, contentHeight > 0, x >= 0, y >= 0,
              pointsPerCSSPixel.isFinite, pointsPerCSSPixel > 0, deviceScale.isFinite, deviceScale > 0 else { return nil }
        self.init(cssWidth: width, cssHeight: height, pageX: x, pageY: y, contentWidth: contentWidth, contentHeight: contentHeight,
                  pointsPerCSSPixel: pointsPerCSSPixel, deviceScale: deviceScale)
    }

    init(cssWidth: Double, cssHeight: Double, pageX: Double, pageY: Double, contentWidth: Double, contentHeight: Double,
         pointsPerCSSPixel: Double, deviceScale: Double) {
        self.cssWidth = cssWidth; self.cssHeight = cssHeight; self.pageX = pageX; self.pageY = pageY
        self.contentWidth = contentWidth; self.contentHeight = contentHeight
        self.pointsPerCSSPixel = pointsPerCSSPixel; self.deviceScale = deviceScale
    }
}

enum CaptureFailure: Error, Equatable, LocalizedError {
    case noPage, badMetrics, emptyRegion, noImage
    var errorDescription: String? {
        switch self {
        case .noPage: return "Load a page before capturing."
        case .badMetrics: return "The page did not report its size."
        case .emptyRegion: return "That area is too small to capture."
        case .noImage: return "The browser returned no picture."
        }
    }
}

/// One `Page.captureScreenshot` call. `clip` is in CSS pixels of the document (scroll offset included); nil captures the
/// visible viewport as it is. `expectedPixels` is the picture size the call should produce.
struct DevToolsScreenshotPlan: Equatable {
    var clip: CGRect?
    var scale: Double
    var beyondViewport: Bool
    var expectedPixels: CGSize

    var params: [String: Any] {
        var result: [String: Any] = ["format": "png", "fromSurface": true, "captureBeyondViewport": beyondViewport]
        if let clip { result["clip"] = ["x": clip.minX, "y": clip.minY, "width": clip.width, "height": clip.height, "scale": scale] }
        return result
    }
}

enum DevToolsCapture {
    /// Plans a capture of `kind`. Regions are in the page view's points (top-left origin, as `CaptureKind` says).
    static func plan(_ kind: CaptureKind, metrics: CapturePageMetrics) -> Result<DevToolsScreenshotPlan, CaptureFailure> {
        let dsf = metrics.deviceScale
        switch kind {
        case .visible:
            return .success(DevToolsScreenshotPlan(clip: nil, scale: 1, beyondViewport: false,
                                                   expectedPixels: pixels(metrics.cssWidth, metrics.cssHeight, factor: dsf)))
        case .region(let rect):
            guard let clipped = CaptureGeometry.clip(rect, to: metrics.viewBounds) else { return .failure(.emptyRegion) }
            let zoom = metrics.pointsPerCSSPixel
            let clip = CGRect(x: metrics.pageX + clipped.minX / zoom, y: metrics.pageY + clipped.minY / zoom,
                              width: clipped.width / zoom, height: clipped.height / zoom)
            return .success(DevToolsScreenshotPlan(clip: clip, scale: 1, beyondViewport: false,
                                                   expectedPixels: pixels(clip.width, clip.height, factor: dsf)))
        case .fullPage:
            let size = CGSize(width: metrics.contentWidth, height: metrics.contentHeight)
            // Pixels per CSS pixel: the display scale, reduced the same way as every other capture.
            let factor = CaptureGeometry.renderScale(for: size, preferred: dsf)
            let scale = min(1, factor / dsf)
            return .success(DevToolsScreenshotPlan(clip: CGRect(origin: .zero, size: size), scale: scale, beyondViewport: true,
                                                   expectedPixels: pixels(size.width, size.height, factor: dsf * scale)))
        }
    }

    /// The portrait capture: the visible page drawn `width` pixels wide, whatever the display scale.
    static func portraitPlan(metrics: CapturePageMetrics, width: Double) -> Result<DevToolsScreenshotPlan, CaptureFailure> {
        guard width.isFinite, width >= 1 else { return .failure(.badMetrics) }
        let factor = width / metrics.cssWidth
        let clip = CGRect(x: metrics.pageX, y: metrics.pageY, width: metrics.cssWidth, height: metrics.cssHeight)
        let scale = factor / metrics.deviceScale
        return .success(DevToolsScreenshotPlan(clip: clip, scale: scale, beyondViewport: false,
                                               expectedPixels: pixels(clip.width, clip.height, factor: factor)))
    }

    private static func pixels(_ width: Double, _ height: Double, factor: Double) -> CGSize {
        CGSize(width: (width * factor).rounded(), height: (height * factor).rounded())
    }

    /// The PNG inside a `Page.captureScreenshot` result (`data` is base64). Nil unless it really is a PNG.
    static func png(fromResult result: Data) -> Data? {
        guard let root = try? JSONSerialization.jsonObject(with: result) as? [String: Any], let text = root["data"] as? String,
              let data = Data(base64Encoded: text), pixelSize(ofPNG: data) != nil else { return nil }
        return data
    }

    /// Width and height from a PNG's IHDR chunk; nil for anything that is not a PNG.
    static func pixelSize(ofPNG data: Data) -> CGSize? {
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard data.count >= 24, Array(data.prefix(8)) == signature, Array(data[12..<16]) == Array("IHDR".utf8) else { return nil }
        func word(_ at: Int) -> Double { data[at..<at + 4].reduce(0) { $0 * 256 + Double($1) } }
        let width = word(16), height = word(20)
        return width > 0 && height > 0 ? CGSize(width: width, height: height) : nil
    }
}
