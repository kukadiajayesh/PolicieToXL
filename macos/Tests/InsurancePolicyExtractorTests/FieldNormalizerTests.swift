import XCTest
@testable import InsurancePolicyExtractor

final class FieldNormalizerTests: XCTestCase {
    func testParseLlmJsonWithMarkdownFence() {
        let raw = """
        ```json
        {
          "Document Type": "Insurance",
          "Party Name": "Test Insured",
          "Policy No.": "OG 24 1234 5678",
          "Premium": "15000"
        }
        ```
        """
        let parsed = FieldNormalizer.parseLlmJson(raw)
        XCTAssertEqual(parsed["Document Type"] as? String, "Insurance")
        XCTAssertEqual(parsed["Party Name"] as? String, "Test Insured")

        let normalized = FieldNormalizer.normalize(fields: parsed)
        XCTAssertEqual(normalized["Document Type"], "Insurance")
        XCTAssertEqual(normalized["Party Name"], "Test Insured")
        // Whitespace in policy number should be cleaned
        XCTAssertEqual(normalized["Policy No."], "OG2412345678")
        XCTAssertEqual(normalized["Premium"], "15000")
        XCTAssertEqual(normalized["Source File"], "")
    }

    func testParseLlmJsonWithSurroundingText() {
        let raw = """
        Here is the extracted document data:
        {
          "Document Type": "Vehicle Fitness",
          "Vehicle No": "GJ03BW1234",
          "Date": "15/08/2026"
        }
        Hope this helps!
        """
        let parsed = FieldNormalizer.parseLlmJson(raw)
        XCTAssertEqual(parsed["Document Type"] as? String, "Vehicle Fitness")
        XCTAssertEqual(parsed["Vehicle No"] as? String, "GJ03BW1234")

        let normalized = FieldNormalizer.normalize(fields: parsed)
        XCTAssertEqual(normalized["Document Type"], "Vehicle Fitness")
        XCTAssertEqual(normalized["Vehicle No"], "GJ03BW1234")
        XCTAssertEqual(normalized["Date"], "15/08/2026")
    }

    func testCleanPolicyNo() {
        var row = ["Policy No.": "12 34 56 / 78 90"]
        FieldNormalizer.cleanPolicyNo(&row)
        XCTAssertEqual(row["Policy No."], "123456/7890")
    }
}
