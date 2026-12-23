import Foundation
import CoreGraphics
import CoreText
import PDFKit
import Vision

public struct RecognizedRun {
    public let text: String
    /// Coordinates in the rendered page, in PDF points with a bottom-left origin.
    public let bounds: CGRect
    public let confidence: Float
    /// Counterclockwise quarter turns from left-to-right to the direction the text reads in:
    /// 1 reads up the page, 2 is upside down, 3 reads down the page.
    public let quarterTurns: Int
    public init(text: String, bounds: CGRect, confidence: Float = 1, quarterTurns: Int = 0) {
        self.text = text; self.bounds = bounds; self.confidence = confidence
        self.quarterTurns = ((quarterTurns % 4) + 4) % 4
    }

    /// Turns coordinates so that this run reads left to right with its origin at a corner of its box.
    var uprightTransform: CGAffineTransform {
        switch quarterTurns {
        case 1: return CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: bounds.maxX, ty: bounds.minY)
        case 2: return CGAffineTransform(a: -1, b: 0, c: 0, d: -1, tx: bounds.maxX, ty: bounds.maxY)
        case 3: return CGAffineTransform(a: 0, b: -1, c: 1, d: 0, tx: bounds.minX, ty: bounds.maxY)
        default: return CGAffineTransform(translationX: bounds.minX, y: bounds.minY)
        }
    }
    var uprightSize: CGSize {
        quarterTurns % 2 == 0 ? bounds.size : CGSize(width: bounds.height, height: bounds.width)
    }
}

public protocol TextRecognizer {
    func recognize(_ image: CGImage, pageSize: CGSize) throws -> [RecognizedRun]
}

public struct VisionTextRecognizer: TextRecognizer {
    private static let word = try! NSRegularExpression(pattern: "\\S+")
    public init() {}
    public func recognize(_ image: CGImage, pageSize: CGSize) throws -> [RecognizedRun] {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true
        request.minimumTextHeight = 0.003
        try VNImageRequestHandler(cgImage: image).perform([request])
        return (request.results ?? []).flatMap { observation -> [RecognizedRun] in
            guard let candidate = observation.topCandidates(1).first else { return [] }
            let string = candidate.string
            let turns = quarterTurns(of: observation, pageSize: pageSize)
            // Keep punctuation with its word so copying preserves what was recognized.
            var runs: [RecognizedRun] = []
            for match in Self.word.matches(in: string, range: NSRange(string.startIndex..., in: string)) {
                guard let range = Range(match.range, in: string),
                      let box = try? candidate.boundingBox(for: range) else { continue }
                let normalized = box.boundingBox
                runs.append(RecognizedRun(text: String(string[range]), bounds: CGRect(
                    x: normalized.minX * pageSize.width, y: normalized.minY * pageSize.height,
                    width: normalized.width * pageSize.width, height: normalized.height * pageSize.height),
                    confidence: candidate.confidence, quarterTurns: turns))
            }
            return runs
        }
    }

    /// The corners follow the text, so the bottom edge gives the reading direction. It is taken
    /// from the whole line, because the edge of a short word is too small to be reliable.
    private func quarterTurns(of line: VNRectangleObservation, pageSize: CGSize) -> Int {
        let angle = atan2((line.bottomRight.y - line.bottomLeft.y) * pageSize.height,
                          (line.bottomRight.x - line.bottomLeft.x) * pageSize.width)
        return angle.isFinite ? Int((angle / (.pi / 2)).rounded()) : 0
    }
}

public enum RecognitionError: LocalizedError {
    case invalidPage, renderingFailed, writingFailed
    public var errorDescription: String? {
        switch self {
        case .invalidPage: return "This PDF page could not be read."
        case .renderingFailed: return "This page could not be rendered for text recognition."
        case .writingFailed: return "The selectable text layer could not be created."
        }
    }
}

public struct PageRecognitionResult {
    /// A one-page PDF with the source page's boxes and rotation but without its annotations,
    /// or nil when there was nothing to add. `DocumentComposer` puts it into a document.
    public let pdfData: Data?
    public let addedWordCount: Int
}

public enum PageRecognizer {
    /// Rasterization and the PDF text layer use the same transform, including crop and rotation.
    public static func geometry(for page: PDFPage) throws -> (CGRect, CGAffineTransform) {
        guard let ref = page.pageRef else { throw RecognitionError.invalidPage }
        let crop = ref.getBoxRect(.cropBox)
        let quarterTurn = abs(ref.rotationAngle % 180) == 90
        let bounds = CGRect(origin: .zero, size: quarterTurn
            ? CGSize(width: crop.height, height: crop.width) : crop.size)
        guard bounds.width > 0, bounds.height > 0, bounds.width.isFinite, bounds.height.isFinite else { throw RecognitionError.invalidPage }
        return (bounds, ref.getDrawingTransform(.cropBox, rect: bounds, rotate: 0, preserveAspectRatio: true))
    }

    public static func process(_ page: PDFPage, replaceExistingText: Bool = false,
                               engine: any TextRecognizer = VisionTextRecognizer()) throws -> PageRecognitionResult {
        guard let ref = page.pageRef else { throw RecognitionError.invalidPage }
        let (bounds, transform) = try geometry(for: page)
        let hasAnnotations = !page.visibleAnnotations.isEmpty
        // Keep card-sized scans large enough for small lettering. Ordinary pages retain
        // the 216 DPI baseline; all renders remain capped at 16 MP.
        func render(includesAnnotations: Bool) throws -> CGImage {
            try PageRenderer.render(page, region: bounds, transform: transform, minimumScale: 3,
                                    pixelBudget: 16_000_000, includesAnnotations: includesAnnotations)
        }
        let image = try render(includesAnnotations: hasAnnotations)
        let recognized = try engine.recognize(image, pageSize: bounds.size)
        try Task.checkCancellation()

        let rebuildText = replaceExistingText || shouldRebuildScanText(page, recognized: recognized, transform: transform)
        let nativeBoxes: [CGRect] = rebuildText ? [] : (0..<page.numberOfCharacters).compactMap { index in
            let box = page.characterBounds(at: index).applying(transform)
            return box.isEmpty || box.isInfinite || box.isNull ? nil : box
        }
        // Trust embedded text only when both its position and characters agree.
        // Broken font mappings can report large bounds for very little usable text.
        let additions = recognized.filter { run in
            guard !run.bounds.isEmpty else { return false }
            let covered = nativeBoxes.reduce(CGFloat.zero) { partial, box in
                let overlap = run.bounds.intersection(box)
                return partial + (overlap.isNull ? 0 : overlap.width * overlap.height)
            }
            guard covered / (run.bounds.width * run.bounds.height) >= 0.25 else { return true }
            let nativeText = page.selection(for: run.bounds.applying(transform.inverted()))?.string ?? ""
            let expected = normalized(run.text)
            return expected.isEmpty || !normalized(nativeText).contains(expected)
        }
        guard !additions.isEmpty else { return PageRecognitionResult(pdfData: nil, addedWordCount: 0) }

        // Keep the source page's own boxes and rotation. Annotations, links, and bookmarks use
        // those coordinates and stay valid when they are carried over to this page.
        let output = NSMutableData()
        var mediaBox = ref.getBoxRect(.mediaBox)
        guard let consumer = CGDataConsumer(data: output),
              let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
        else { throw RecognitionError.writingFailed }
        context.beginPDFPage([kCGPDFContextMediaBox as String: boxData(mediaBox),
                              kCGPDFContextCropBox as String: boxData(ref.getBoxRect(.cropBox))] as CFDictionary)
        if !rebuildText { context.drawPDFPage(ref) }
        context.concatenate(transform.inverted())
        if rebuildText {
            // Annotations are carried over separately and must not be painted into the background too.
            let background = hasAnnotations ? try render(includesAnnotations: false) : image
            context.draw(PageRenderer.compressed(background), in: bounds)
        }
        for run in additions { drawInvisible(run, in: context) }
        context.endPDFPage()
        context.closePDF()
        return PageRecognitionResult(pdfData: try rotated(output as Data, by: Int(ref.rotationAngle)),
                                     addedWordCount: additions.count)
    }

    private static func boxData(_ box: CGRect) -> Data { withUnsafeBytes(of: box) { Data($0) } }

    /// Core Graphics can write page boxes but not a page rotation.
    private static func rotated(_ data: Data, by angle: Int) throws -> Data {
        guard angle % 360 != 0 else { return data }
        guard let document = PDFDocument(data: data), let page = document.page(at: 0) else { throw RecognitionError.writingFailed }
        page.rotation = angle
        guard let result = document.dataRepresentation() else { throw RecognitionError.writingFailed }
        return result
    }

    private static func shouldRebuildScanText(_ page: PDFPage, recognized: [RecognizedRun],
                                              transform: CGAffineTransform) -> Bool {
        guard let ref = page.pageRef, ScanTextLayer.isImageWithOnlyInvisibleText(ref) else { return false }
        // A stamp or note over the scan says nothing about the quality of the scan's own text.
        // Highlights and drawings add no text, so what they cover still counts.
        let covering = page.annotations.filter { ["FreeText", "Stamp", "Widget"].contains($0.type ?? "") }.map(\.bounds)
        let recognized = recognized.filter { run in
            !covering.contains { $0.applying(transform).intersects(run.bounds) }
        }
        let covered = covering.reduce(0) { $0 + normalized(page.selection(for: $1)?.string ?? "").count }
        let native = normalized(page.string ?? "").count - covered
        let fresh = normalized(recognized.map(\.text).joined(separator: " "))
        // Do not discard a populated OCR layer when the new engine recognizes very
        // little (for example, an unsupported script). A manual retry remains available.
        guard native > 0, Double(fresh.count) >= Double(native) * 0.8 else { return false }
        return recognized.contains { run in
            let expected = normalized(run.text)
            guard run.confidence >= 0.85, expected.count >= 3 else { return false }
            let embedded = normalized(page.selection(for: run.bounds.applying(transform.inverted()))?.string ?? "")
            return !embedded.isEmpty && !embedded.contains(expected)
        }
    }

    private static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .filter { $0.isLetter || $0.isNumber }
    }

    private static func drawInvisible(_ run: RecognizedRun, in context: CGContext) {
        let font = CTFontCreateWithName("Helvetica" as CFString, 12, nil)
        // Explicit separators prevent PDFKit joining close OCR boxes into "isan".
        let attributed = NSAttributedString(string: run.text + " ",
            attributes: [NSAttributedString.Key(kCTFontAttributeName as String): font])
        let line = CTLineCreateWithAttributedString(attributed)
        var ascent: CGFloat = 0, descent: CGFloat = 0
        let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, &descent, nil)
            - CTLineGetTrailingWhitespaceWidth(line))
        guard width > 0, ascent + descent > 0 else { return }
        context.saveGState()
        context.concatenate(run.uprightTransform)
        context.scaleBy(x: run.uprightSize.width / width, y: run.uprightSize.height / (ascent + descent))
        context.textMatrix = .identity
        context.textPosition = CGPoint(x: 0, y: descent)
        context.setTextDrawingMode(.invisible)
        CTLineDraw(line, context)
        context.restoreGState()
    }
}
