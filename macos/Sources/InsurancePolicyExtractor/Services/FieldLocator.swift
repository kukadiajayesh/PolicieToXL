import Foundation

/// Finds where each extracted value sits on the PDF page (matching FieldLocator.cs / doc_preview.py).
public enum FieldLocator {
    /// Normalizes a string to lowercase alphanumerics.
    public static func normToken(_ s: String) -> String {
        return s.lowercased().filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }
    }

    /// Locates field bounding boxes across PDF pages.
    public static func locate(fields: [String: String], pagesWords: [[PDFWordItem]], minLen: Int = 3) -> [String: FieldLocation] {
        var targets: [String: String] = [:]
        for (key, val) in fields {
            if key == DocumentFields.sourceFile || val.isEmpty { continue }
            let norm = normToken(val)
            if norm.count >= minLen {
                targets[key] = norm
            }
        }

        var found: [String: FieldLocation] = [:]
        if targets.isEmpty { return found }

        for (pageIndex, words) in pagesWords.enumerated() {
            if words.isEmpty { continue }
            var concat = ""
            var spans: [(start: Int, end: Int, wordIndex: Int)] = []

            for (wi, word) in words.enumerated() {
                let nw = normToken(word.text)
                if nw.isEmpty { continue }
                let start = concat.count
                concat += nw
                spans.append((start: start, end: concat.count, wordIndex: wi))
            }

            for (key, norm) in targets {
                if found[key] != nil { continue }
                guard let range = concat.range(of: norm) else { continue }
                let startPos = concat.distance(from: concat.startIndex, to: range.lowerBound)
                let endPos = concat.distance(from: concat.startIndex, to: range.upperBound)

                let hits = spans.filter { $0.start < endPos && $0.end > startPos }.map { words[$0.wordIndex] }
                if hits.isEmpty { continue }

                let x0 = hits.map(\.x0).min() ?? 0
                let top = hits.map(\.top).min() ?? 0
                let x1 = hits.map(\.x1).max() ?? 0
                let bottom = hits.map(\.bottom).max() ?? 0

                found[key] = FieldLocation(page: pageIndex, bbox: [x0, top, x1, bottom])
            }

            if found.count == targets.count { break }
        }

        return found
    }
}
