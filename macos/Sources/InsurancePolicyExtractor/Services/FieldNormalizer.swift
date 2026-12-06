import Foundation

/// Normalizes raw Gemini LLM JSON responses into standardized row dictionaries.
public enum FieldNormalizer {
    /// Extracts and parses a JSON object from raw LLM response text.
    public static func parseLlmJson(_ raw: String?) -> [String: Any] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return [:]
        }

        var text = raw

        // Strip markdown code fences if present
        if text.hasPrefix("```") {
            if let firstNewline = text.firstIndex(of: "\n") {
                text = String(text[text.index(after: firstNewline)...])
            } else {
                text = String(text.dropFirst(3))
            }
            if text.hasSuffix("```") {
                text = String(text.dropLast(3)).trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }

        // Direct JSON object attempt
        if let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return obj
        }

        // Find the outermost {...} block
        if let start = text.firstIndex(of: "{"),
           let end = text.lastIndex(of: "}"),
           start < end {
            let jsonSubstring = String(text[start...end])
            if let data = jsonSubstring.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                return obj
            }
        }

        return [:]
    }

    /// Converts raw parsed JSON fields into a normalized [String: String] dictionary.
    public static func normalize(fields: [String: Any]) -> [String: String] {
        var row: [String: String] = [:]
        for key in DocumentFields.llmFields {
            if let value = fields[key] {
                row[key] = stringValue(value).trimmingCharacters(in: .whitespacesAndNewlines)
            } else {
                row[key] = ""
            }
        }
        row[DocumentFields.sourceFile] = ""
        cleanPolicyNo(&row)
        return row
    }

    /// Strips spaces from Policy No (e.g. "OG - 24 - 123" -> "OG-24-123").
    public static func cleanPolicyNo(_ row: inout [String: String]) {
        if let policy = row["Policy No."], !policy.isEmpty {
            row["Policy No."] = policy.replacingOccurrences(of: " ", with: "")
        }
    }

    private static func stringValue(_ val: Any) -> String {
        if let s = val as? String { return s }
        if let n = val as? NSNumber { return n.stringValue }
        if let b = val as? Bool { return b ? "True" : "False" }
        return ""
    }
}
