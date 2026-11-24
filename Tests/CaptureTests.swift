// Capture: geometry rules, and real WebKit region / full-page PNGs delivered to the clipboard and Media Library.
import AppKit
import Network
import WebKit

private func pixelSize(_ png: Data) -> CGSize? {
    guard let rep = NSBitmapImageRep(data: png) else { return nil }
    return CGSize(width: rep.pixelsWide, height: rep.pixelsHigh)
}

@MainActor
func runCaptureTests(root: URL) {
    let drag = CaptureGeometry.selection(from: CGPoint(x: 300, y: 200), to: CGPoint(x: 100, y: 50))
    check(drag == CGRect(x: 100, y: 50, width: 200, height: 150), "a drag in any direction gives the same rectangle")
    check(CaptureGeometry.clip(CGRect(x: 700, y: 500, width: 300, height: 300), to: CGRect(x: 0, y: 0, width: 800, height: 600)) == CGRect(x: 700, y: 500, width: 100, height: 100), "selections are clipped to the page")
    check(CaptureGeometry.clip(CGRect(x: 10, y: 10, width: 4, height: 40), to: CGRect(x: 0, y: 0, width: 800, height: 600)) == nil, "a tiny drag is not a selection")
    check(CaptureGeometry.renderScale(for: CGSize(width: 1000, height: 40_000), preferred: 2) * 40_000 <= CaptureGeometry.maxPixelSide + 0.5, "tall pages are scaled to the pixel limit")
    let wide = CaptureGeometry.renderScale(for: CGSize(width: 9000, height: 9000), preferred: 2)
    check(9000 * wide * 9000 * wide <= CaptureGeometry.maxPixelArea + 1, "large pages stay within the Media pixel area")

    let bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
    check(CaptureElementPicker.rect(from: ["a", 1, 2, 3], zoom: 1, bounds: bounds) == nil
          && CaptureElementPicker.rect(from: [1, 2, 3], zoom: 1, bounds: bounds) == nil
          && CaptureElementPicker.rect(from: [Double.nan, 0, 50, 50], zoom: 1, bounds: bounds) == nil, "only four finite numbers are an element")
}
