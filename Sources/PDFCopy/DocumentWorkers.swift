import Foundation
import PDFKit
import PDFCopyCore

/// Reads PDFs away from the main thread. A Files provider may have to download one first.
enum DocumentLoader {
    /// Newly created for the caller and not used again by the loader.
    struct Loaded: @unchecked Sendable {
        let document: PDFDocument
        let data: Data
    }
    enum LoadError: LocalizedError {
        case unreadable
        var errorDescription: String? { "This file is not a readable PDF." }
    }

    static func load(_ url: URL) async throws -> Loaded {
        // A coordinated read can block for a whole download, so keep it off the cooperative pool.
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(with: Result { try read(url) })
            }
        }
    }

    private static func read(_ url: URL) throws -> Loaded {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var contents: Result<Data, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordinationError) { readable in
            contents = Result { try Data(contentsOf: readable) }
        }
        if let coordinationError { throw coordinationError }
        guard let data = try contents?.get(), let document = PDFDocument(data: data),
              document.isLocked || document.pageCount > 0 else { throw LoadError.unreadable }
        #if os(iOS)
        discardInboxCopy(url)
        #endif
        return Loaded(document: document, data: data)
    }

    #if os(iOS)
    /// "Copy to PDFCopy" leaves a duplicate in Documents/Inbox that the user never asked to keep.
    /// Files opened in place, or placed in PDFCopy's folder by the user, are not touched.
    private static func discardInboxCopy(_ url: URL) {
        guard let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let inbox = documents.appendingPathComponent("Inbox").resolvingSymlinksInPath().path
        guard url.resolvingSymlinksInPath().deletingLastPathComponent().path == inbox else { return }
        try? FileManager.default.removeItem(at: url)
    }
    #endif
}

actor OCRWorker {
    private let document: PDFDocument?
    private let engine: any TextRecognizer
    init(data: Data, password: String?, engine: any TextRecognizer) {
        self.engine = engine
        document = PDFDocument(data: data)
        if let password { _ = document?.unlock(withPassword: password) }
    }
    func process(index: Int, replace: Bool) throws -> PageRecognitionResult {
        try Task.checkCancellation()
        // Release each page's rendering and Vision buffers before starting the next one.
        return try autoreleasepool {
            guard let page = document?.page(at: index) else { throw RecognitionError.invalidPage }
            return try PageRecognizer.process(page, replaceExistingText: replace, engine: engine)
        }
    }
}

actor RegionWorker {
    func recognize(data: Data, region: CGRect) throws -> String {
        try autoreleasepool {
            guard let doc = PDFDocument(data: data), let page = doc.page(at: 0) else { throw RecognitionError.invalidPage }
            return try RegionRecognizer.text(from: RegionRecognizer.recognize(page, region: region))
        }
    }
}

/// A PDF is untrusted input, and its links can name any URL scheme that an installed app handles.
enum ExternalLinkPolicy {
    static func allows(_ url: URL) -> Bool {
        ["http", "https", "mailto", "tel"].contains(url.scheme?.lowercased() ?? "")
    }
}
