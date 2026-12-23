import Foundation
import PDFKit

public enum RegionRecognizer {
    /// Input is a rectangle in the PDF page's coordinate system, including crop/rotation.
    public static func recognize(_ page: PDFPage, region: CGRect,
                                 engine: any TextRecognizer = VisionTextRecognizer()) throws -> [RecognizedRun] {
        let (bounds, transform) = try PageRecognizer.geometry(for: page)
        let crop = region.standardized.applying(transform).intersection(bounds)
        guard !crop.isNull, crop.width >= 1, crop.height >= 1 else { throw RecognitionError.invalidPage }
        let image = try PageRenderer.render(page, region: crop, transform: transform, minimumScale: 6,
                                            pixelBudget: 8_000_000, includesAnnotations: !page.visibleAnnotations.isEmpty)
        try Task.checkCancellation()
        let runs = try engine.recognize(image, pageSize: crop.size)
        try Task.checkCancellation()
        return runs
    }
    public static func text(from runs: [RecognizedRun]) -> String {
        // A focused region is read top-to-bottom, then left-to-right within a line.
        var lines: [[RecognizedRun]] = []
        for run in runs.sorted(by: { $0.bounds.midY > $1.bounds.midY }) {
            if let index = lines.firstIndex(where: { line in
                guard let first = line.first else { return false }
                return abs(first.bounds.midY - run.bounds.midY) < min(first.bounds.height, run.bounds.height) * 0.6
            }) { lines[index].append(run) } else { lines.append([run]) }
        }
        return lines.map { $0.sorted { $0.bounds.minX < $1.bounds.minX }.map(\.text).joined(separator: " ") }.joined(separator: "\n")
    }
}
