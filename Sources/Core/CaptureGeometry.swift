import CoreGraphics
import Foundation

/// What a capture covers. Regions are in the web view's own top-left coordinates (points).
enum CaptureKind: Equatable {
    case visible, fullPage, region(CGRect)
}

enum CaptureGeometry {
    /// Smaller drags are treated as a click, not a selection.
    static let minimumSide: CGFloat = 8
    /// Largest output side in pixels; taller pages are scaled down rather than cut off.
    static let maxPixelSide: CGFloat = 16_384
    /// Largest output area, matching what the Media Library accepts.
    static let maxPixelArea: CGFloat = 50_000_000

    /// The rectangle between a drag's start and end, in either direction.
    static func selection(from a: CGPoint, to b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    /// The part of `rect` inside `bounds`, or nil when too little remains to be a deliberate selection.
    static func clip(_ rect: CGRect, to bounds: CGRect) -> CGRect? {
        let clipped = rect.standardized.intersection(bounds)
        guard !clipped.isNull, clipped.width >= minimumSide, clipped.height >= minimumSide else { return nil }
        return clipped.integral
    }

    /// Pixels per point for rendering `size`: the display scale, reduced so neither side exceeds `maxPixelSide` and the
    /// area stays within `maxPixelArea`.
    static func renderScale(for size: CGSize, preferred: CGFloat) -> CGFloat {
        let longest = max(size.width, size.height)
        guard longest > 0, size.width > 0, size.height > 0, preferred > 0 else { return 1 }
        return min(preferred, maxPixelSide / longest, (maxPixelArea / (size.width * size.height)).squareRoot())
    }
}

/// Click-to-capture: the page element under the pointer, as the rectangle a click would capture. The script runs in an
/// isolated world, so the page can neither see nor change it. It skips inline pieces and tiny elements, and climbs to
/// the nearest block that is big enough but smaller than the whole viewport (a click on empty page space captures nothing).
enum CaptureElementPicker {
    static let minimumWidth = 24.0
    static let minimumHeight = 16.0

    /// `x`, `y`: CSS pixels from the viewport's top-left.
    static func source(x: Double, y: Double) -> String {
        """
        (function (x, y) {
          var el = document.elementFromPoint(x, y);
          var vw = window.innerWidth, vh = window.innerHeight;
          while (el && el !== document.documentElement && el !== document.body) {
            var r = el.getBoundingClientRect();
            var display = getComputedStyle(el).display;
            var whole = r.width >= vw * 0.98 && r.height >= vh * 0.95;
            if (!whole && display !== "inline" && display !== "contents" && r.width >= \(minimumWidth) && r.height >= \(minimumHeight)) {
              return [r.left, r.top, r.width, r.height];
            }
            if (whole) return null;
            el = el.parentElement;
          }
          return null;
        })(\(x), \(y));
        """
    }

    /// The element rectangle in web view points, clipped to `bounds`; nil for anything else the page might return.
    static func rect(from value: Any?, zoom: Double, bounds: CGRect) -> CGRect? {
        guard let numbers = value as? [Any], numbers.count == 4 else { return nil }
        let values = numbers.compactMap { ($0 as? NSNumber)?.doubleValue }
        guard values.count == 4, values.allSatisfy(\.isFinite), zoom.isFinite, zoom > 0 else { return nil }
        let rect = CGRect(x: values[0] * zoom, y: values[1] * zoom, width: values[2] * zoom, height: values[3] * zoom)
        return CaptureGeometry.clip(rect, to: bounds)
    }
}
