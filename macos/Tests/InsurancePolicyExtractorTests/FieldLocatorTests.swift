import XCTest
@testable import InsurancePolicyExtractor

final class FieldLocatorTests: XCTestCase {
    func testNormToken() {
        XCTAssertEqual(FieldLocator.normToken("Policy No.: 123-ABC"), "policyno123abc")
        XCTAssertEqual(FieldLocator.normToken("₹ 15,200.00"), "1520000")
        XCTAssertEqual(FieldLocator.normToken(""), "")
    }

    func testLocateFieldInPageWords() {
        let words = [
            PDFWordItem(text: "Insured:", page: 0, x0: 50, top: 100, x1: 95, bottom: 115),
            PDFWordItem(text: "John", page: 0, x0: 100, top: 100, x1: 130, bottom: 115),
            PDFWordItem(text: "Doe", page: 0, x0: 135, top: 100, x1: 160, bottom: 115),
            PDFWordItem(text: "Policy:", page: 0, x0: 50, top: 130, x1: 95, bottom: 145),
            PDFWordItem(text: "POL999", page: 0, x0: 100, top: 130, x1: 150, bottom: 145)
        ]

        let fields = [
            "Party Name": "John Doe",
            "Policy No.": "POL999"
        ]

        let locations = FieldLocator.locate(fields: fields, pagesWords: [words])

        XCTAssertNotNil(locations["Party Name"])
        if let loc = locations["Party Name"] {
            XCTAssertEqual(loc.page, 0)
            XCTAssertEqual(loc.bbox[0], 100) // min X0
            XCTAssertEqual(loc.bbox[1], 100) // min Top
            XCTAssertEqual(loc.bbox[2], 160) // max X1
            XCTAssertEqual(loc.bbox[3], 115) // max Bottom
        }

        XCTAssertNotNil(locations["Policy No."])
        if let loc = locations["Policy No."] {
            XCTAssertEqual(loc.page, 0)
            XCTAssertEqual(loc.bbox[0], 100)
            XCTAssertEqual(loc.bbox[2], 150)
        }
    }
}
