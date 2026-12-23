import Foundation
import PDFKit

/// Builds display documents away from the main thread. Each result is a separate document, so
/// the one on screen is never mutated: its accessibility tree retains page references.
public actor DocumentComposer {
    /// The document is newly created for the caller; the composer keeps only the bytes.
    public struct Output: @unchecked Sendable {
        public let document: PDFDocument
        public let data: Data
    }
    private var base: Data
    private let password: String?

    public init(base: Data, password: String? = nil) {
        self.base = base; self.password = password
    }

    /// Swaps in recognized pages, keeping everything else in the PDF: annotations, form values,
    /// bookmarks, and links. Later calls build on the result; a failed call changes nothing.
    public func apply(_ recognized: [Int: Data]) throws -> Output {
        try autoreleasepool {
            let staging = try open(base)
            // A PDFPage does not keep its document alive.
            let sources = recognized.compactMapValues { PDFDocument(data: $0) }
            guard sources.count == recognized.count else { throw RecognitionError.writingFailed }
            let destinations = Self.destinations(in: staging, pages: Set(recognized.keys))
            for (index, source) in sources {
                guard let old = staging.page(at: index), let new = source.page(at: 0)?.copy() as? PDFPage
                else { throw RecognitionError.writingFailed }
                staging.removePage(at: index)
                staging.insert(new, at: index)
                Self.moveAnnotations(from: old, to: new)
            }
            for destination in destinations {
                guard let page = staging.page(at: destination.index) else { continue }
                let updated = PDFDestination(page: page, at: destination.point)
                updated.zoom = destination.zoom
                destination.assign(updated)
            }
            guard let data = staging.dataRepresentation() else { throw RecognitionError.writingFailed }
            let composed = try open(data)
            guard composed.pageCount == staging.pageCount else { throw RecognitionError.writingFailed }
            withExtendedLifetime(sources) {}
            base = data
            return Output(document: composed, data: data)
        }
    }

    private func open(_ data: Data) throws -> PDFDocument {
        guard let document = PDFDocument(data: data) else { throw RecognitionError.writingFailed }
        if document.isLocked {
            guard let password, document.unlock(withPassword: password) else { throw RecognitionError.writingFailed }
        }
        return document
    }

    private static func moveAnnotations(from old: PDFPage, to new: PDFPage) {
        let annotations = old.annotations
        let popups = annotations.filter { $0.type == "Popup" }
        let owners = annotations.compactMap { annotation in annotation.popup.map { (annotation, $0) } }
        annotations.forEach(old.removeAnnotation)
        for annotation in annotations where annotation.type != "Popup" { new.addAnnotation(annotation) }
        // PDFKit gives a comment a pop-up when it is added. Keep exactly the original ones.
        for popup in new.annotations where popup.type == "Popup" { new.removeAnnotation(popup) }
        popups.forEach(new.addAnnotation)
        for (annotation, popup) in owners where annotation.popup !== popup { annotation.popup = popup }
    }

    private struct Destination {
        let index: Int
        let point: CGPoint
        let zoom: CGFloat
        let assign: (PDFDestination) -> Void
    }

    /// Links refer to page objects, so those that lead to a replaced page must be pointed at the new one.
    private static func destinations(in document: PDFDocument, pages: Set<Int>) -> [Destination] {
        var found: [Destination] = []
        func add(_ destination: PDFDestination?, _ assign: @escaping (PDFDestination) -> Void) {
            guard let destination, let page = destination.page else { return }
            let index = document.index(for: page)
            guard pages.contains(index) else { return }
            found.append(Destination(index: index, point: destination.point, zoom: destination.zoom, assign: assign))
        }
        for index in 0..<document.pageCount {
            for annotation in document.page(at: index)?.annotations ?? [] {
                if let action = annotation.action as? PDFActionGoTo {
                    add(action.destination) { annotation.action = PDFActionGoTo(destination: $0) }
                } else if annotation.type == "Link" {
                    add(annotation.destination) { annotation.destination = $0 }
                }
            }
        }
        // A malformed outline can repeat entries without end, so limit the total as well as the depth.
        var remaining = 200_000
        func visit(_ outline: PDFOutline, depth: Int) {
            guard depth < 64, remaining > 0 else { return }
            remaining -= 1
            if let action = outline.action as? PDFActionGoTo {
                add(action.destination) { outline.action = PDFActionGoTo(destination: $0) }
            } else {
                add(outline.destination) { outline.destination = $0 }
            }
            for index in 0..<outline.numberOfChildren where remaining > 0 {
                if let child = outline.child(at: index) { visit(child, depth: depth + 1) }
            }
        }
        if let root = document.outlineRoot { visit(root, depth: 0) }
        return found
    }
}
