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
        // Zip next to the destination, then swap it in, so a failed write never leaves a truncated workbook.
        let staging = destination.deletingLastPathComponent()
            .appendingPathComponent(".\(destination.deletingPathExtension().lastPathComponent).\(UUID().uuidString).tmp.xlsx")
        defer { try? FileManager.default.removeItem(at: staging) }
        process.arguments = ["-c", "-k", "--norsrc", tempDir.path, staging.path]
        try process.run()
        process.waitUntilExit()

        if process.terminationStatus != 0 {
            throw NSError(domain: "ExcelExport", code: Int(process.terminationStatus), userInfo: [NSLocalizedDescriptionKey: "Failed to package .xlsx workbook"])
        }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: staging)
        } else {
            try FileManager.default.moveItem(at: staging, to: destination)
        }
    }

    // ── Reading an existing workbook back ───────────────────────────────────

    /// Reads the rows of a workbook this service wrote (or Excel re-saved): one
    /// row per data line of the "Insurance" and "Vehicle Fitness" sheets, keyed
    /// by the header row. Handles inline and shared strings. Returns [] when the
    /// file is missing; throws when it exists but cannot be unpacked.
    public static func readXlsxRows(from source: URL) throws -> [ExtractedRow] {
        guard FileManager.default.fileExists(atPath: source.path) else { return [] }
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("pdfxl_read_\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-x", "-k", source.path, tempDir.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw NSError(domain: "ExcelExport", code: Int(process.terminationStatus),
                          userInfo: [NSLocalizedDescriptionKey: "Could not read workbook \(source.lastPathComponent)"])
        }

        let xl = tempDir.appendingPathComponent("xl")
        func resolve(_ target: String) -> URL {
            target.hasPrefix("/") ? tempDir.appendingPathComponent(String(target.dropFirst()))
                                  : xl.appendingPathComponent(target)
        }

        // Sheet name -> worksheet file, via workbook.xml and its relationships.
        let sheets = try XmlScan.elements(named: "sheet", in: xl.appendingPathComponent("workbook.xml"))
        let rels = try XmlScan.elements(named: "Relationship", in: xl.appendingPathComponent("_rels/workbook.xml.rels"))
        var targetById: [String: String] = [:]
        var sharedTarget: String?
        for rel in rels {
            if let id = rel["Id"], let target = rel["Target"] { targetById[id] = target }
            if rel["Type"]?.hasSuffix("/sharedStrings") == true { sharedTarget = rel["Target"] }
        }
        let shared = try sharedTarget.map { try parseSharedStrings(resolve($0)) } ?? []

        // Rewriting the workbook from a partial read would delete the user's rows, so refuse
        // anything this reader doesn't fully understand.
        let knownNames: Set<String> = [DocumentFields.insurance, DocumentFields.vehicleFitness]
        let names = sheets.compactMap { $0["name"] }
        guard !names.isEmpty, names.allSatisfy({ knownNames.contains($0) }) else {
            throw NSError(domain: "ExcelExport", code: 2, userInfo: [NSLocalizedDescriptionKey:
                "\(source.lastPathComponent) has sheets other than \"Insurance\" and \"Vehicle Fitness\"; choose a different destination workbook so it isn't overwritten."])
        }

        var result: [ExtractedRow] = []
        for sheet in sheets {
            guard let name = sheet["name"],
                  name == DocumentFields.insurance || name == DocumentFields.vehicleFitness,
                  let rid = sheet["r:id"], let target = targetById[rid] else { continue }
            let grid = try SheetReader.read(resolve(target), sharedStrings: shared)
            guard let header = grid.first else { continue }
            for line in grid.dropFirst() {
                var values: [String: String] = [:]
                for (i, col) in header.enumerated() where !col.isEmpty {
                    let v = i < line.count ? line[i] : ""
                    if !v.isEmpty { values[col] = v }
                }
                if values.isEmpty { continue }
                let src = values[DocumentFields.sourceFile] ?? ""
                result.append(ExtractedRow(sourceFile: src, sourcePath: "", documentType: name, values: values))
            }
        }
        return result
    }

    private static func parseSharedStrings(_ url: URL) throws -> [String] {
        let d = SharedStringsDelegate()
        try runParser(url, d)
        return d.strings
    }

    /// Parses fully or throws: a half-read workbook must never be treated as the whole thing.
    private static func runParser(_ url: URL, _ delegate: XMLParserDelegate) throws {
        guard let parser = XMLParser(contentsOf: url) else {
            throw NSError(domain: "ExcelExport", code: 3, userInfo: [NSLocalizedDescriptionKey: "Workbook part \(url.lastPathComponent) is missing"])
        }
        parser.delegate = delegate
        guard parser.parse() else {
            throw parser.parserError ?? NSError(domain: "ExcelExport", code: 4, userInfo: [NSLocalizedDescriptionKey: "Workbook part \(url.lastPathComponent) is damaged"])
        }
    }

    private final class SharedStringsDelegate: NSObject, XMLParserDelegate {
        var strings: [String] = []
        private var current: String?
        private var inText = false
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if e == "si" { current = "" } else if e == "t" { inText = true }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if inText { current? += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            if e == "t" { inText = false } else if e == "si" { strings.append(current ?? ""); current = nil }
        }
    }

    /// Collects the attributes of every element with a given name.
    private final class XmlScan: NSObject, XMLParserDelegate {
        private let name: String
        private var found: [[String: String]] = []
        private init(name: String) { self.name = name }
        static func elements(named name: String, in url: URL) throws -> [[String: String]] {
            let d = XmlScan(name: name)
            try runParser(url, d)
            return d.found
        }
        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
            if e == name { found.append(attributes) }
        }
    }

    /// Reads a worksheet into a dense grid of strings, placing cells by their reference.
    private final class SheetReader: NSObject, XMLParserDelegate {
        private let shared: [String]
        private var rows: [Int: [Int: String]] = [:]
        private var rowIndex = 0
        private var colIndex = 0
        private var cellType = ""
        private var text = ""
        private var capture = false
        private(set) var badSharedIndex = false
        private init(shared: [String]) { self.shared = shared }

        static func read(_ url: URL, sharedStrings: [String]) throws -> [[String]] {
            let d = SheetReader(shared: sharedStrings)
            try runParser(url, d)
            if d.badSharedIndex {
                throw NSError(domain: "ExcelExport", code: 5, userInfo: [NSLocalizedDescriptionKey: "Workbook refers to text it doesn't contain"])
            }
            return d.rows.keys.sorted().map { r in
                let cells = d.rows[r] ?? [:]
                let width = (cells.keys.max() ?? -1) + 1
                return (0..<width).map { cells[$0] ?? "" }
            }
        }

        func parser(_ p: XMLParser, didStartElement e: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
            switch e {
            case "row":
                rowIndex = Int(a["r"] ?? "") ?? (rowIndex + 1)
                colIndex = 0
            case "c":
                cellType = a["t"] ?? ""
                if let ref = a["r"] { colIndex = Self.column(of: ref) }
                text = ""
            case "v", "t":
                capture = true
            default: break
            }
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { if capture { text += s } }
        func parser(_ p: XMLParser, didEndElement e: String, namespaceURI: String?, qualifiedName: String?) {
            switch e {
            case "v", "t":
                capture = false
            case "c":
                var value = text
                if cellType == "s" {
                    if let i = Int(text), i >= 0, i < shared.count { value = shared[i] } else { badSharedIndex = true }
                }
                if !value.isEmpty { rows[rowIndex, default: [:]][colIndex] = value }
                colIndex += 1
            default: break
            }
        }
        /// "AB12" -> 27 (zero-based column).
        private static func column(of ref: String) -> Int {
            var n = 0
            for ch in ref.unicodeScalars {
                guard ch.value >= 65 && ch.value <= 90 else { break }
                n = n * 26 + Int(ch.value - 64)
            }
            return max(0, n - 1)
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
        // XML 1.0 forbids most control characters; one in a Gemini value would make the
        // whole workbook unreadable. Tab and LF are fine; CR is kept as a character reference.
        let clean = String(String.UnicodeScalarView(str.unicodeScalars.filter {
            $0.value >= 0x20 || $0 == "\t" || $0 == "\n" || $0 == "\r"
        }))
        return clean
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
            .replacingOccurrences(of: "\r", with: "&#13;")
    }
}
