import CoreGraphics
import Foundation
import ImageIO
import PDFKit
import UniformTypeIdentifiers

/// Rasterizes a page for recognition. Regions are in the page's displayed coordinates:
/// cropped, rotated upright, and with a bottom-left origin at zero.
enum PageRenderer {
    /// Extremely long, thin pages would otherwise satisfy the pixel budget with an unusable width.
    private static let maxDimension: CGFloat = 16_384

    static func render(_ page: PDFPage, region: CGRect, transform: CGAffineTransform, minimumScale: CGFloat,
                       pixelBudget: CGFloat, includesAnnotations: Bool) throws -> CGImage {
        guard let ref = page.pageRef, region.width > 0, region.height > 0,
              region.width.isFinite, region.height.isFinite else { throw RecognitionError.invalidPage }
        let longest = max(region.width, region.height)
        let scale = min(max(minimumScale, 1600 / longest),
                        sqrt(pixelBudget / region.width / region.height), maxDimension / longest)
        let width = max(1, Int(ceil(region.width * scale))), height = max(1, Int(ceil(region.height * scale)))
        guard let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw RecognitionError.renderingFailed }
        bitmap.setFillColor(CGColor(gray: 1, alpha: 1))
        bitmap.fill(CGRect(x: 0, y: 0, width: width, height: height))
        bitmap.scaleBy(x: CGFloat(width) / region.width, y: CGFloat(height) / region.height)
        bitmap.translateBy(x: -region.minX, y: -region.minY)
        if includesAnnotations {
            // PDFKit applies its own crop and rotation. They differ from Core Graphics' when a
            // crop box extends past the page, so replace them with the shared transform.
            bitmap.concatenate(page.transform(for: .cropBox).inverted().concatenating(transform))
            page.draw(with: .cropBox, to: bitmap)
        } else {
            bitmap.concatenate(transform)
            bitmap.drawPDFPage(ref)
        }
        guard let image = bitmap.makeImage() else { throw RecognitionError.renderingFailed }
        return image
    }

    /// A JPEG-backed image is embedded in a PDF as is. An uncompressed 16-megapixel page
    /// background can otherwise add tens of megabytes per page.
    static func compressed(_ image: CGImage) -> CGImage {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return image }
        CGImageDestinationAddImage(destination, image,
            [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(destination), let provider = CGDataProvider(data: data),
              let jpeg = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true,
                                 intent: .defaultIntent) else { return image }
        return jpeg
    }
}

extension PDFPage {
    /// Form values, stamps, and typed notes are visible on the page but absent from its content stream.
    var visibleAnnotations: [PDFAnnotation] {
        annotations.filter { annotation in
            annotation.shouldDisplay && !["Link", "Popup", "Text"].contains(annotation.type ?? "")
        }
    }
}
