import Foundation
import AppKit

public enum ExcelExportService {
    /// Formats a single value for CSV following RFC 4180.
    public static func escapeCsvValue(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") || value.contains("\r") {
            let escaped = value.replacingOccurrences(of: "\"", with: "\"\"")
            return "\"\(escaped)\""
        }
        return value
    }

    /// Converts an array of rows to a CSV string.
    public static func generateCsv(rows: [ExtractedRow], columns: [String]) -> String {
        var lines: [String] = []
        // Header
        lines.append(columns.map { escapeCsvValue($0) }.joined(separator: ","))

        // Data rows
        for row in rows {
            let rowValues = columns.map { col -> String in
                if col == DocumentFields.sourceFile {
                    return escapeCsvValue(row.sourceFile)
                }
                return escapeCsvValue(row[col])
            }
            lines.append(rowValues.joined(separator: ","))
        }

        return lines.joined(separator: "\r\n") + "\r\n"
    }

    /// Copies rows formatted as CSV to the macOS system clipboard.
    public static func copyCsvToClipboard(rows: [ExtractedRow], columns: [String]) {
        let csv = generateCsv(rows: rows, columns: columns)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(csv, forType: .string)
    }

    /// Writes rows to a CSV or Excel file.
    public static func export(rows: [ExtractedRow], to destination: URL, customColumns: [String: [String]] = [:]) throws {
        if destination.pathExtension.lowercased() == "csv" {
            let insuranceRows = rows.filter { $0.documentType == DocumentFields.insurance }
            let fitnessRows = rows.filter { $0.documentType == DocumentFields.vehicleFitness }

            let cols = !insuranceRows.isEmpty
                ? DocumentFields.applyOrder(baseColumns: DocumentFields.insuranceColumns, saved: customColumns[DocumentFields.insurance])
                : DocumentFields.applyOrder(baseColumns: DocumentFields.fitnessColumns, saved: customColumns[DocumentFields.vehicleFitness])

            let csvString = generateCsv(rows: rows, columns: cols)
            try csvString.write(to: destination, atomically: true, encoding: .utf8)
            return
        }

        // Export as real OpenXML .xlsx
        try writeXlsx(rows: rows, to: destination, customColumns: customColumns)
    }

    // ── Native OpenXML (.xlsx) generation via macOS ditto ───────────────────
    private static func writeXlsx(rows: [ExtractedRow], to destination: URL, customColumns: [String: [String]]) throws {
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pdfxl_xlsx_\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let relsDir = tempDir.appendingPathComponent("_rels")
        let xlDir = tempDir.appendingPathComponent("xl")
        let xlRelsDir = xlDir.appendingPathComponent("_rels")
        let worksheetsDir = xlDir.appendingPathComponent("worksheets")

        try FileManager.default.createDirectory(at: relsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: xlRelsDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: worksheetsDir, withIntermediateDirectories: true)

        // 1. [Content_Types].xml
        let contentTypes = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          <Override PartName="/xl/worksheets/sheet2.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
        """
        try contentTypes.write(to: tempDir.appendingPathComponent("[Content_Types].xml"), atomically: true, encoding: .utf8)

        // 2. _rels/.rels
        let rootRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
        try rootRels.write(to: relsDir.appendingPathComponent(".rels"), atomically: true, encoding: .utf8)

        // 3. xl/_rels/workbook.xml.rels
        let wbRels = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet2.xml"/>
          <Relationship Id="rId3" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
        """
        try wbRels.write(to: xlRelsDir.appendingPathComponent("workbook.xml.rels"), atomically: true, encoding: .utf8)

        // 4. xl/workbook.xml
        let workbookXml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>
            <sheet name="Insurance" sheetId="1" r:id="rId1"/>
            <sheet name="Vehicle Fitness" sheetId="2" r:id="rId2"/>
          </sheets>
        </workbook>
        """
        try workbookXml.write(to: xlDir.appendingPathComponent("workbook.xml"), atomically: true, encoding: .utf8)

        // 5. xl/styles.xml
        let stylesXml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <fonts count="2">
            <font><sz val="11"/><name val="Calibri"/></font>
            <font><b/><sz val="11"/><name val="Calibri"/></font>
          </fonts>
          <fills count="2">
            <fill><patternFill patternType="none"/></fill>
            <fill><patternFill patternType="gray125"/></fill>
          </fills>
          <borders count="1">
            <border><left/><right/><top/><bottom/></border>
          </borders>
          <cellXfs count="2">
            <xf fontId="0" fillId="0" borderId="0"/>
            <xf fontId="1" fillId="0" borderId="0" applyFont="1"/>
          </cellXfs>
        </styleSheet>
        """
        try stylesXml.write(to: xlDir.appendingPathComponent("styles.xml"), atomically: true, encoding: .utf8)

        // 6. Worksheets
        let insuranceCols = DocumentFields.applyOrder(baseColumns: DocumentFields.insuranceColumns, saved: customColumns[DocumentFields.insurance])
        let insuranceRows = rows.filter { $0.documentType == DocumentFields.insurance }
        let sheet1Xml = buildSheetXml(columns: insuranceCols, rows: insuranceRows)
        try sheet1Xml.write(to: worksheetsDir.appendingPathComponent("sheet1.xml"), atomically: true, encoding: .utf8)

        let fitnessCols = DocumentFields.applyOrder(baseColumns: DocumentFields.fitnessColumns, saved: customColumns[DocumentFields.vehicleFitness])
        let fitnessRows = rows.filter { $0.documentType == DocumentFields.vehicleFitness }
        let sheet2Xml = buildSheetXml(columns: fitnessCols, rows: fitnessRows)
        try sheet2Xml.write(to: worksheetsDir.appendingPathComponent("sheet2.xml"), atomically: true, encoding: .utf8)

        // Zip using /usr/bin/ditto
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-c", "-k", "--norsc", tempDir.path, destination.path]
        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            throw NSError(domain: "ExcelExport", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Failed to package .xlsx workbook"])
        }
    }

    private static func buildSheetXml(columns: [String], rows: [ExtractedRow]) -> String {
        var xml = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetData>
        """

        // Header row (row 1, bold style 1)
        xml += "<row r=\"1\">"
        for (colIdx, colName) in columns.enumerated() {
            let cellRef = "\(columnLetter(colIdx))1"
            xml += "<c r=\"\(cellRef)\" t=\"inlineStr\" s=\"1\"><is><t>\(xmlEscape(colName))</t></is></c>"
        }
        xml += "</row>"

        // Data rows
        for (rowIdx, row) in rows.enumerated() {
            let r = rowIdx + 2
            xml += "<row r=\"\(r)\">"
            for (colIdx, colName) in columns.enumerated() {
                let cellRef = "\(columnLetter(colIdx))\(r)"
                let value = colName == DocumentFields.sourceFile ? row.sourceFile : row[colName]
                xml += "<c r=\"\(cellRef)\" t=\"inlineStr\"><is><t>\(xmlEscape(value))</t></is></c>"
            }
            xml += "</row>"
        }

        xml += """
          </sheetData>
        </worksheet>
        """
        return xml
    }

    private static func columnLetter(_ index: Int) -> String {
        var num = index
        var result = ""
        while num >= 0 {
            let char = Character(UnicodeScalar(65 + (num % 26))!)
            result = String(char) + result
            num = (num / 26) - 1
        }
        return result
    }

    private static func xmlEscape(_ str: String) -> String {
        return str
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
