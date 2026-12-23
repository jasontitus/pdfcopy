#if os(macOS)
import AppKit
#else
import UIKit
#endif
import PDFKit
import QuartzCore

extension PDFView {
    #if os(iOS)
    var contentScrollView: UIScrollView? {
        var ancestor = documentView?.superview
        while let current = ancestor, current !== self {
            if let scroll = current as? UIScrollView { return scroll }
            ancestor = current.superview
        }
        return nil
    }
    #endif

    /// PDFCopy cannot save edits, and an OCR refresh would silently drop them.
    func lockVisibleFormFields() {
        for page in visiblePages {
            for annotation in page.annotations where annotation.type == "Widget" && !annotation.isReadOnly
                // Push buttons hold no value and can be navigation.
                && !(annotation.widgetFieldType == .button && annotation.widgetControlType == .pushButtonControl) {
                annotation.isReadOnly = true
            }
        }
    }

    /// Presents a refreshed copy of the current document with its scale, scroll position,
    /// and focus restored in a single screen update.
    func replaceDocumentPreservingViewport(with refreshed: PDFDocument, currentPage: Int) {
        let point = currentDestination?.point ?? .zero
        let scale = scaleFactor
        // Assigning a scale turns automatic fitting off, which would stop following window resizes.
        let fits = autoScales && abs(scale - scaleFactorForSizeToFit) < 0.01
        func restoreScale() { if fits { autoScales = true } else { scaleFactor = scale } }
        func goToPage() {
            if let page = refreshed.page(at: min(currentPage, refreshed.pageCount - 1)) {
                go(to: PDFDestination(page: page, at: point))
            }
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        #if os(macOS)
        let responder = window?.firstResponder
        let origin = documentView?.enclosingScrollView?.contentView.bounds.origin
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            context.allowsImplicitAnimation = false
            document = refreshed
            restoreScale()
            layoutDocumentView()
            if let origin, let scroll = documentView?.enclosingScrollView {
                scroll.contentView.scroll(to: origin)
                scroll.reflectScrolledClipView(scroll.contentView)
            } else { goToPage() }
            layoutSubtreeIfNeeded()
            displayIfNeeded()
            if let responder { window?.makeFirstResponder(responder) }
        }
        #else
        let origin = contentScrollView?.contentOffset
        UIView.performWithoutAnimation {
            document = refreshed
            restoreScale()
            layoutDocumentView()
            layoutIfNeeded()
            if let origin, let scroll = contentScrollView {
                scroll.setContentOffset(origin, animated: false)
            } else { goToPage() }
        }
        #endif
        CATransaction.commit()
    }
}
