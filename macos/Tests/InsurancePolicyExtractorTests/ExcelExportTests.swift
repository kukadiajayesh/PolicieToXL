import XCTest
@testable import InsurancePolicyExtractor

final class ExcelExportTests: XCTestCase {
    func testEscapeCsvValue() {
        XCTAssertEqual(ExcelExportService.escapeCsvValue("SimpleText"), "SimpleText")
        XCTAssertEqual(ExcelExportService.escapeCsvValue("Hello, World"), "\"Hello, World\"")
        XCTAssertEqual(ExcelExportService.escapeCsvValue("Say \"Hello\""), "\"Say \"\"Hello\"\"\"")
        XCTAssertEqual(ExcelExportService.escapeCsvValue("Line1\nLine2"), "\"Line1\nLine2\"")
    }

    func testGenerateCsv() {
        let row1 = ExtractedRow(
            sourceFile: "policy1.pdf",
            sourcePath: "/path/to/policy1.pdf",
            documentType: "Insurance",
            values: [
                "Party Name": "Alice Smith",
                "Policy No.": "P12345",
                "Premium": "12000"
            ]
        )

        let columns = ["Party Name", "Policy No.", "Premium", "Source File"]
        let csv = ExcelExportService.generateCsv(rows: [row1], columns: columns)

        XCTAssertTrue(csv.contains("Party Name,Policy No.,Premium,Source File"))
        XCTAssertTrue(csv.contains("Alice Smith,P12345,12000,policy1.pdf"))
    }

    func testColumnOrderApplication() {
        let base = ["Party Name", "Insurance Company", "Policy No.", "Source File"]
        let custom = ["Policy No.", "Party Name"]

        let reordered = DocumentFields.applyOrder(baseColumns: base, saved: custom)
        XCTAssertEqual(reordered, ["Policy No.", "Party Name", "Insurance Company", "Source File"])
    }
}
