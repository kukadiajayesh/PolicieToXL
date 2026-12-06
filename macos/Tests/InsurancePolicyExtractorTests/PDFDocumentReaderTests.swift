import XCTest
import PDFKit
@testable import InsurancePolicyExtractor

final class PDFDocumentReaderTests: XCTestCase {
    func testIsTextPoor() {
        XCTAssertTrue(PDFDocumentReader.isTextPoor(""))
        XCTAssertTrue(PDFDocumentReader.isTextPoor("   \n\t  "))
        XCTAssertTrue(PDFDocumentReader.isTextPoor("Too short text."))

        let longText = String(repeating: "Sample text content for insurance policy. ", count: 10)
        XCTAssertFalse(PDFDocumentReader.isTextPoor(longText))
    }

    func testReadSamplePdfIfAvailable() {
        let samplePaths = [
            "../PDFs/Insurance/815089609_1.pdf",
            "PDFs/Insurance/815089609_1.pdf"
        ]
        var foundUrl: URL?
        for path in samplePaths {
            let u = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: u.path) {
                foundUrl = u
                break
            }
        }

        guard let url = foundUrl else { return }

        let result = PDFDocumentReader.read(from: url, wantWords: true)
        XCTAssertFalse(result.text.isEmpty)
        XCTAssertEqual(result.pageCount, 12)
        XCTAssertFalse(result.isTextPoor)
        XCTAssertEqual(result.words.count, 12)
        XCTAssertGreaterThan(result.words[0].count, 50)

        // Validate word bounding box coordinate ranges
        if let firstWord = result.words[0].first {
            XCTAssertFalse(firstWord.text.isEmpty)
            XCTAssertGreaterThan(firstWord.x1, firstWord.x0)
            XCTAssertGreaterThan(firstWord.bottom, firstWord.top)
        }
    }

    func testRenderPagesToJpeg() {
        let samplePaths = [
            "../PDFs/Insurance/815089609_1.pdf",
            "PDFs/Insurance/815089609_1.pdf"
        ]
        var foundUrl: URL?
        for path in samplePaths {
            let u = URL(fileURLWithPath: path)
            if FileManager.default.fileExists(atPath: u.path) {
                foundUrl = u
                break
            }
        }

        guard let url = foundUrl else { return }

        let images = PDFDocumentReader.renderPagesToJpeg(from: url, maxPages: 1)
        XCTAssertEqual(images.count, 1)
        XCTAssertGreaterThan(images[0].count, 1000)
    }
}
