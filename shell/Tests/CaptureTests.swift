import AppKit

private func testPNG(_ width: Int, _ height: Int) -> Data {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                               isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    return rep.representation(using: .png, properties: [:])!
}
private func screenshotResult(_ png: Data) -> Data { try! JSONSerialization.data(withJSONObject: ["data": png.base64EncodedString()]) }
private func layoutJSON(css: (Double, Double), page: (Double, Double), content: (Double, Double)) -> [String: Any] {
    ["cssVisualViewport": ["pageX": page.0, "pageY": page.1, "clientWidth": css.0, "clientHeight": css.1, "scale": 1, "zoom": 1],
     "cssContentSize": ["x": 0, "y": 0, "width": content.0, "height": content.1]]
}
private func plan(_ request: [String: Any]) -> [String: Any] {
    let text = String(data: try! JSONSerialization.data(withJSONObject: request), encoding: .utf8)!
    guard let reply = flareLayoutCapturePlan(text) else { fatalError("no plan") }
    defer { flareLayoutFreeString(reply) }
    return try! JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8)) as! [String: Any]
}
private func clip(_ reply: [String: Any]) -> [String: Double]? {
    guard let params = reply["params"] as? String, let object = try? JSONSerialization.jsonObject(with: Data(params.utf8)) as? [String: Any] else { return nil }
    return object["clip"] as? [String: Double]
}

@MainActor
func runCaptureTests(root: URL) {
    let layout = layoutJSON(css: (800, 600), page: (0, 250), content: (800, 3000))
    // The visible page has no clip: the browser captures what it shows.
    let visible = plan(["kind": "visible", "zoom": 1, "deviceScale": 2, "layout": layout])
    check(ok(visible) && clip(visible) == nil && visible["width"] as? Double == 1600 && visible["height"] as? Double == 1200, "a visible capture has no clip and the viewport's pixel size at the display scale")
    // A dragged region is in view points; the document position adds the scroll offset.
    let region = plan(["kind": "region", "region": [100, 50, 200, 100], "zoom": 1, "deviceScale": 2, "layout": layout])
    check(clip(region) == ["x": 100, "y": 300, "width": 200, "height": 100, "scale": 1] && region["width"] as? Double == 400 && region["height"] as? Double == 200, "a region adds the scroll offset and keeps CSS pixels at the display scale")
    // Browser zoom: 1.2 points per CSS pixel, so the same drag covers fewer CSS pixels.
    let zoomed = plan(["kind": "region", "region": [120, 60, 240, 120], "zoom": 1.2, "deviceScale": 1, "layout": layout])
    check(clip(zoomed) == ["x": 100, "y": 300, "width": 200, "height": 100, "scale": 1], "a region is divided by the browser zoom before it is sent as CSS pixels")
    // Out-of-view or tiny drags are clipped or refused exactly like the WebKit capture.
    let edge = plan(["kind": "region", "region": [700, 500, 400, 400], "zoom": 1, "deviceScale": 1, "layout": layout])
    check(clip(edge) == ["x": 700, "y": 750, "width": 100, "height": 100, "scale": 1], "a region is clipped to the page view")
    check(!ok(plan(["kind": "region", "region": [10, 10, 4, 4], "zoom": 1, "deviceScale": 1, "layout": layout])) && !ok(plan(["kind": "region", "region": [900, 700, 50, 50], "zoom": 1, "deviceScale": 1, "layout": layout])), "a click-sized or fully outside region is refused")
    // Full page: the whole document from its origin, beyond the viewport, regardless of the scroll position.
    let full = plan(["kind": "fullPage", "zoom": 1, "deviceScale": 2, "layout": layout])
    check(clip(full) == ["x": 0, "y": 0, "width": 800, "height": 3000, "scale": 1] && full["width"] as? Double == 1600 && full["height"] as? Double == 6000, "a full-page capture covers the document from its top")
    check(((try? JSONSerialization.jsonObject(with: Data((full["params"] as! String).utf8))) as? [String: Any])?["captureBeyondViewport"] as? Bool == true, "a full-page capture asks for content beyond the viewport")
    // Very tall pages are scaled down by the shared limits instead of being cut off.
    let tall = plan(["kind": "fullPage", "zoom": 1, "deviceScale": 2, "layout": layoutJSON(css: (800, 600), page: (0, 0), content: (800, 20_000))])
    let tallScale = clip(tall)?["scale"] ?? 0
    check(tallScale > 0 && tallScale < 1 && (tall["height"] as? Double ?? 0) <= CaptureGeometry.maxPixelSide, "a very tall page is scaled to the shared pixel limit")
    // Portrait: the visible page drawn 1200 pixels wide whatever the display scale.
    let portrait = plan(["kind": "portrait", "width": 1200, "zoom": 1, "deviceScale": 2, "layout": layout])
    check(clip(portrait) == ["x": 0, "y": 250, "width": 800, "height": 600, "scale": 0.75] && portrait["width"] as? Double == 1200 && portrait["height"] as? Double == 900, "a portrait capture is requested at the snapshot width")
    for bad in [["kind": "visible", "zoom": 1, "deviceScale": 2], ["kind": "visible", "zoom": 0, "deviceScale": 2, "layout": layout], ["kind": "visible", "zoom": 1, "deviceScale": -1, "layout": layout],
                ["kind": "bogus", "zoom": 1, "deviceScale": 1, "layout": layout],
                ["kind": "visible", "zoom": 1, "deviceScale": 1, "layout": ["cssVisualViewport": ["clientWidth": 0, "clientHeight": 5, "pageX": 0, "pageY": 0], "cssContentSize": ["width": 5, "height": 5]]]] as [[String: Any]] {
        check(!ok(plan(bad)), "a missing, empty or non-positive metric is refused: \(bad["kind"] ?? "")")
    }
    check(DevToolsCapture.png(fromResult: Data("{\"data\":\"AAAA\"}".utf8)) == nil && DevToolsCapture.png(fromResult: Data("nope".utf8)) == nil, "a result that holds no PNG yields no picture")
    check(DevToolsCapture.pixelSize(ofPNG: testPNG(30, 20)) == CGSize(width: 30, height: 20), "the PNG header gives the picture size")

    // Device emulation: the shared presets as DevTools parameters; Responsive and Custom Width are not devices.
    func device(_ name: String) -> [String: Any] {
        guard let reply = flareLayoutDevicePlan(name) else { fatalError("no device plan") }
        defer { flareLayoutFreeString(reply) }
        return try! JSONSerialization.jsonObject(with: Data(String(cString: reply).utf8)) as! [String: Any]
    }
    let phone = device("phone")
    check(ok(phone) && phone["width"] as? Int == 390 && phone["height"] as? Int == 844 && phone["deviceScaleFactor"] as? Double == 3 && phone["hasUserAgent"] as? Bool == true, "the phone is 390 by 844 at 3x with an iPhone user agent")
    check(((try? JSONSerialization.jsonObject(with: Data((phone["metrics"] as! String).utf8))) as? [String: Any])?["mobile"] as? Bool == true && (phone["userAgent"] as! String).contains("iPhone"), "the phone's DevTools parameters are mobile and carry its agent")
    check(device("tablet")["userAgent"] as? String != device("phone")["userAgent"] as? String && (device("tablet")["userAgent"] as! String).contains("iPad"), "the tablet presents as an iPad")
    let laptop = device("laptop")
    check(laptop["hasUserAgent"] as? Bool == false && laptop["userAgent"] as? String == "{\"userAgent\":\"\"}", "a laptop keeps the browser's own agent (an empty override)")
    check(!ok(device("responsive")) && !ok(device("custom")) && !ok(device("off")) && !ok(device("")) && !ok(device("<script>")), "only named devices emulate")
    check(DeviceEmulation.profiles.map(\.preset) == [.phone, .largePhone, .tablet, .laptop] && DeviceEmulation.profiles.allSatisfy { $0.width == Int($0.preset.presetWidth ?? -1) }, "every device's width is its viewport preset width")

    // Delivery: file, clipboard and Media Library, each reported on its own. Captures use a private pasteboard.
    let directory = freshDirectory(root, "capture")
    let board = NSPasteboard(name: NSPasteboard.Name("FlareCaptureTests-\(UUID().uuidString)"))
    defer { board.releaseGlobally() }
    let previous = ChromiumCapture.pasteboard
    ChromiumCapture.pasteboard = board
    defer { ChromiumCapture.pasteboard = previous }
    board.setString("sentinel", forType: .string)
    let result = screenshotResult(testPNG(64, 48))
    let rejected = ChromiumCapture.deliver(result: Data("{}".utf8), title: "T", sourceURL: nil, destinations: [.clipboard, .media, .file], path: directory.appendingPathComponent("no.png").path, directory: directory, parent: nil)
    check(!rejected.ok && !rejected.copied && !rejected.media && board.string(forType: .string) == "sentinel" && !exists(directory.appendingPathComponent("no.png")), "a result without a picture changes no destination")
    let file = directory.appendingPathComponent("shot.png")
    let done = ChromiumCapture.deliver(result: result, title: "Page: one/two", sourceURL: "https://example.com/", destinations: [.clipboard, .media, .file], path: file.path, directory: directory, parent: nil)
    check(done.ok && done.copied && done.media && done.file && done.width == 64 && done.height == 48, "a capture reaches the clipboard, the Media Library and a file")
    check(bytes(file).flatMap(DevToolsCapture.pixelSize(ofPNG:)) == CGSize(width: 64, height: 48) && board.data(forType: .png).flatMap(DevToolsCapture.pixelSize(ofPNG:)) == CGSize(width: 64, height: 48), "the file and the clipboard hold the same PNG")
    let media = ChromiumMediaLibrary.model(directory: directory)
    check(media.document.items.count == 1 && media.document.items[0].title == "Capture — Page: one/two" && media.document.items[0].sourceURL == "https://example.com/", "the Media Library item keeps the page title and address")
    let fileOnly = ChromiumCapture.deliver(result: result, title: "T", sourceURL: nil, destinations: [.file], path: "relative.png", directory: directory, parent: nil)
    check(!fileOnly.ok && !fileOnly.file && !exists(URL(fileURLWithPath: "relative.png")), "a relative file path is refused rather than written next to the program")
    check(ChromiumCapture.fileName("a/b:c\\d") == "Capture — a-b-c-d" && ChromiumCapture.fileName("   ") == "Capture — Page", "the suggested file name replaces path separators")
    let parsed = ChromiumCaptureDestinations(names: "clipboard,media,card,file,bogus")
    check(parsed == [.clipboard, .media, .card, .file] && ChromiumCaptureDestinations(names: "").isEmpty, "destination names parse, unknown names are ignored")

    // The portrait composer frames a captured picture exactly as the WebKit app does.
    let framed = PortraitComposer.render(NSImage(data: testPNG(1200, 900))!, style: .white)
    check(framed.flatMap(DevToolsCapture.pixelSize(ofPNG:)) == PortraitComposer.canvas(for: CGSize(width: 1200, height: 900)), "a portrait capture is framed on the shared canvas")
}
