import SwiftUI
import PDFKit

public struct PDFKitRepresentable: NSViewRepresentable {
    public let url: URL
    public let highlightLocation: FieldLocation?

    public init(url: URL, highlightLocation: FieldLocation? = nil) {
        self.url = url
        self.highlightLocation = highlightLocation
    }

    public func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.backgroundColor = .windowBackgroundColor
        return pdfView
    }

    public func updateNSView(_ pdfView: PDFView, context: Context) {
        if pdfView.document?.documentURL != url {
            pdfView.document = PDFDocument(url: url)
        }

        guard let doc = pdfView.document, let loc = highlightLocation else { return }

        if loc.page < doc.pageCount, let page = doc.page(at: loc.page) {
            pdfView.go(to: page)

            // Convert coordinates and highlight
            let pageBounds = page.bounds(for: .mediaBox)
            let pageHeight = pageBounds.height

            if loc.bbox.count >= 4 {
                let x0 = CGFloat(loc.bbox[0])
                let top = CGFloat(loc.bbox[1])
                let x1 = CGFloat(loc.bbox[2])
                let bottom = CGFloat(loc.bbox[3])

                let width = max(4, x1 - x0)
                let height = max(4, bottom - top)
                let y = pageHeight - bottom

                let rect = CGRect(x: x0, y: y, width: width, height: height)

                // Clear previous temporary annotations
                for annot in page.annotations {
                    if annot.contents == "PDFXL_HIGHLIGHT" {
                        page.removeAnnotation(annot)
                    }
                }

                let highlight = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
                highlight.color = NSColor.systemYellow.withAlphaComponent(0.4)
                highlight.contents = "PDFXL_HIGHLIGHT"
                page.addAnnotation(highlight)
                pdfView.go(to: rect, on: page)
            }
        }
    }
}
