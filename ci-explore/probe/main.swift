import AppKit
import PDFKit
let app = NSApplication.shared; app.setActivationPolicy(.regular)
let src = URL(fileURLWithPath: CommandLine.arguments[1])
let doc = PDFDocument(url: src)!
let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 500), styleMask: [.titled], backing: .buffered, defer: false)
let v = PDFView(frame: win.contentView!.bounds); v.document = doc; win.contentView!.addSubview(v); win.makeKeyAndOrderFront(nil)
RunLoop.current.run(until: Date(timeIntervalSinceNow: 1.5))
func dump(_ x: NSView, _ d: Int) {
    print("PROBE", String(repeating: " ", count: d), type(of: x), x.registeredDraggedTypes.map(\.rawValue).prefix(4)); x.subviews.prefix(6).forEach { dump($0, d + 1) }
}
print("PROBE accepts", v.acceptsDraggedFiles); dump(v, 0)
func render(_ d: PDFDocument, _ n: String) {
    let p = d.page(at: 0)!, rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 800, pixelsHigh: 120, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    let c = NSGraphicsContext(bitmapImageRep: rep)!.cgContext; c.setFillColor(.white); c.fill(CGRect(x: 0, y: 0, width: 800, height: 120))
    c.scaleBy(x: 2, y: 2); c.translateBy(x: -40, y: -185); p.draw(with: .mediaBox, to: c)
    print("FILE radio-\(n).png \(rep.representation(using: .png, properties: [:])!.base64EncodedString())")
    for a in p.annotations where a.type == "Widget" { print("PROBE \(n) type=\(a.widgetFieldType.rawValue) control=\(a.widgetControlType.rawValue) state=\(a.buttonWidgetState.rawValue) value=\(a.widgetStringValue ?? "-") name=\(a.fieldName ?? "-")") }
}
render(doc, "0-original")
render(PDFDocument(data: doc.dataRepresentation()!)!, "1-rewritten")
let moved = PDFDocument(url: src)!, old = moved.page(at: 0)!, new = old.copy() as! PDFPage
moved.removePage(at: 0); moved.insert(new, at: 0)
for a in new.annotations { new.removeAnnotation(a) }
for a in old.annotations { old.removeAnnotation(a); new.addAnnotation(a) }
render(moved, "2-moved"); render(PDFDocument(data: moved.dataRepresentation()!)!, "3-moved-rewritten")
