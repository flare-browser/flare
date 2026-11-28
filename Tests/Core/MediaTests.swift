import AppKit

@MainActor
func runMediaTests(root: URL) {
    let dir = root.appendingPathComponent("media-tests")
    let model = MediaModel(store: DocumentStore(directory: dir))
    let image = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { rect in NSColor.red.setFill(); rect.fill(); return true }
    let bitmap = NSBitmapImageRep(data: image.tiffRepresentation!)!
    let png = bitmap.representation(using: .png, properties: [:])!
    check(model.add(png, title: "Fixture", sourceURL: "https://example.org/source") != nil, "media stores a validated original image")
    let item = model.document.items[0]
    check(model.fileURL(item).flatMap { try? Data(contentsOf: $0) } == png, "media keeps exact imported image bytes")
    check(model.thumbnail(item) != nil, "media produces bounded image thumbnail")
    check(MediaModel(store: DocumentStore(directory: dir)).document == model.document, "media persists metadata across new owner")
    check(model.add(Data("not an image".utf8), title: "Bad", sourceURL: nil) == nil, "media refuses non-image input")
    check(model.document.items.count == 1, "failed import leaves media metadata unchanged")
    model.rename(item.id, to: "Renamed")
    check(model.document.items[0].title == "Renamed", "media rename persists")
    var malicious = item; malicious.fileName = "../../private.pdf"
    check(MediaDocument(items: [malicious]).sanitized().items.isEmpty && model.fileURL(malicious) == nil, "media metadata cannot escape managed directory")
    model.remove(item.id)
    check(model.document.items.isEmpty && model.fileURL(item).map { FileManager.default.fileExists(atPath: $0.path) } == true, "removing media entry keeps original managed file")
}
