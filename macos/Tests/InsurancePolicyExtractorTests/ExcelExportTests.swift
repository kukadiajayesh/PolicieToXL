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

    func testXlsxRoundTripKeepsExistingRows() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("rt_\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }

        let first = ExtractedRow(sourceFile: "a & b.pdf", sourcePath: "", documentType: DocumentFields.insurance,
                                 values: ["Party Name": "Alice <A>", "Premium": "12000"])
        try ExcelExportService.export(rows: [first], to: url)

        // What the folder watcher does: read back, append, rewrite.
        let second = ExtractedRow(sourceFile: "fit.pdf", sourcePath: "", documentType: DocumentFields.vehicleFitness,
                                  values: [:])
        let existing = try ExcelExportService.readXlsxRows(from: url)
        try ExcelExportService.export(rows: existing + [second], to: url)

        let rows = try ExcelExportService.readXlsxRows(from: url)
        XCTAssertEqual(Set(rows.map(\.sourceFile)), ["a & b.pdf", "fit.pdf"])
        let alice = try XCTUnwrap(rows.first { $0.sourceFile == "a & b.pdf" })
        XCTAssertEqual(alice.documentType, DocumentFields.insurance)
        XCTAssertEqual(alice["Party Name"], "Alice <A>")
        XCTAssertEqual(alice["Premium"], "12000")
        XCTAssertEqual(rows.first { $0.sourceFile == "fit.pdf" }?.documentType, DocumentFields.vehicleFitness)
    }

    func testReadMissingWorkbookIsEmpty() throws {
        let url = URL(fileURLWithPath: "/nonexistent/\(UUID().uuidString).xlsx")
        XCTAssertEqual(try ExcelExportService.readXlsxRows(from: url).count, 0)
    }

    /// Builds a workbook laid out the way Excel saves one: shared strings, rich-text runs, absolute targets.
    private func makeExcelStyleWorkbook(sheetNames: [String]) throws -> URL {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("xl_\(UUID().uuidString)")
        defer { try? fm.removeItem(at: dir) }
        try fm.createDirectory(at: dir.appendingPathComponent("xl/_rels"), withIntermediateDirectories: true)
        try fm.createDirectory(at: dir.appendingPathComponent("xl/worksheets"), withIntermediateDirectories: true)
        let ns = "http://schemas.openxmlformats.org/spreadsheetml/2006/main"
        let sheets = sheetNames.enumerated().map { "<sheet name=\"\($1)\" sheetId=\"\($0 + 1)\" r:id=\"rId\($0 + 1)\"/>" }.joined()
        try "<workbook xmlns=\"\(ns)\" xmlns:r=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships\"><sheets>\(sheets)</sheets></workbook>"
            .write(to: dir.appendingPathComponent("xl/workbook.xml"), atomically: true, encoding: .utf8)
        var rels = sheetNames.indices.map { "<Relationship Id=\"rId\($0 + 1)\" Type=\"x/worksheet\" Target=\"/xl/worksheets/sheet\($0 + 1).xml\"/>" }.joined()
        rels += "<Relationship Id=\"rS\" Type=\"http://x/relationships/sharedStrings\" Target=\"sharedStrings.xml\"/>"
        try "<Relationships>\(rels)</Relationships>".write(to: dir.appendingPathComponent("xl/_rels/workbook.xml.rels"), atomically: true, encoding: .utf8)
        try "<sst xmlns=\"\(ns)\"><si><t>Party Name</t></si><si><t>Source File</t></si><si><r><t>Bob </t></r><r><t>Jones</t></r></si><si><t>x.pdf</t></si></sst>"
            .write(to: dir.appendingPathComponent("xl/sharedStrings.xml"), atomically: true, encoding: .utf8)
        let sheet = "<worksheet xmlns=\"\(ns)\"><sheetData><row r=\"1\"><c r=\"A1\" t=\"s\"><v>0</v></c><c r=\"B1\" t=\"s\"><v>1</v></c></row><row r=\"2\"><c r=\"A2\" t=\"s\"><v>2</v></c><c r=\"B2\" t=\"s\"><v>3</v></c></row></sheetData></worksheet>"
        for i in sheetNames.indices {
            try sheet.write(to: dir.appendingPathComponent("xl/worksheets/sheet\(i + 1).xml"), atomically: true, encoding: .utf8)
        }
        let out = fm.temporaryDirectory.appendingPathComponent("excel_\(UUID().uuidString).xlsx")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        p.arguments = ["-c", "-k", "--norsrc", dir.path, out.path]
        try p.run(); p.waitUntilExit()
        return out
    }

    func testReadsExcelStyleSharedStrings() throws {
        let url = try makeExcelStyleWorkbook(sheetNames: [DocumentFields.insurance])
        defer { try? FileManager.default.removeItem(at: url) }
        let rows = try ExcelExportService.readXlsxRows(from: url)
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.sourceFile, "x.pdf")
        XCTAssertEqual(rows.first?["Party Name"], "Bob Jones")
    }

    func testRefusesWorkbookWithUnknownSheets() throws {
        let url = try makeExcelStyleWorkbook(sheetNames: [DocumentFields.insurance, "My Notes"])
        defer { try? FileManager.default.removeItem(at: url) }
        XCTAssertThrowsError(try ExcelExportService.readXlsxRows(from: url))
    }

    func testControlCharactersAndCarriageReturnsSurvive() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("cc_\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: url) }
        let row = ExtractedRow(sourceFile: "c.pdf", sourcePath: "", documentType: DocumentFields.insurance,
                               values: ["Party Name": "A\u{0B}B", "Insurance Company": "Line 1\r\nLine 2"])
        try ExcelExportService.export(rows: [row], to: url)
        try ExcelExportService.export(rows: [row], to: url) // overwrite path (replaceItemAt)
        let back = try XCTUnwrap(ExcelExportService.readXlsxRows(from: url).first)
        XCTAssertEqual(back["Party Name"], "AB")
        XCTAssertEqual(back["Insurance Company"], "Line 1\r\nLine 2")
    }
}
