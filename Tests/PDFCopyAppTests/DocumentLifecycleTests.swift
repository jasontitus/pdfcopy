import XCTest
import PDFKit
import CoreText
import PDFCopyCore
@testable import PDFCopy

/// Uses a scripted recognizer so scheduling and failure handling do not depend on Vision.
final class DocumentLifecycleTests: XCTestCase {
    private final class ScriptedRecognizer: TextRecognizer, @unchecked Sendable {
        private let lock = NSLock()
        private var calls = 0
        private let delay: TimeInterval
        private let failures: Set<Int>
        private let text: String?
        init(delay: TimeInterval = 0, failures: Set<Int> = [], text: String? = "Recognized") {
            self.delay = delay; self.failures = failures; self.text = text
        }
        var count: Int { lock.withLock { calls } }
        func recognize(_ image: CGImage, pageSize: CGSize) throws -> [RecognizedRun] {
            let call = lock.withLock { calls += 1; return calls }
            Thread.sleep(forTimeInterval: delay)
            if failures.contains(call) { throw RecognitionError.renderingFailed }
            return text.map { [RecognizedRun(text: $0, bounds: CGRect(x: 40, y: 100, width: 120, height: 20))] } ?? []
        }
    }
    private var files: [URL] = []
    private let suite = "PDFCopyLifecycle"
    private var defaults: UserDefaults { UserDefaults(suiteName: suite)! }
    private func cache() -> OCRCache {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("lifecycle-cache-\(UUID())")
        files.append(folder)
        return OCRCache(directory: folder)
    }
    override func tearDown() { files.forEach { try? FileManager.default.removeItem(at: $0) }; files = [] }

    private func file(pages: Int, password: String? = nil, configure: (PDFDocument) -> Void = { _ in }) throws -> URL {
        let data = NSMutableData(); var box = CGRect(x: 0, y: 0, width: 300, height: 400)
        let pdf = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
        let font = CTFontCreateWithName("Helvetica" as CFString, 18, nil)
        for _ in 0..<pages {
            pdf.beginPDFPage(nil); pdf.textPosition = CGPoint(x: 40, y: 300)
            CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Embedded words", attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font])), pdf)
            pdf.endPDFPage()
        }
        pdf.closePDF()
        let document = try XCTUnwrap(PDFDocument(data: data as Data)); configure(document)
        let options = password.map { [PDFDocumentWriteOption.userPasswordOption: $0, PDFDocumentWriteOption.ownerPasswordOption: "owner"] }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("lifecycle-\(UUID()).pdf")
        try XCTUnwrap(options.map { document.dataRepresentation(options: $0) } ?? document.dataRepresentation()).write(to: url)
        files.append(url)
        return url
    }
    @MainActor private func wait(_ message: String, timeout: TimeInterval = 15, until condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(condition(), message)
    }
    @MainActor private func open(_ url: URL, engine: ScriptedRecognizer, cache: OCRCache? = nil) async -> (DocumentModel, PDFView) {
        let model = DocumentModel(cache: cache, defaults: defaults, engine: engine)
        let view = PDFView(frame: CGRect(x: 0, y: 0, width: 400, height: 500))
        view.displayMode = .singlePageContinuous
        model.attach(view)
        await model.load(url)
        view.document = model.document
        return (model, view)
    }

    @MainActor func testVisiblePageOfALongDocumentDoesNotWaitForABatch() async throws {
        let engine = ScriptedRecognizer(delay: 0.3)
        let (model, view) = await open(try file(pages: 30), engine: engine)
        try await wait("The first page should be shown early") { model.readyPages.contains(0) }
        XCTAssertTrue(model.running)
        XCTAssertLessThan(model.processed, 8)
        XCTAssertTrue(view.document?.page(at: 0)?.string?.contains("Recognized") == true)
        model.toggleProcessing()
    }

    @MainActor func testEveryPageOfALongDocumentIsEventuallyUpdatedOnce() async throws {
        let (model, view) = await open(try file(pages: 30), engine: ScriptedRecognizer())
        try await wait("All pages become ready") { model.readyPages.count == 30 }
        XCTAssertFalse(model.running)
        for index in 0..<30 {
            let text = view.document?.page(at: index)?.string ?? ""
            XCTAssertEqual(text.components(separatedBy: "Recognized").count, 2, "page \(index): \(text)")
            XCTAssertEqual(text.components(separatedBy: "Embedded words").count, 2, "page \(index): \(text)")
        }
        XCTAssertTrue(model.status.hasPrefix("Ready"), model.status)
    }

    @MainActor private func assertAllRecognizedOnce(_ view: PDFView, pages: Int, line: UInt = #line) {
        for index in 0..<pages {
            let text = view.document?.page(at: index)?.string ?? ""
            XCTAssertEqual(text.components(separatedBy: "Recognized").count, 2, "page \(index): \(text)", line: line)
        }
    }

    @MainActor func testQuittingPartwayKeepsThePagesAlreadyRecognized() async throws {
        let url = try file(pages: 70), cache = cache(), data = try Data(contentsOf: url)
        let slow = ScriptedRecognizer(delay: 0.05)
        var (model, view) = await open(url, engine: slow, cache: cache)
        var saved: Set<Int> = []
        let deadline = Date().addingTimeInterval(20)
        while saved.isEmpty, Date() < deadline {
            if case .partial(_, let pages) = await cache.lookup(source: data).entry { saved = pages }
            try await Task.sleep(nanoseconds: 30_000_000)
        }
        XCTAssertGreaterThanOrEqual(saved.count, 25)
        XCTAssertLessThan(saved.count, 70)
        XCTAssertTrue(model.running, "Progress is saved without waiting for the end")
        withExtendedLifetime(view) {}
        // Opening something else stops this pass just as quitting does.
        await model.load(try file(pages: 1))
        guard case .partial(_, let kept) = await cache.lookup(source: data).entry else { return XCTFail("Progress lost") }
        let engine = ScriptedRecognizer()
        (model, view) = await open(url, engine: engine, cache: cache)
        try await wait("The remaining pages finish") { model.readyPages.count == 70 }
        XCTAssertEqual(engine.count, 70 - kept.count, "Saved pages must not be recognized again")
        assertAllRecognizedOnce(view, pages: 70)
        try await waitForCompleteCopy(of: data, in: cache)
    }

    @MainActor func testShortDocumentIsSavedWhenLeavingOrQuittingEarly() async throws {
        let cache = cache()
        for quits in [true, false] {
            let url = try file(pages: quits ? 10 : 12), data = try Data(contentsOf: url)
            let (model, view) = await open(url, engine: ScriptedRecognizer(delay: 0.1), cache: cache)
            try await wait("Some pages are shown") { model.readyPages.count >= 1 && model.processed >= 3 }
            let processed = model.processed
            XCTAssertTrue(model.running)
            if quits { await model.finishSaving() } else { await model.load(try file(pages: 1)) }
            guard case .partial(_, let pages) = try await savedEntry(of: data, in: cache) else { return XCTFail("Not saved") }
            // Quitting also waits for pages that were recognized but not composed yet.
            if quits { XCTAssertGreaterThanOrEqual(pages.count, processed) }
            withExtendedLifetime(view) {}
        }
    }

    @MainActor func testOneFailingPageDoesNotDiscardTheOthers() async throws {
        let url = try file(pages: 4), cache = cache(), data = try Data(contentsOf: url)
        let (model, first) = await open(url, engine: ScriptedRecognizer(failures: [3]), cache: cache)
        try await wait("The other pages become ready") { model.readyPages.count == 3 && !model.running }
        withExtendedLifetime(first) {}
        var entry: OCRCache.Entry?
        let deadline = Date().addingTimeInterval(3)
        while entry == nil, Date() < deadline {
            entry = await cache.lookup(source: data).entry
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        guard case .partial(_, let pages) = entry else { return XCTFail("Expected an unfinished copy") }
        XCTAssertEqual(pages.count, 3)
        let engine = ScriptedRecognizer()
        let (reopened, view) = await open(url, engine: engine, cache: cache)
        try await wait("The failed page is tried again") { reopened.readyPages.count == 4 }
        XCTAssertEqual(engine.count, 1)
        assertAllRecognizedOnce(view, pages: 4)
        try await waitForCompleteCopy(of: data, in: cache)
    }

    @MainActor func testProgressIsSavedWhenPagesNeedNoAddedText() async throws {
        let url = try file(pages: 60), cache = cache(), data = try Data(contentsOf: url)
        let (model, first) = await open(url, engine: ScriptedRecognizer(delay: 0.03, failures: [40], text: nil), cache: cache)
        try await wait("Progress is saved during the pass") { model.processed >= 30 }
        let early = try await savedEntry(of: data, in: cache)
        guard case .partial(nil, let some) = early else { return XCTFail("\(String(describing: early))") }
        XCTAssertGreaterThanOrEqual(some.count, 25)
        try await wait("The pass ends") { !model.running }
        withExtendedLifetime(first) {}
        let deadline = Date().addingTimeInterval(5)
        var count = 0
        while count < 59, Date() < deadline {
            if case .partial(nil, let pages) = await cache.lookup(source: data).entry { count = pages.count }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(count, 59)
        let engine = ScriptedRecognizer(text: nil)
        let (reopened, view) = await open(url, engine: engine, cache: cache)
        try await wait("Only the failed page is tried again") { reopened.readyPages.count == 60 }
        withExtendedLifetime(view) {}
        XCTAssertEqual(engine.count, 1)
    }

    @MainActor func testHoldingASelectionDoesNotPreventSaving() async throws {
        let url = try file(pages: 12), cache = cache(), data = try Data(contentsOf: url)
        let (model, view) = await open(url, engine: ScriptedRecognizer(delay: 0.05), cache: cache)
        view.setCurrentSelection(try XCTUnwrap(view.document?.page(at: 0)?.selection(for: NSRange(location: 0, length: 8))), animate: false)
        model.selectionChanged()
        XCTAssertTrue(model.hasSelection)
        try await waitForCompleteCopy(of: data, in: cache)
        XCTAssertTrue(model.hasSelection)
        XCTAssertFalse(model.waitingPages.isEmpty, "The page on screen has not changed under the selection")
        withExtendedLifetime(view) {}
    }

    @MainActor func testFailedRetryKeepsTheCompleteCopy() async throws {
        let url = try file(pages: 3), cache = cache(), data = try Data(contentsOf: url)
        let (model, view) = await open(url, engine: ScriptedRecognizer(failures: [4]), cache: cache)
        try await wait("All pages become ready") { model.readyPages.count == 3 && !model.running }
        try await waitForCompleteCopy(of: data, in: cache)
        model.retryPage()
        try await wait("The retry fails") { !model.failedPages.isEmpty && !model.running }
        model.suspend(); model.resume()
        try await Task.sleep(nanoseconds: 300_000_000)
        guard case .recognized = await cache.lookup(source: data).entry else { return XCTFail("The complete copy was replaced") }
        withExtendedLifetime(view) {}
    }

    @MainActor private func savedEntry(of data: Data, in cache: OCRCache) async throws -> OCRCache.Entry? {
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            if let entry = await cache.lookup(source: data).entry { return entry }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }

    @MainActor private func waitForCompleteCopy(of data: Data, in cache: OCRCache) async throws {
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if case .recognized = await cache.lookup(source: data).entry { return }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTFail("The finished copy replaces the unfinished one")
    }

    @MainActor func testPausedRetryCanBeResumed() async throws {
        let engine = ScriptedRecognizer(delay: 0.3)
        let (model, view) = await open(try file(pages: 1), engine: engine)
        try await wait("Ready") { model.readyPages.contains(0) }
        model.retryPage(); XCTAssertTrue(model.running)
        model.toggleProcessing(); XCTAssertFalse(model.running)
        XCTAssertTrue(model.canResume, "Progress was already complete, but there is still work to resume")
        model.toggleProcessing()
        try await wait("Resumed retry finishes") { model.readyPages.contains(0) && !model.running }
        XCTAssertFalse(model.canResume)
        withExtendedLifetime(view) {}
    }

    @MainActor func testFailedFirstPassRetriesWithoutDiscardingEmbeddedText() async throws {
        let (model, view) = await open(try file(pages: 1), engine: ScriptedRecognizer(failures: [1, 3]))
        try await wait("Fails") { model.failedPages == [0] && !model.running }
        XCTAssertTrue(model.status.contains("failed"), model.status)
        model.retryPage()
        XCTAssertTrue(model.failedPages.isEmpty)
        try await wait("Retry succeeds") { model.readyPages.contains(0) }
        XCTAssertTrue(view.document?.string?.contains("Embedded words") == true, "A retry is not a rebuild")
        XCTAssertTrue(view.document?.string?.contains("Recognized") == true)
        // The user now asks for a rebuild, which fails once; retrying must still rebuild.
        model.retryPage()
        try await wait("Rebuild fails") { model.failedPages == [0] && !model.running }
        model.retryPage()
        try await wait("Rebuild succeeds") { model.readyPages.contains(0) && !model.running && model.waitingPages.isEmpty }
        XCTAssertFalse(view.document?.string?.contains("Embedded words") == true)
        XCTAssertTrue(view.document?.string?.contains("Recognized") == true)
    }

    @MainActor func testRecognitionStaysStoppedInTheBackground() async throws {
        let engine = ScriptedRecognizer(delay: 0.1)
        let url = try file(pages: 4)
        let (model, view) = await open(url, engine: engine)
        XCTAssertTrue(model.running)
        model.suspend(); XCTAssertFalse(model.running)
        await model.load(url)
        XCTAssertFalse(model.running, "A PDF that finishes loading in the background must wait")
        try await Task.sleep(nanoseconds: 300_000_000)
        let calls = engine.count
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(engine.count, calls)
        model.resume(); XCTAssertTrue(model.running)
        try await wait("Finishes after returning") { model.readyPages.count == 4 }
        // Pausing is the user's choice and survives a trip to the background.
        model.retryPage(); model.toggleProcessing(); model.suspend(); model.resume()
        XCTAssertFalse(model.running); XCTAssertTrue(model.canResume)
        withExtendedLifetime(view) {}
    }

    @MainActor func testPDFOpenedBeforeReturningToTheForegroundIsRecognized() async throws {
        let model = DocumentModel(cache: nil, engine: ScriptedRecognizer()), view = PDFView()
        model.attach(view); model.suspend()
        await model.load(try file(pages: 2)); view.document = model.document
        XCTAssertFalse(model.running)
        model.resume()
        try await wait("Starts when active") { model.readyPages.count == 2 }
    }

    @MainActor func testApplyingImprovedTextDoesNotWaitForABatch() async throws {
        let (model, view) = await open(try file(pages: 6), engine: ScriptedRecognizer(delay: 0.5))
        try await wait("First page is recognized") { model.waitingPages.contains(0) }
        view.setCurrentSelection(view.document?.page(at: 0)?.selection(for: NSRange(location: 0, length: 8)), animate: false)
        model.selectionChanged(); XCTAssertTrue(model.canApplyText)
        model.applyImprovedText()
        try await wait("Applied while still running") { model.readyPages.contains(0) }
        XCTAssertTrue(model.running)
        model.toggleProcessing()
    }

    @MainActor func testUnreadableFileKeepsTheOpenDocument() async throws {
        let (model, view) = await open(try file(pages: 1), engine: ScriptedRecognizer())
        let current = model.document
        let bad = FileManager.default.temporaryDirectory.appendingPathComponent("bad-\(UUID()).pdf")
        try Data("not a PDF".utf8).write(to: bad); files.append(bad)
        await model.load(bad)
        XCTAssertEqual(model.error, "This file is not a readable PDF.")
        XCTAssertTrue(model.document === current); XCTAssertFalse(model.opening)
        XCTAssertTrue(view.document === current)
        model.error = nil
        await model.load(bad.appendingPathExtension("missing"))
        XCTAssertNotNil(model.error); XCTAssertTrue(model.document === current)
    }

    @MainActor func testLatestOpenRequestWins() async throws {
        let first = try file(pages: 1), second = try file(pages: 2)
        let model = DocumentModel(cache: nil, engine: ScriptedRecognizer())
        model.open(first); model.open(second)
        try await wait("Opens") { !model.opening && model.document != nil }
        XCTAssertEqual(model.pageCount, 2); XCTAssertEqual(model.fileName, second.lastPathComponent)
    }

    @MainActor func testPasswordProtectedPDFIsRecognizedAfterUnlocking() async throws {
        let (model, view) = await open(try file(pages: 2, password: "secret"), engine: ScriptedRecognizer())
        XCTAssertTrue(model.needsPassword); XCTAssertEqual(model.pageReadiness, "")
        model.password = "wrong"; model.unlock(); XCTAssertNotNil(model.error); XCTAssertTrue(model.needsPassword)
        model.password = "secret"; model.unlock()
        XCTAssertEqual(model.password, "")
        try await wait("Ready") { model.readyPages.count == 2 }
        XCTAssertFalse(view.document?.isLocked ?? true)
        XCTAssertTrue(view.document?.page(at: 1)?.string?.contains("Recognized") == true)
    }

    @MainActor func testFittedZoomKeepsFollowingTheWindow() async throws {
        let url = try file(pages: 1)
        let (model, view) = await open(url, engine: ScriptedRecognizer(delay: 0.1))
        view.autoScales = true; view.layoutDocumentView()
        try await wait("Ready") { model.readyPages.contains(0) }
        XCTAssertTrue(view.autoScales, "An OCR refresh must not freeze the zoom level")
        let (other, fixed) = await open(url, engine: ScriptedRecognizer(delay: 0.1))
        fixed.scaleFactor = 1.7
        try await wait("Ready") { other.readyPages.contains(0) }
        XCTAssertEqual(fixed.scaleFactor, 1.7, accuracy: 0.001)
    }

    @MainActor func testFormFieldsAreReadOnlyAndSurviveRecognition() async throws {
        let url = try file(pages: 1) { document in
            let field = PDFAnnotation(bounds: CGRect(x: 40, y: 200, width: 150, height: 24), forType: .widget, withProperties: nil)
            field.widgetFieldType = .text; field.fieldName = "name"; field.widgetStringValue = "Kept value"
            document.page(at: 0)?.addAnnotation(field)
        }
        let (model, view) = await open(url, engine: ScriptedRecognizer(delay: 0.1))
        view.layoutDocumentView(); view.lockVisibleFormFields()
        XCTAssertEqual(view.document?.page(at: 0)?.annotations.map(\.isReadOnly), [true])
        try await wait("Ready") { model.readyPages.contains(0) }
        let fields = view.document?.page(at: 0)?.annotations ?? []
        XCTAssertEqual(fields.map(\.widgetStringValue), ["Kept value"])
        XCTAssertEqual(fields.map(\.isReadOnly), [true])
    }

    @MainActor func testOnlyOrdinaryLinksAreOpened() throws {
        for allowed in ["https://example.com", "HTTP://example.com", "mailto:a@example.com", "tel:5550100"] {
            XCTAssertTrue(ExternalLinkPolicy.allows(try XCTUnwrap(URL(string: allowed))), allowed)
        }
        for blocked in ["file:///Applications/Calculator.app", "ssh://example.com", "x-apple.systempreferences:", "javascript:alert(1)", "relative"] {
            XCTAssertFalse(ExternalLinkPolicy.allows(try XCTUnwrap(URL(string: blocked))), blocked)
        }
        let model = DocumentModel(cache: nil)
        model.openLink(try XCTUnwrap(URL(string: "file:///etc/hosts")))
        XCTAssertTrue(model.error?.contains("file:///etc/hosts") == true)
    }
}
