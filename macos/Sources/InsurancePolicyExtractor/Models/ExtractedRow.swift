import Foundation
import CoreGraphics

/// Bounding box location of an extracted field on a specific PDF page.
public struct FieldLocation: Codable, Hashable, Sendable {
    public let page: Int
    /// Coordinates as [x0, top, x1, bottom] in points
    public let bbox: [Double]

    public init(page: Int, bbox: [Double]) {
        self.page = page
        self.bbox = bbox
    }

    public var cgRect: CGRect {
        guard bbox.count >= 4 else { return .zero }
        let x = bbox[0]
        let y = bbox[1]
        let w = max(0, bbox[2] - bbox[0])
        let h = max(0, bbox[3] - bbox[1])
        return CGRect(x: x, y: y, width: w, height: h)
    }
}

/// Represents a single extracted PDF's structured data.
public struct ExtractedRow: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var sourceFile: String
    public var sourcePath: String
    public var documentType: String
    public var values: [String: String]
    public var locations: [String: FieldLocation]
    public var extractedAt: Date
    public var modelUsed: String

    public init(
        id: UUID = UUID(),
        sourceFile: String,
        sourcePath: String,
        documentType: String,
        values: [String: String],
        locations: [String: FieldLocation] = [:],
        extractedAt: Date = Date(),
        modelUsed: String = ""
    ) {
        self.id = id
        self.sourceFile = sourceFile
        self.sourcePath = sourcePath
        self.documentType = documentType
        self.values = values
        self.locations = locations
        self.extractedAt = extractedAt
        self.modelUsed = modelUsed
    }

    /// Subscript access to field values.
    public subscript(field: String) -> String {
        get { values[field] ?? "" }
        set { values[field] = newValue }
    }
}
