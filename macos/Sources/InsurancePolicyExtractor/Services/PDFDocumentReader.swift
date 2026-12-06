import Foundation
import PDFKit
import AppKit

public struct PDFWordItem: Sendable {
    public let text: String
    public let page: Int
    public let x0: Double
    public let top: Double
    public let x1: Double
    public let bottom: Double

    public init(text: String, page: Int, x0: Double, top: Double, x1: Double, bottom: Double) {
        self.text = text
        self.page = page
        self.x0 = x0
        self.top = top
        self.x1 = x1
        self.bottom = bottom
    }
}

public struct PDFReadResult: Sendable {
    public let text: String
    public let words: [[PDFWordItem]]
    public let isTextPoor: Bool
    public let pageCount: Int

    public init(text: String, words: [[PDFWordItem]], isTextPoor: Bool, pageCount: Int) {
        self.text = text
        self.words = words
        self.isTextPoor = isTextPoor
        self.pageCount = pageCount
    }
}

public enum PDFDocumentReader {
    public static let poorTextThreshold = 200

    public static func isTextPoor(_ text: String) -> Bool {
        return text.trimmingCharacters(in: .whitespacesAndNewlines).count < poorTextThreshold
    }

    /// Reads text and word bounding boxes from a PDF file.
    public static func read(from url: URL, wantWords: Bool = true) -> PDFReadResult {
        guard let document = PDFDocument(url: url) else {
            return PDFReadResult(text: "", words: [], isTextPoor: true, pageCount: 0)
        }

        var fullText = ""
        var pagesWords: [[PDFWordItem]] = []
        let count = document.pageCount

        for pageIndex in 0..<count {
            guard let page = document.page(at: pageIndex) else { continue }
            let pageString = page.string ?? ""
            fullText += pageString + "\n"

            if wantWords {
                var words: [PDFWordItem] = []
                let pageBounds = page.bounds(for: .mediaBox)
                let pageHeight = Double(pageBounds.height)

                let nsText = pageString as NSString
                if nsText.length > 0 {
                    if let regex = try? NSRegularExpression(pattern: "\\S+") {
                        let matches = regex.matches(in: pageString, range: NSRange(location: 0, length: nsText.length))
                        for match in matches {
                            let word = nsText.substring(with: match.range)
                            if let wordSelection = page.selection(for: match.range) {
                                let rect = wordSelection.bounds(for: page)
                                if rect.width > 0 && rect.height > 0 {
                                    let x0 = Double(rect.origin.x)
                                    let x1 = x0 + Double(rect.width)
                                    let bottom = pageHeight - Double(rect.origin.y)
                                    let top = bottom - Double(rect.height)
                                    words.append(PDFWordItem(text: word, page: pageIndex, x0: x0, top: top, x1: x1, bottom: bottom))
                                }
                            }
                        }
                    }
                }
                pagesWords.append(words)
            }
        }

        let poor = isTextPoor(fullText)
        return PDFReadResult(text: fullText, words: pagesWords, isTextPoor: poor, pageCount: count)
    }

    /// Renders the first `maxPages` of a PDF document to JPEG image data for Gemini vision input.
    public static func renderPagesToJpeg(from url: URL, maxPages: Int = 2, maxDimension: CGFloat = 1600) -> [Data] {
        guard let document = PDFDocument(url: url) else { return [] }
        var images: [Data] = []
        let limit = min(document.pageCount, maxPages)

        for i in 0..<limit {
            guard let page = document.page(at: i) else { continue }
            let pageRect = page.bounds(for: .mediaBox)
            guard pageRect.width > 0, pageRect.height > 0 else { continue }

            let scale = min(maxDimension / pageRect.width, maxDimension / pageRect.height, 2.0)
            let pixelWidth = Int(pageRect.width * scale)
            let pixelHeight = Int(pageRect.height * scale)

            guard let bitmapRep = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
            ) else { continue }

            NSGraphicsContext.saveGraphicsState()
            if let context = NSGraphicsContext(bitmapImageRep: bitmapRep) {
                NSGraphicsContext.current = context
                context.cgContext.setFillColor(NSColor.white.cgColor)
                context.cgContext.fill(CGRect(x: 0, y: 0, width: CGFloat(pixelWidth), height: CGFloat(pixelHeight)))
                context.cgContext.scaleBy(x: scale, y: scale)
                page.draw(with: .mediaBox, to: context.cgContext)
            }
            NSGraphicsContext.restoreGraphicsState()

            if let jpegData = bitmapRep.representation(using: .jpeg, properties: [.compressionFactor: 0.85]) {
                images.append(jpegData)
            }
        }

        return images
    }
}
