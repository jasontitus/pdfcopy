import XCTest
import PDFKit
import CoreText
@testable import PDFCopyCore

final class DocumentComposerTests: XCTestCase {
    private struct Fixed: TextRecognizer {
        let runs: [RecognizedRun]
        func recognize(_ image: CGImage, pageSize: CGSize) throws -> [RecognizedRun] { runs }
    }
    private final class Recorder: TextRecognizer {
        var image: CGImage?
        func recognize(_ image: CGImage, pageSize: CGSize) throws -> [RecognizedRun] { self.image = image; return [] }
    }
    private let word = RecognizedRun(text: "Recognized", bounds: CGRect(x: 60, y: 300, width: 120, height: 20))
    private let crop = CGRect(x: 20, y: 30, width: 360, height: 500)

    /// A PDFPage does not keep its document alive, and PDFKit misreads the page once it is gone.
    private var retained: [PDFDocument] = []
    override func tearDown() { retained = [] }
    private func firstPage(_ data: Data?) throws -> PDFPage {
        let document = try XCTUnwrap(PDFDocument(data: XCTUnwrap(data)))
        retained.append(document)
        return try XCTUnwrap(document.page(at: 0))
    }

    private func draw(_ text: String, at point: CGPoint, in context: CGContext) {
        context.textMatrix = .identity; context.textPosition = point
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
            NSAttributedString.Key(kCTFontAttributeName as String): font])), context)
    }

    /// Three pages with links, a note, a filled form field, and a bookmark.
    private func fixture(rotation: Int = 0) throws -> Data {
        let data = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 400, height: 600)
        let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        for number in 1...3 {
            pdf.beginPDFPage(nil)
            pdf.setFillColor(CGColor(gray: 0.8, alpha: 1)); pdf.fill(CGRect(x: 40, y: 480, width: 200, height: 30))
            pdf.setFillColor(CGColor(gray: 0, alpha: 1)); draw("Page \(number) body", at: CGPoint(x: 60, y: 440), in: pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data))
        for index in 0..<3 {
            let page = try XCTUnwrap(document.page(at: index))
            page.rotation = rotation
            if rotation != 0 { page.setBounds(crop, for: .cropBox) }
        }
        let first = try XCTUnwrap(document.page(at: 0)), last = try XCTUnwrap(document.page(at: 2))
        let target = PDFDestination(page: last, at: CGPoint(x: 60, y: 455))
        let inner = PDFAnnotation(bounds: CGRect(x: 60, y: 400, width: 100, height: 20), forType: .link, withProperties: nil)
        inner.action = PDFActionGoTo(destination: target); first.addAnnotation(inner)
        let outer = PDFAnnotation(bounds: CGRect(x: 60, y: 370, width: 100, height: 20), forType: .link, withProperties: nil)
        outer.action = PDFActionURL(url: try XCTUnwrap(URL(string: "https://example.com/"))); first.addAnnotation(outer)
        let note = PDFAnnotation(bounds: CGRect(x: 60, y: 200, width: 200, height: 40), forType: .freeText, withProperties: nil)
        note.contents = "Typed note"; note.color = .clear; first.addAnnotation(note)
        let field = PDFAnnotation(bounds: CGRect(x: 60, y: 140, width: 200, height: 30), forType: .widget, withProperties: nil)
        field.widgetFieldType = .text; field.fieldName = "name"; field.widgetStringValue = "Filled value"
        first.addAnnotation(field)
        let root = PDFOutline(), chapter = PDFOutline()
        chapter.label = "Last page"; chapter.destination = target
        root.insertChild(chapter, at: 0); document.outlineRoot = root
        return try XCTUnwrap(document.dataRepresentation())
    }

    private func pixels(_ page: PDFPage) throws -> [UInt8] {
        let (bounds, transform) = try PageRecognizer.geometry(for: page)
        let image = try PageRenderer.render(page, region: bounds, transform: transform, minimumScale: 1,
                                            pixelBudget: 300_000, includesAnnotations: true)
        return [UInt8](try XCTUnwrap(image.dataProvider?.data) as Data)
    }
    private func difference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return 1 }
        return Double(zip(a, b).filter { abs(Int($0) - Int($1)) > 40 }.count) / Double(a.count)
    }
    private func recognize(_ data: Data, pages: [Int], replace: Bool = false) throws -> [Int: Data] {
        let source = try XCTUnwrap(PDFDocument(data: data))
        return try Dictionary(uniqueKeysWithValues: pages.map { index in
            let result = try PageRecognizer.process(XCTUnwrap(source.page(at: index)), replaceExistingText: replace,
                                                    engine: Fixed(runs: [word]))
            return (index, try XCTUnwrap(result.pdfData))
        })
    }
    private func check(_ document: PDFDocument, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(document.pageCount, 3, file: file, line: line)
        let annotations = try XCTUnwrap(document.page(at: 0)).annotations
        XCTAssertEqual(annotations.map { $0.type ?? "" }.sorted(), ["FreeText", "Link", "Link", "Widget"], file: file, line: line)
        XCTAssertEqual(annotations.first { $0.type == "Widget" }?.widgetStringValue, "Filled value", file: file, line: line)
        XCTAssertEqual(annotations.first { $0.type == "FreeText" }?.contents, "Typed note", file: file, line: line)
        XCTAssertTrue(annotations.contains { ($0.action as? PDFActionURL)?.url?.host == "example.com" }, file: file, line: line)
        let link = annotations.compactMap { ($0.action as? PDFActionGoTo)?.destination ?? ($0.type == "Link" ? $0.destination : nil) }.first
        let chapter = document.outlineRoot?.child(at: 0)
        XCTAssertEqual(chapter?.label, "Last page", file: file, line: line)
        for destination in [link, chapter?.destination] {
            let destination = try XCTUnwrap(destination, file: file, line: line)
            XCTAssertEqual(document.index(for: try XCTUnwrap(destination.page, file: file, line: line)), 2, file: file, line: line)
            XCTAssertEqual(destination.point.y, 455, accuracy: 1, file: file, line: line)
        }
    }

    func testRecognizedPagesKeepAnnotationsLinksAndBookmarks() async throws {
        for rotation in [0, 90, 180, 270] {
            let data = try fixture(rotation: rotation)
            let source = try XCTUnwrap(PDFDocument(data: data))
            try check(source)
            let pages = try recognize(data, pages: [0, 2])
            XCTAssertEqual(PDFDocument(data: try XCTUnwrap(pages[0]))?.page(at: 0)?.annotations.count, 0,
                           "Drawing a page does not carry its annotations; the composer has to")
            let output = try await DocumentComposer(base: data).apply(pages).document
            try check(output)
            for index in 0..<3 {
                let before = try XCTUnwrap(source.page(at: index)), after = try XCTUnwrap(output.page(at: index))
                XCTAssertEqual(after.rotation, rotation)
                XCTAssertEqual(after.bounds(for: .cropBox), before.bounds(for: .cropBox))
                XCTAssertEqual(after.string?.contains("Recognized"), index != 1)
                XCTAssertTrue(after.string?.contains("Page \(index + 1) body") == true, after.string ?? "")
                XCTAssertLessThan(difference(try pixels(before), try pixels(after)), 0.002, "page \(index), rotation \(rotation)")
            }
        }
    }

    func testLaterUpdatesBuildOnEarlierOnes() async throws {
        let data = try fixture()
        let composer = DocumentComposer(base: data)
        _ = try await composer.apply(recognize(data, pages: [2]))
        do {
            _ = try await composer.apply([0: Data("not a PDF".utf8)])
            XCTFail("An unreadable page must be reported")
        } catch {}
        let output = try await composer.apply(recognize(data, pages: [0]))
        try check(output.document)
        XCTAssertEqual((0..<3).map { output.document.page(at: $0)?.string?.contains("Recognized") }, [true, false, true])
        let again = try await composer.apply(recognize(data, pages: [0], replace: true)).document
        try check(again)
        XCTAssertEqual(again.page(at: 0)?.string?.trimmingCharacters(in: .whitespacesAndNewlines), "Recognized")
        let source = try firstPage(data)
        XCTAssertLessThan(difference(try pixels(source), try pixels(XCTUnwrap(again.page(at: 0)))), 0.01,
                          "A rebuilt page must look the same, with each annotation painted once")
    }

    func testProtectedPDFCanBeComposed() async throws {
        let plain = try XCTUnwrap(PDFDocument(data: fixture()))
        for user in ["user-secret", ""] {
            let data = try XCTUnwrap(plain.dataRepresentation(options: [
                PDFDocumentWriteOption.userPasswordOption: user, PDFDocumentWriteOption.ownerPasswordOption: "owner-secret"]))
            let source = try XCTUnwrap(PDFDocument(data: data))
            XCTAssertTrue(source.isEncrypted)
            if source.isLocked { XCTAssertTrue(source.unlock(withPassword: user)) }
            let page = try PageRecognizer.process(XCTUnwrap(source.page(at: 0)), engine: Fixed(runs: [word]))
            let composer = DocumentComposer(base: data, password: user.isEmpty ? nil : user)
            for _ in 0..<2 {
                let output = try await composer.apply([0: XCTUnwrap(page.pdfData)]).document
                XCTAssertFalse(output.isLocked)
                try check(output)
                XCTAssertTrue(output.page(at: 0)?.string?.contains("Recognized") == true)
            }
        }
    }

    func testAnnotationsAreRecognizedAlongWithThePage() throws {
        for rotation in [0, 90, 180, 270] {
            let page = try firstPage(fixture(rotation: rotation))
            let (bounds, transform) = try PageRecognizer.geometry(for: page)
            func image(_ annotations: Bool) throws -> [UInt8] {
                let image = try PageRenderer.render(page, region: bounds, transform: transform, minimumScale: 1,
                                                    pixelBudget: 300_000, includesAnnotations: annotations)
                return [UInt8](try XCTUnwrap(image.dataProvider?.data) as Data)
            }
            let changed = difference(try image(false), try image(true))
            XCTAssertGreaterThan(changed, 0, "The typed note and form value must be visible to OCR")
            XCTAssertLessThan(changed, 0.1, "Both renderers must place the page identically, rotation \(rotation)")
        }
        let page = try firstPage(fixture())
        let text = try RegionRecognizer.text(from: RegionRecognizer.recognize(page, region: CGRect(x: 40, y: 130, width: 240, height: 120)))
        XCTAssertTrue(text.contains("Typed note"), text)
        XCTAssertTrue(text.contains("Filled value"), text)
    }

    func testExtremePageShapesDoNotExhaustMemory() throws {
        for size in [CGSize(width: 14_000, height: 0.5), CGSize(width: 14_400, height: 14_400), CGSize(width: 2, height: 2)] {
            let data = NSMutableData(); var box = CGRect(origin: .zero, size: size)
            let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
            pdf.beginPDFPage(nil); pdf.endPDFPage(); pdf.closePDF()
            let recorder = Recorder()
            _ = try PageRecognizer.process(firstPage(data as Data), engine: recorder)
            let image = try XCTUnwrap(recorder.image)
            XCTAssertLessThanOrEqual(max(image.width, image.height), 16_385)
            XCTAssertLessThanOrEqual(image.width * image.height, 16_100_000)
        }
        let page = try firstPage(fixture())
        for region in [CGRect(x: 0, y: 0, width: CGFloat.infinity, height: 10), CGRect(x: 0, y: 0, width: 1e300, height: 1e300)] {
            // Must throw or clamp; converting an out-of-range size to Int would crash.
            _ = try? PageRenderer.render(page, region: region, transform: .identity, minimumScale: 3,
                                         pixelBudget: 16_000_000, includesAnnotations: false)
        }
    }

    func testRebuiltPhotographicPageStaysReasonablySized() throws {
        var generator = SystemRandomNumberGenerator()
        let bytes = Data((0..<(1200 * 1500 * 4)).map { _ in UInt8.random(in: 90...160, using: &generator) })
        let noise = try XCTUnwrap(CGImage(width: 1200, height: 1500, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4800,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
            provider: XCTUnwrap(CGDataProvider(data: bytes as CFData)), decode: nil, shouldInterpolate: false, intent: .defaultIntent))
        let data = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 612, height: 792)
        let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        pdf.beginPDFPage(nil); pdf.draw(noise, in: box); pdf.endPDFPage(); pdf.closePDF()
        let result = try PageRecognizer.process(firstPage(data as Data),
                                                replaceExistingText: true, engine: Fixed(runs: [word]))
        let raw = 1836 * 2376 * 3
        XCTAssertLessThan(try XCTUnwrap(result.pdfData).count, raw / 3, "A grainy scan must not be stored uncompressed")
    }

    func testCommentPopupsAreNeitherLostNorRepeated() async throws {
        let document = try XCTUnwrap(PDFDocument(data: fixture())), page = try XCTUnwrap(document.page(at: 0))
        let comment = PDFAnnotation(bounds: CGRect(x: 300, y: 500, width: 20, height: 20), forType: .text, withProperties: nil)
        comment.contents = "Remark"
        let popup = PDFAnnotation(bounds: CGRect(x: 200, y: 520, width: 100, height: 60), forType: .popup, withProperties: nil)
        page.addAnnotation(comment); page.addAnnotation(popup); comment.popup = popup
        let data = try XCTUnwrap(document.dataRepresentation())
        func types(_ document: PDFDocument?) -> [String] { (document?.page(at: 0)?.annotations ?? []).map { $0.type ?? "" }.sorted() }
        let resaved = PDFDocument(data: try XCTUnwrap(PDFDocument(data: data)?.dataRepresentation()))
        let composer = DocumentComposer(base: data)
        for _ in 0..<2 {
            let output = try await composer.apply(recognize(data, pages: [0])).document
            XCTAssertEqual(types(output), types(PDFDocument(data: data)), "Saving alone gives \(types(resaved))")
            XCTAssertEqual(output.page(at: 0)?.annotations.first { $0.type == "Text" }?.contents, "Remark")
        }
    }

    func testBothRenderersAgreeWhenTheCropBoxExceedsThePage() throws {
        var media = CGRect(x: 50, y: 40, width: 300, height: 400), crop = CGRect(x: 0, y: 0, width: 500, height: 600)
        let data = NSMutableData()
        let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &media, nil))
        pdf.beginPDFPage([kCGPDFContextCropBox as String: Data(bytes: &crop, count: MemoryLayout<CGRect>.size)] as CFDictionary)
        pdf.setFillColor(CGColor(gray: 0, alpha: 1)); pdf.fill(CGRect(x: 80, y: 90, width: 120, height: 60))
        pdf.endPDFPage(); pdf.closePDF()
        let page = try firstPage(data as Data)
        let (bounds, transform) = try PageRecognizer.geometry(for: page)
        let images = try [false, true].map { annotations in
            let image = try PageRenderer.render(page, region: bounds, transform: transform, minimumScale: 1,
                                                pixelBudget: 300_000, includesAnnotations: annotations)
            return [UInt8](try XCTUnwrap(image.dataProvider?.data) as Data)
        }
        XCTAssertLessThan(difference(images[0], images[1]), 0.005,
                          "\(bounds) \(transform) \(page.bounds(for: .cropBox)) \(page.transform(for: .cropBox))")
    }
}
