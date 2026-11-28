import CoreGraphics
import Foundation
import ImageIO

private func pixels(_ image: CGImage) -> Data? { image.dataProvider?.data as Data? }

/// True when every pixel has equal red, green and blue (premultiplied, so transparent corners qualify too).
private func isGrayscale(_ image: CGImage) -> Bool {
    guard let data = pixels(image), image.bitsPerPixel == 32 else { return false }
    return data.withUnsafeBytes { raw in
        let p = raw.bindMemory(to: UInt8.self)
        for i in stride(from: 0, to: p.count - 3, by: 4) where p[i] != p[i + 1] || p[i + 1] != p[i + 2] { return false }
        return true
    }
}

func runIdentityCardTests(root: URL) {
    let designs = Array(0..<IdentityCard.variantCount)
    let images = designs.map { IdentityCard.render(name: "Ada Lovelace", design: $0) }
    check(images.allSatisfy { $0 != nil }, "every design renders")
    let rendered = images.compactMap { $0 }
    check(rendered.allSatisfy { $0.width == 600 && $0.height == 760 }, "cards are 600 x 760 pixels")
    check(rendered.allSatisfy(isGrayscale), "no design contains a chromatic pixel, text edges included")

    let byDesign = rendered.compactMap(pixels)
    check(Set(byDesign).count == IdentityCard.variantCount, "the six designs are visually distinct")
    check(IdentityCard.render(name: "Ada Lovelace", design: 2).flatMap(pixels) == byDesign[2], "rendering is deterministic")
    check(IdentityCard.art(design: 3) == IdentityCard.art(design: 3) && IdentityCard.art(design: 1) != IdentityCard.art(design: 4), "geometry is deterministic per design")
    check(IdentityCard.render(name: "Grace", design: 0).flatMap(pixels) != byDesign[0], "the display name is drawn on the card")
    check(IdentityCard.render(name: "Ada Lovelace", design: 8).flatMap(pixels) == byDesign[2]
          && IdentityCard.render(name: "Ada Lovelace", design: -1).flatMap(pixels) == byDesign[5], "out-of-range designs wrap onto the six real ones")
    check(IdentityCard.render(name: "   ", design: 0).flatMap(pixels) == IdentityCard.render(name: "Flare Explorer", design: 0).flatMap(pixels), "a blank name falls back to the default name")

    let long = String(repeating: "Wolfeschlegelsteinhausenbergerdorff ", count: 6)
    let wide = IdentityCard.render(name: long, design: 1)
    check(wide?.width == 600 && wide?.height == 760, "an overlong name still renders at card size")

    var design = 4
    var seen: [Int] = []
    for _ in 0..<IdentityCard.variantCount + 1 { seen.append(design); design = IdentityCard.next(design) }
    check(seen == [4, 5, 0, 1, 2, 3, 4], "regenerate steps through all six designs and wraps")
    check(IdentityCard.next(-2) == 5 && IdentityCard.next(99) == 4, "regenerate repairs out-of-range stored values")

    guard let image = rendered.first, let png = IdentityCard.pngData(image) else { check(false, "PNG encodes"); return }
    check(png.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), "export starts with the PNG signature")
    if let source = CGImageSourceCreateWithData(png as CFData, nil), let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil) {
        check(decoded.width == 600 && decoded.height == 760, "exported PNG decodes at 600 x 760")
        check(pixels(decoded).map { $0.count > 0 } == true && isGrayscale(decoded), "exported PNG stays grayscale")
    } else { check(false, "exported PNG decodes") }
    check(IdentityCard.pngData(image) == png, "PNG export is byte-stable")

    let description = IdentityCard.accessibilityDescription(name: "Ada", design: 7)
    check(description.contains("Ada") && description.contains("Design 2 of 6"), "accessibility description names the person and the design")
}
