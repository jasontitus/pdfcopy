import XCTest
import AppKit
import PDFKit
@testable import PDFCopyCore

final class ProbeTests: XCTestCase {
    struct Fixed: TextRecognizer {
        let runs: [RecognizedRun]
        func recognize(_ image: CGImage, pageSize: CGSize) throws -> [RecognizedRun] { runs }
    }
    func testProbe() throws {
        let maker = PageRecognizerTests()
        for scanned in [true, false] {
            let source = try maker.makePDF(scanned: scanned)
            print("PROBE source scanned=\(scanned) n=\(source.numberOfCharacters) s=\(String(describing: source.string).debugDescription) b0=\(source.numberOfCharacters > 0 ? source.characterBounds(at: 0) : .null)")
            let sets: [String: [RecognizedRun]] = [
                "one": [.init(text: "Scanned", bounds: CGRect(x: 60, y: 540, width: 100, height: 26))],
                "oneNatural": [.init(text: "Scanned", bounds: CGRect(x: 60, y: 540, width: 60, height: 14))],
                "two": [.init(text: "Scanned", bounds: CGRect(x: 60, y: 540, width: 100, height: 26)), .init(text: "words", bounds: CGRect(x: 170, y: 540, width: 80, height: 26))],
                "lines": [.init(text: "Scanned", bounds: CGRect(x: 60, y: 540, width: 100, height: 26)), .init(text: "words", bounds: CGRect(x: 60, y: 440, width: 80, height: 26))]]
            for (name, runs) in sets.sorted(by: { $0.key < $1.key }) {
                for replace in [false, true] {
                    let result = try PageRecognizer.process(source, replaceExistingText: replace, engine: Fixed(runs: runs))
                    let doc = PDFDocument(data: result.pdfData!)!, page = doc.page(at: 0)!
                    print("PROBE  \(name) replace=\(replace) n=\(page.numberOfCharacters) s=\((page.string ?? "nil").debugDescription)")
                    for run in runs {
                        for f in [0.05, 0.25, 0.5, 0.75, 0.95] {
                            let p = CGPoint(x: run.bounds.minX + run.bounds.width * f, y: run.bounds.midY)
                            let i = page.characterIndex(at: p)
                            print("PROBE    \(run.text)@\(f) word=\((page.selectionForWord(at: p)?.string ?? "nil").debugDescription) idx=\(i) cb=\(i >= 0 && i < page.numberOfCharacters ? page.characterBounds(at: i) : .null) ours=\((PreciseTextSelection.word(on: page, at: p)?.string ?? "nil").debugDescription)")
                        }
                    }
                }
            }
        }
        let vision = try PageRecognizer.process(maker.makePDF(scanned: true))
        let page = PDFDocument(data: vision.pdfData!)!.page(at: 0)!
        print("PROBE vision s=\((page.string ?? "nil").debugDescription)")
        for x in stride(from: 65.0, to: 380, by: 15) {
            let p = CGPoint(x: x, y: 557)
            print("PROBE    x=\(x) word=\((page.selectionForWord(at: p)?.string ?? "nil").debugDescription) ours=\((PreciseTextSelection.word(on: page, at: p)?.string ?? "nil").debugDescription)")
        }
    }
}
