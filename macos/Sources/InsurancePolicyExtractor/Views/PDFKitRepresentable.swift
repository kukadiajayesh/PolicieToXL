import SwiftUI
import PDFKit

@MainActor
public final class PDFViewerController: ObservableObject {
    public weak var pdfView: PDFView?
    @Published public var currentPage: Int = 1
    @Published public var pageCount: Int = 0
    @Published public var scalePercent: Int = 100

    public init() {}

    /// Publishes only values that changed, so a sync never invalidates the view for nothing.
    public func syncState() {
        guard let pdfView, let doc = pdfView.document else {
            if currentPage != 1 { currentPage = 1 }
            if pageCount != 0 { pageCount = 0 }
            return
        }
        if pageCount != doc.pageCount { pageCount = doc.pageCount }
        if let page = pdfView.currentPage {
            let index = doc.index(for: page) + 1
            if currentPage != index { currentPage = index }
        }
        let scale = Int((pdfView.scaleFactor * 100).rounded())
        if scalePercent != scale { scalePercent = scale }
    }

    public func zoomIn() {
        pdfView?.zoomIn(nil)
        syncState()
    }

    public func zoomOut() {
        pdfView?.zoomOut(nil)
        syncState()
    }

    public func fitToWidth() {
        guard let pdfView else { return }
        pdfView.autoScales = true
        syncState()
    }

    public func actualSize() {
        guard let pdfView else { return }
        pdfView.autoScales = false
        pdfView.scaleFactor = 1.0
        syncState()
    }

    public func previousPage() {
        guard let pdfView, pdfView.canGoToPreviousPage else { return }
        pdfView.goToPreviousPage(nil)
        syncState()
    }

    public func nextPage() {
        guard let pdfView, pdfView.canGoToNextPage else { return }
        pdfView.goToNextPage(nil)
        syncState()
    }
}

public struct PDFKitRepresentable: NSViewRepresentable {
    public let url: URL
    public let highlightLocation: FieldLocation?
    @ObservedObject public var controller: PDFViewerController

    public init(url: URL, highlightLocation: FieldLocation? = nil, controller: PDFViewerController) {
        self.url = url
        self.highlightLocation = highlightLocation
        self.controller = controller
    }

    public func makeCoordinator() -> Coordinator {
        Coordinator(controller: controller)
    }

    public func makeNSView(context: Context) -> PDFView {
        let pdfView = PDFView()
        pdfView.autoScales = true
        pdfView.displayMode = .singlePageContinuous
        pdfView.displayDirection = .vertical
        pdfView.backgroundColor = .windowBackgroundColor

        controller.pdfView = pdfView
        context.coordinator.attach(to: pdfView)
        return pdfView
    }

    public func updateNSView(_ pdfView: PDFView, context: Context) {
        controller.pdfView = pdfView

        let coordinator = context.coordinator
        let documentChanged = pdfView.document?.documentURL != url
        if documentChanged {
            pdfView.document = PDFDocument(url: url)
            pdfView.autoScales = true
        }

        // updateNSView runs on every SwiftUI update (typing in a field, page/zoom changes).
        // Only touch highlights and scroll position when the document or highlighted field
        // actually changed; otherwise the user could never scroll away from the highlight.
        guard documentChanged || coordinator.appliedLocation != highlightLocation else { return }
        coordinator.appliedLocation = highlightLocation
        defer {
            DispatchQueue.main.async { [controller] in controller.syncState() }
        }

        guard let doc = pdfView.document else { return }

        // Clear previous temporary highlights across ALL pages so stale highlights never linger
        for pageIndex in 0..<doc.pageCount {
            if let p = doc.page(at: pageIndex) {
                for annot in p.annotations where annot.contents == "PDFXL_HIGHLIGHT" {
                    p.removeAnnotation(annot)
                }
            }
        }

        guard let loc = highlightLocation else { return }

        if loc.page >= 0 && loc.page < doc.pageCount, let page = doc.page(at: loc.page) {
            pdfView.go(to: page)

            let pageBounds = page.bounds(for: .mediaBox)
            let pageHeight = pageBounds.height

            if loc.bbox.count >= 4 {
                let x0 = CGFloat(loc.bbox[0])
                let top = CGFloat(loc.bbox[1])
                let x1 = CGFloat(loc.bbox[2])
                let bottom = CGFloat(loc.bbox[3])

                let width = max(6, x1 - x0)
                let height = max(6, bottom - top)
                let y = pageHeight - bottom

                let rect = CGRect(x: x0 - 2, y: y - 2, width: width + 4, height: height + 4)

                let highlight = PDFAnnotation(bounds: rect, forType: .highlight, withProperties: nil)
                highlight.color = NSColor.systemYellow.withAlphaComponent(0.45)
                highlight.contents = "PDFXL_HIGHLIGHT"
                page.addAnnotation(highlight)

                let paddedRect = rect.insetBy(dx: -40, dy: -60)
                pdfView.go(to: paddedRect, on: page)
            }
        }
    }

    public final class Coordinator: NSObject {
        private let controller: PDFViewerController
        private var observers: [NSObjectProtocol] = []
        /// The highlight last drawn, so updates that don't change it leave the view alone.
        var appliedLocation: FieldLocation?

        init(controller: PDFViewerController) {
            self.controller = controller
        }

        func attach(to pdfView: PDFView) {
            let center = NotificationCenter.default
            let pageObs = center.addObserver(
                forName: .PDFViewPageChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.controller.syncState()
                }
            }
            let scaleObs = center.addObserver(
                forName: .PDFViewScaleChanged,
                object: pdfView,
                queue: .main
            ) { [weak self] _ in
                Task { @MainActor in
                    self?.controller.syncState()
                }
            }
            observers = [pageObs, scaleObs]
        }

        deinit {
            for obs in observers {
                NotificationCenter.default.removeObserver(obs)
            }
        }
    }
}
