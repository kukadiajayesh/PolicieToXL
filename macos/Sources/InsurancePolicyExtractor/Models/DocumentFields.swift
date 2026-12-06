import Foundation

/// Field and column definitions shared across extraction, results grid, and export.
public enum DocumentFields {
    public static let documentType = "Document Type"
    public static let sourceFile = "Source File"
    public static let insurance = "Insurance"
    public static let vehicleFitness = "Vehicle Fitness"

    /// Canonical order of all fields extracted by Gemini LLM.
    public static let llmFields: [String] = [
        "Document Type", "Party Name", "Insurance Company", "Policy No.", "Reg Number", "Vehicle No",
        "Type of Insurance", "Premium", "Date Start", "End Date", "Date", "Start Date", "Expiry Date",
        "NCB (applied this yr)"
    ]

    /// Standard table and spreadsheet columns for Insurance policies.
    public static let insuranceColumns: [String] = [
        "Party Name", "Insurance Company", "Policy No.", "Reg Number", "Type of Insurance", "Premium",
        "Date Start", "End Date", "NCB (applied this yr)", "Source File"
    ]

    /// Standard table and spreadsheet columns for Vehicle Fitness certificates.
    public static let fitnessColumns: [String] = [
        "Vehicle No", "Date", "Start Date", "Expiry Date", "Source File"
    ]

    /// Worksheet names and default columns.
    public static let sheets: [(name: String, columns: [String])] = [
        (insurance, insuranceColumns),
        (vehicleFitness, fitnessColumns)
    ]

    /// Returns the column list appropriate for a given document type.
    public static func columns(for docType: String) -> [String] {
        return docType == vehicleFitness ? fitnessColumns : insuranceColumns
    }

    /// Determines document type from a dictionary of extracted values.
    public static func docTypeOf(values: [String: String]) -> String {
        if let type = values[documentType], type.localizedCaseInsensitiveContains("Fitness") {
            return vehicleFitness
        }
        return insurance
    }

    /// Applies custom column ordering if present, retaining all required columns.
    public static func applyOrder(baseColumns: [String], saved: [String]?) -> [String] {
        guard let saved = saved, !saved.isEmpty else { return baseColumns }
        var ordered: [String] = []
        for col in saved where baseColumns.contains(col) && !ordered.contains(col) {
            ordered.append(col)
        }
        for col in baseColumns where !ordered.contains(col) {
            ordered.append(col)
        }
        return ordered
    }
}
