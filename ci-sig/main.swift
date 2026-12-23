import AppKit
import PDFKit
// signed original, then the same page after PDFKit rewrites it, then the app's saved copy
for (i, path) in CommandLine.arguments.dropFirst().enumerated() {
    let doc = PDFDocument(url: URL(fileURLWithPath: path))!
    for (tag, d) in [("asis", doc), ("rewritten", PDFDocument(data: doc.dataRepresentation()!)!)] {
        let p = d.page(at: 0)!, rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 600, pixelsHigh: 190, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext; c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 600, height: 190))
        c.translateBy(x: 0, y: -190); p.draw(with: .mediaBox, to: c)
        print("FILE sig-\(i)-\(tag).png \(rep.representation(using: .png, properties: [:])!.base64EncodedString())")
    }
}
