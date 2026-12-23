#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import PDFCopyCore
import SwiftUI

@MainActor
final class DocumentModel: ObservableObject {
    @Published var document: PDFDocument?
    @Published var fileName = "PDFCopy"
    @Published var currentPage = 0 { didSet { if currentPage != oldValue { composeIfNeeded() } } }
    @Published var processed = 0
    @Published var running = false
    @Published var status = "Open a PDF to get started"
    @Published var error: String?
    @Published var password = ""
    @Published var needsPassword = false
    @Published var hasSelection = false
    /// The start of the selected text, for display.
    @Published private(set) var selectionPreview = ""
    @Published private(set) var opening = false
    @Published var failedPages: Set<Int> = []
    @Published private(set) var readyPages: Set<Int> = []
    @Published private(set) var waitingPages: Set<Int> = []
    @Published var selectingRegion = false
    @Published var showsRegionResult = false
    @Published private(set) var recognizingRegion = false
    @Published private(set) var regionText = ""
    @Published private(set) var regionMessage = ""
    @Published var showsCacheSettings = false
    @Published private(set) var remembersOCR: Bool
    @Published private(set) var cacheMessage = ""
    @Published private(set) var cacheBytes = 0
    @Published private(set) var openingCache = false
    let search = PDFSearchModel()
    @Published var showsSearch = false
    weak var pdfView: PDFView?
    private let engine: any TextRecognizer
    private let cache: OCRCache?
    private let defaults: UserDefaults
    private var cacheLookup: OCRCache.Lookup?
    private var cacheOpening: Task<Void, Never>?
    private var cacheWriting: Task<Void, Never>?
    private var cacheAllowed = false
    private var hasUnsavedOCR = false
    private var regionJob: Task<Void, Never>?
    private var regionGeneration = UUID()
    private let regionWorker = RegionWorker()
    private var sourceData: Data?
    private var openRequest = UUID()
    private var openJob: Task<Void, Never>?
    /// Changes when another PDF opens. Pausing recognition only changes `generation`.
    private var documentID = UUID()
    private var worker: OCRWorker?
    private var job: Task<Void, Never>?
    private var generation = UUID()
    private var pending: Set<Int> = []
    private var forced: Set<Int> = []
    private var failedRebuilds: Set<Int> = []
    private var completed: Set<Int> = []
    private var activeRequest: (index: Int, replace: Bool)?
    private var suspended = false
    private var resumesWhenActive = false

    // Recognized pages move from `replacements`, through the composer, to `prepared`, and onto the screen.
    private struct PreparedUpdate {
        let document: PDFDocument
        let data: Data
        let pages: Set<Int>
    }
    private var composer: DocumentComposer?
    private var composition: Task<Void, Never>?
    private var replacements: [Int: Data] = [:]
    private var composing: Set<Int> = []
    private var composedCount = 0
    /// Pages in `replacements` or being composed whose embedded text was discarded on request.
    private var rebuilt: Set<Int> = []
    private var composesNow = false
    private var prepared: PreparedUpdate?
    /// The newest composed PDF, shown or not; nil while recognition has added nothing.
    private var composedData: Data?
    /// Pages whose text in `composedData` is usable. A page stays done while it is retried,
    /// because its earlier text remains until a new result replaces it.
    private var donePages: Set<Int> = []
    private var displayUpdate: Task<Void, Never>?
    private var liveScrolling = false
    private var lastViewportActivity = -Double.infinity
    private var applyingPages = false
    private let updateBatchSize = 8
    /// Bounds the wait for text further on, and the work lost if the app is killed.
    private let maximumBatchSize = 50
    private var savedPageCount = 0
    private let idleDelay: TimeInterval = 0.5

    init(cache: OCRCache? = .shared, defaults: UserDefaults = .standard,
         engine: any TextRecognizer = VisionTextRecognizer()) {
        self.cache = cache; self.defaults = defaults; self.engine = engine
        self.remembersOCR = defaults.object(forKey: "rememberOCR") as? Bool ?? true
    }

    var pageReadiness: String {
        guard let document, pageCount > 0, !needsPassword else { return "" }
        guard document.allowsCopying else { return "This PDF does not permit copying text" }
        let number = currentPage + 1
        if failedPages.contains(currentPage) { return "Page \(number): recognition failed · try an area" }
        if waitingPages.contains(currentPage) {
            return hasSelection ? "Page \(number): improved text waiting · clear selection to apply"
                : "Page \(number): text recognized · applying when scrolling stops"
        }
        if readyPages.contains(currentPage) { return "Page \(number) ready to select and copy" }
        if openingCache { return "Checking saved text for this PDF…" }
        return "Page \(number): \(running ? "recognizing text…" : "recognition paused")"
    }
    var canApplyText: Bool { hasSelection && !waitingPages.isEmpty }
    var canResume: Bool { !running && !pending.isEmpty && !openingCache && !needsPassword && worker != nil }
    var statusText: String { opening ? "Opening PDF…" : status }

    private var readyMessage: String {
        #if os(macOS)
        return "Ready · double-click a word or drag to select text"
        #else
        return "Ready · tap a word, or hold and drag to select more"
        #endif
    }

    var pageCount: Int { document?.pageCount ?? 0 }

    #if os(macOS)
    func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.pdf]
        panel.allowsMultipleSelection = false
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            Task { @MainActor in self?.open(url) }
        }
    }

    #endif

    func open(_ url: URL) {
        openJob?.cancel()
        // Take the access granted with a drop or an open request before the read moves to another thread.
        let scoped = url.startAccessingSecurityScopedResource()
        openJob = Task {
            await load(url)
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
    }

    /// The current PDF stays usable until the new one has been read successfully.
    func load(_ url: URL) async {
        let request = UUID()
        openRequest = request; opening = true
        defer { if openRequest == request { opening = false } }
        do {
            let loaded = try await DocumentLoader.load(url)
            guard openRequest == request else { return }
            show(loaded, name: url.lastPathComponent)
        } catch let error as DocumentLoader.LoadError {
            guard openRequest == request else { return }
            self.error = error.localizedDescription
        } catch {
            guard openRequest == request else { return }
            self.error = "Could not open PDF: \(error.localizedDescription)"
        }
    }

    private func show(_ loaded: DocumentLoader.Loaded, name: String) {
        saveOCR(now: true)
        job?.cancel(); cacheOpening?.cancel(); regionJob?.cancel(); displayUpdate?.cancel(); composition?.cancel()
        generation = UUID(); documentID = UUID(); regionGeneration = UUID()
        cacheLookup = nil; openingCache = false; cacheAllowed = false; hasUnsavedOCR = false; savedPageCount = 0
        selectingRegion = false; showsRegionResult = false; recognizingRegion = false; regionText = ""
        liveScrolling = false; lastViewportActivity = -Double.infinity
        worker = nil; composer = nil; prepared = nil; composedData = nil; donePages = []
        pending = []; forced = []; failedRebuilds = []; completed = []; activeRequest = nil
        replacements = [:]; composing = []; composedCount = 0; rebuilt = []; composesNow = false
        readyPages = []; waitingPages = []; failedPages = []
        processed = 0; currentPage = 0; running = false
        hasSelection = false; selectionPreview = ""
        search.reset()
        sourceData = loaded.data; document = loaded.document; fileName = name
        // iOS delivers a PDF opened from another app before this one becomes active again.
        if suspended { resumesWhenActive = true }
        password = ""
        needsPassword = loaded.document.isLocked
        if needsPassword { status = "Enter the PDF password to open it" }
        else { startRecognition(password: nil) }
    }

    func unlock() {
        guard let document, document.unlock(withPassword: password) else {
            error = "That password did not unlock the PDF."; return
        }
        needsPassword = false
        startRecognition(password: password)
        password = ""
    }

    private func startRecognition(password: String?) {
        guard let sourceData, let document else { return }
        guard document.allowsCopying else {
            status = "This PDF does not permit copying text."; return
        }
        worker = OCRWorker(data: sourceData, password: password, engine: engine)
        composer = DocumentComposer(base: sourceData, password: password)
        pending = Set(0..<document.pageCount)
        remembersOCR = defaults.object(forKey: "rememberOCR") as? Bool ?? true
        cacheAllowed = remembersOCR && !document.isEncrypted && password == nil && cache != nil
        guard cacheAllowed, let cache else { runQueue(); return }
        openingCache = true
        status = "Checking saved OCR · on this device"
        let token = documentID
        cacheOpening = Task { [weak self] in
            let lookup = await cache.lookup(source: sourceData)
            guard let self, !Task.isCancelled, self.documentID == token else { return }
            self.openingCache = false
            guard self.cacheAllowed else { self.runQueue(); return }
            self.cacheLookup = lookup
            self.useSaved(lookup.entry)
        }
    }

    private func useSaved(_ entry: OCRCache.Entry?) {
        let everyPage = Set(0..<pageCount)
        switch entry {
        case .unchanged:
            useSavedUnchanged(everyPage)
        case .recognized(let data):
            useSaved(data, pages: everyPage)
        case .partial(let data?, let pages):
            useSaved(data, pages: pages.intersection(everyPage))
        case .partial(nil, let pages):
            useSavedUnchanged(pages.intersection(everyPage))
        case nil:
            runQueue()
        }
    }

    /// Nothing was added to these pages, so the PDF on screen already has their text.
    private func useSavedUnchanged(_ pages: Set<Int>) {
        pending.subtract(pages); completed = pages; processed = pages.count; readyPages = pages
        donePages = pages; savedPageCount = pages.count
        if pending.isEmpty { updateIdleStatus() } else { runQueue() }
    }

    private func useSaved(_ data: Data, pages: Set<Int>) {
        guard let saved = PDFDocument(data: data), !saved.isLocked, saved.pageCount == pageCount else {
            runQueue(); return
        }
        composer = DocumentComposer(base: data)
        prepared = PreparedUpdate(document: saved, data: data, pages: pages)
        pending.subtract(pages); completed = pages; processed = pages.count; waitingPages = pages
        composedData = data; donePages = pages; savedPageCount = pages.count
        status = "Saved OCR loaded · applying when the page is idle"
        scheduleDisplayUpdate()
        if !pending.isEmpty { runQueue() }
    }

    func retryPage() {
        guard worker != nil, pageCount > 0, !openingCache else { return }
        // A page that failed the first time still deserves its embedded text; rebuild only on request.
        let retriesFirstPass = failedPages.contains(currentPage) && !failedRebuilds.contains(currentPage)
        if !retriesFirstPass { forced.insert(currentPage) }
        readyPages.remove(currentPage); failedPages.remove(currentPage)
        pending.insert(currentPage)
        if !running { runQueue() }
    }

    func toggleProcessing() {
        if running {
            if let request = activeRequest, request.replace { forced.insert(request.index) }
            activeRequest = nil
            job?.cancel(); generation = UUID(); running = false
            updateIdleStatus()
            composeIfNeeded()
            saveOCR()
        } else if !pending.isEmpty { runQueue() }
    }

    /// Recognition must not run while iOS has the app in the background.
    func suspend() {
        guard !suspended else { return }
        suspended = true
        resumesWhenActive = running || openingCache
        if running { toggleProcessing() }
    }
    func resume() {
        guard suspended else { return }
        suspended = false
        // iOS refuses to write protected files while the device is locked.
        saveOCR()
        if resumesWhenActive, !running, !pending.isEmpty, !openingCache { runQueue() }
    }

    private func runQueue() {
        guard let worker, !suspended else { return }
        running = true
        let token = generation
        job = Task { [weak self] in
            while let self, !Task.isCancelled, self.generation == token, !self.pending.isEmpty {
                // The visible page and then its neighbors get processed first.
                let index = self.pending.min { abs($0 - self.currentPage) < abs($1 - self.currentPage) }!
                let replace = self.forced.remove(index) != nil
                self.activeRequest = (index, replace)
                self.status = "Recognizing page \(index + 1) of \(self.pageCount) · on this device"
                do {
                    let result = try await worker.process(index: index, replace: replace)
                    guard !Task.isCancelled, self.generation == token else { return }
                    if let data = result.pdfData {
                        self.replacements[index] = data
                        if replace { self.rebuilt.insert(index) } else { self.rebuilt.remove(index) }
                        self.waitingPages.insert(index); self.readyPages.remove(index)
                    } else {
                        if !self.waitingPages.contains(index) { self.readyPages.insert(index) }
                        // An earlier result that is not composed yet counts only once it is.
                        if self.replacements[index] == nil, !self.composing.contains(index),
                           self.donePages.insert(index).inserted { self.hasUnsavedOCR = true }
                    }
                    self.failedPages.remove(index); self.failedRebuilds.remove(index)
                } catch {
                    guard !Task.isCancelled, self.generation == token else { return }
                    self.failedPages.insert(index)
                    if replace { self.failedRebuilds.insert(index) }
                }
                // A forced retry requested during this pass must remain queued.
                if !self.forced.contains(index) { self.pending.remove(index) }
                self.completed.insert(index)
                self.processed = self.completed.count
                self.activeRequest = nil
                self.composeIfNeeded()
                self.saveOCR()
            }
            guard let self, !Task.isCancelled, self.generation == token else { return }
            self.running = false
            self.updateIdleStatus()
            self.composeIfNeeded()
            self.saveOCR()
        }
    }

    private func updateIdleStatus() {
        guard worker != nil, !running, !openingCache else { return }
        if !pending.isEmpty { status = "Recognition paused · existing text is still selectable" }
        else if !failedPages.isEmpty { status = "Recognition failed on \(failedPages.count) page(s) · use Recognize Again to retry" }
        else if waitingPages.isEmpty { status = readyMessage }
        else if hasSelection { status = "Improved text is ready · clear your selection to apply it" }
        else { status = "Text recognized · finishing when the page is idle" }
    }

    func selectionChanged() {
        search.selectionChanged(to: pdfView?.currentSelection)
        let text = pdfView?.currentSelection?.string ?? ""
        hasSelection = !text.isEmpty
        selectionPreview = String(text.prefix(80))
        updateIdleStatus()
        if !hasSelection { scheduleDisplayUpdate() }
    }

    func scrollActivity(began: Bool = false, ended: Bool = false) {
        guard !applyingPages else { return }
        if began { liveScrolling = true }
        if ended { liveScrolling = false }
        lastViewportActivity = ProcessInfo.processInfo.systemUptime
        displayUpdate?.cancel()
        if !liveScrolling { scheduleDisplayUpdate() }
    }

    /// Each update rewrites the whole PDF, so long documents use increasingly large batches, up to a limit.
    /// Pages on screen do not wait for a batch to fill.
    private var shouldCompose: Bool {
        if !running || composesNow || replacements.count >= min(maximumBatchSize, max(updateBatchSize, composedCount)) { return true }
        guard pageCount > updateBatchSize, let document else { return false }
        return replacements[currentPage] != nil
            || pdfView?.visiblePages.contains { replacements[document.index(for: $0)] != nil } == true
    }

    private func composeIfNeeded() {
        guard let composer, composing.isEmpty, !replacements.isEmpty, shouldCompose else { return }
        let batch = replacements, token = documentID
        replacements = [:]; composing = Set(batch.keys); composesNow = false
        composition = Task { [weak self] in
            let (output, failed) = await Self.compose(batch, with: composer)
            guard let self, self.documentID == token else { return }
            self.finishComposing(output, failed: failed)
        }
    }

    /// Splits a batch that fails, so that one bad page does not take the others with it.
    private static func compose(_ batch: [Int: Data],
                                with composer: DocumentComposer) async -> (DocumentComposer.Output?, failed: Set<Int>) {
        do { return (try await composer.apply(batch), []) } catch {
            guard batch.count > 1, !Task.isCancelled else { return (nil, Set(batch.keys)) }
            let firstHalf = Set(batch.keys.sorted().prefix(batch.count / 2))
            let first = await compose(batch.filter { firstHalf.contains($0.key) }, with: composer)
            let second = await compose(batch.filter { !firstHalf.contains($0.key) }, with: composer)
            // The composer's results accumulate, so the later one has both halves.
            return (second.0 ?? first.0, first.failed.union(second.failed))
        }
    }

    private func finishComposing(_ output: DocumentComposer.Output?, failed: Set<Int>) {
        let pages = composing.subtracting(failed)
        composing = []
        if let output {
            composedCount += pages.count
            composedData = output.data; donePages.formUnion(pages); hasUnsavedOCR = true
            // An update that has not been shown yet is already part of this one.
            prepared = PreparedUpdate(document: output.document, data: output.data,
                                      pages: pages.union(prepared?.pages ?? []))
        }
        // A newer result for the same page may already be waiting.
        let unavailable = failed.subtracting(replacements.keys)
        failedPages.formUnion(unavailable)
        failedRebuilds.formUnion(unavailable.intersection(rebuilt))
        rebuilt.formIntersection(replacements.keys)
        updateWaitingPages()
        if !failed.isEmpty { updateIdleStatus() }
        scheduleDisplayUpdate()
        composeIfNeeded()
        saveOCR()
    }

    private func updateWaitingPages() {
        waitingPages = composing.union(replacements.keys).union(prepared?.pages ?? [])
    }

    private func scheduleDisplayUpdate() {
        displayUpdate?.cancel()
        guard !liveScrolling, !hasSelection, !selectingRegion, prepared != nil else { return }
        let token = documentID
        let delay = max(0.15, idleDelay - (ProcessInfo.processInfo.systemUptime - lastViewportActivity))
        displayUpdate = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            catch { return }
            guard let self, !Task.isCancelled, self.documentID == token else { return }
            self.showPreparedUpdate()
        }
    }

    private func showPreparedUpdate() {
        guard let document, let view = pdfView, let update = prepared, !liveScrolling, !selectingRegion else { return }
        #if os(iOS)
        if let scroll = view.contentScrollView,
           scroll.isTracking || scroll.isDragging || scroll.isDecelerating || scroll.isZooming {
            scrollActivity()
            return
        }
        #endif
        guard ProcessInfo.processInfo.systemUptime - lastViewportActivity >= idleDelay else { scheduleDisplayUpdate(); return }
        guard view.currentSelection?.string?.isEmpty ?? true else { selectionChanged(); return }
        let page = view.currentPage.map { document.index(for: $0) }.flatMap { $0 == NSNotFound ? nil : $0 } ?? currentPage
        applyingPages = true
        self.document = update.document
        view.replaceDocumentPreservingViewport(with: update.document, currentPage: page)
        applyingPages = false
        view.lockVisibleFormFields()
        search.attach(document: update.document, view: view)
        prepared = nil
        updateWaitingPages()
        readyPages.formUnion(update.pages.subtracting(waitingPages).subtracting(pending))
        updateIdleStatus()
    }

    func visiblePagesChanged() {
        pdfView?.lockVisibleFormFields()
        composeIfNeeded()
    }

    func attach(_ view: PDFView) {
        pdfView = view
        scheduleDisplayUpdate()
    }

    func applyImprovedText() {
        pdfView?.clearSelection()
        search.selectionChanged(to: nil)
        hasSelection = false; selectionPreview = ""
        composesNow = true
        composeIfNeeded()
        scheduleDisplayUpdate()
    }

    /// Saves what is done, on screen or not, so that quitting early or one page that always
    /// fails does not cost the rest. The original PDF is never written.
    private func saveOCR(now: Bool = false) {
        guard hasUnsavedOCR, cacheAllowed, remembersOCR, !donePages.isEmpty,
              let cache, let lookup = cacheLookup else { return }
        // Each save writes the whole PDF: at most about ten per pass, or 25 pages apart.
        if !now, running { guard donePages.count - savedPageCount >= max(25, pageCount / 10) else { return } }
        // Otherwise wait for the last pages, which save again once composed.
        if !now, !running { guard composing.isEmpty, replacements.isEmpty else { return } }
        let entry: OCRCache.Entry = donePages.count < pageCount ? .partial(composedData, pages: donePages)
            : composedData.map(OCRCache.Entry.recognized) ?? .unchanged
        hasUnsavedOCR = false; savedPageCount = donePages.count
        let token = documentID
        cacheWriting?.cancel()
        cacheWriting = Task { [weak self] in
            guard !Task.isCancelled else { return }
            let failure = "Could not save OCR; the PDF is still available."
            do {
                try await cache.store(entry, for: lookup)
                if self?.cacheMessage == failure { self?.cacheMessage = "" }
            } catch {
                guard let self else { return }
                self.cacheMessage = failure
                if self.documentID == token { self.hasUnsavedOCR = true }
            }
        }
    }
    /// Stops recognition and stores every page finished so far, for use when the app quits.
    func finishSaving() async {
        if running { toggleProcessing() }
        // Composing the last pages may outlast the time allowed for quitting.
        saveOCR(now: true)
        while !composing.isEmpty, let composition { await composition.value }
        saveOCR(now: true)
        await cacheWriting?.value
    }
    /// Enforces the saved-text limits even if no PDF is opened.
    func pruneCache() {
        guard let cache else { return }
        Task { await cache.prune() }
    }
    func refreshCacheSize() {
        guard let cache else { return }
        Task { cacheBytes = await cache.size() }
    }
    func setRemembersOCR(_ enabled: Bool) {
        remembersOCR = enabled; defaults.set(enabled, forKey: "rememberOCR")
        if enabled { cacheMessage = "Applies to PDFs you open from now on." } else { clearCachedOCR() }
    }
    func clearCachedOCR() {
        cacheAllowed = false; cacheLookup = nil; cacheWriting?.cancel()
        guard let cache else { return }
        Task {
            do { try await cache.clear(); cacheBytes = 0; cacheMessage = "Saved OCR cleared. The open PDF stays available." }
            catch { cacheMessage = "Could not clear saved OCR: \(error.localizedDescription)" }
        }
    }

    func beginRegionSelection() {
        guard document?.allowsCopying == true else { return }
        selectingRegion = true; displayUpdate?.cancel()
    }
    func cancelRegionSelection() { selectingRegion = false; scheduleDisplayUpdate() }
    func recognizeSelectedArea() {
        guard let view = pdfView, let selection = view.currentSelection,
              let page = selection.pages.first, selection.pages.count == 1 else {
            error = "Select text on one page, or draw an area to recognize."; return
        }
        recognizeRegion(page: page, rect: selection.bounds(for: page).insetBy(dx: -2, dy: -2))
    }
    func recognizeArea(inView rect: CGRect) {
        selectingRegion = false
        defer { scheduleDisplayUpdate() }
        guard let view = pdfView else { return }
        var rect = rect
        #if os(macOS)
        if !view.isFlipped { rect.origin.y = view.bounds.height - rect.maxY }
        #endif
        guard rect.width >= 8, rect.height >= 8,
              let page = view.page(for: CGPoint(x: rect.midX, y: rect.midY), nearest: false),
              view.page(for: CGPoint(x: rect.minX, y: rect.minY), nearest: false) === page,
              view.page(for: CGPoint(x: rect.maxX, y: rect.maxY), nearest: false) === page else {
            error = "Draw an area inside one PDF page."; return
        }
        recognizeRegion(page: page, rect: view.convert(rect, to: page))
    }
    private func recognizeRegion(page: PDFPage, rect: CGRect) {
        guard document?.allowsCopying == true, let copy = page.copy() as? PDFPage else { return }
        let standalone = PDFDocument(); standalone.insert(copy, at: 0)
        guard let data = standalone.dataRepresentation() else { return }
        regionJob?.cancel(); regionGeneration = UUID()
        let token = regionGeneration
        showsRegionResult = true; recognizingRegion = true; regionText = ""; regionMessage = ""
        regionJob = Task { [weak self, regionWorker] in
            do {
                let text = try await regionWorker.recognize(data: data, region: rect)
                guard let self, !Task.isCancelled, self.regionGeneration == token else { return }
                self.regionText = text; self.recognizingRegion = false
                self.regionMessage = text.isEmpty ? "No text found. Try a slightly larger area." : "Select text below, or tap a word to copy it."
            } catch {
                guard let self, !Task.isCancelled, self.regionGeneration == token else { return }
                self.recognizingRegion = false; self.regionMessage = "Recognition failed. Try another area."
            }
        }
    }
    func dismissRegionResult() { regionJob?.cancel(); regionGeneration = UUID(); recognizingRegion = false; showsRegionResult = false }
    func copyText(_ text: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        #else
        UIPasteboard.general.string = text
        #endif
    }

    /// PDFView leaves opening links to this method; see `ExternalLinkPolicy`.
    func openLink(_ url: URL) {
        guard ExternalLinkPolicy.allows(url) else {
            error = "This PDF links to an address PDFCopy does not open: \(url.absoluteString.prefix(200))"; return
        }
        #if os(macOS)
        NSWorkspace.shared.open(url)
        #else
        UIApplication.shared.open(url)
        #endif
    }

    func showSearch() { showsSearch = true; search.focusRequest = UUID() }

    func copySelection() {
        #if os(macOS)
        pdfView?.copy(nil)
        #else
        guard document?.allowsCopying == true, let text = pdfView?.currentSelection?.string else { return }
        UIPasteboard.general.string = text
        #endif
    }
    func movePage(_ delta: Int) {
        guard let page = document?.page(at: max(0, min(pageCount - 1, currentPage + delta))) else { return }
        pdfView?.go(to: page)
    }
}
